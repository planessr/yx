import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_state.dart';
import 'build_info.dart';

/// 一次可用的更新信息，由服务端下发（服务端自己去 GitHub 拉，客户端不直连）
class UpdateInfo {
  final String version;
  final String date;
  final List<String> notes;
  final int size;
  final String apk;
  final List<String> mirrors;

  /// 最新的提交还没打包完成：能提示，但装完可能还是旧的
  final bool building;

  /// 服务端已经在对象存储备好了这一版，mirrors 里就是 CDN 地址
  final bool hosted;

  UpdateInfo({
    required this.version,
    required this.date,
    required this.notes,
    required this.size,
    required this.apk,
    required this.mirrors,
    this.building = false,
    this.hosted = false,
  });

  String get sizeText {
    if (size <= 0) return '';
    final mb = size / 1024 / 1024;
    return '${mb.toStringAsFixed(1)} MB';
  }

  static UpdateInfo? fromJson(Map<String, dynamic> j) {
    final v = (j['version'] ?? '').toString();
    if (v.isEmpty) return null;
    return UpdateInfo(
      version: v,
      date: (j['date'] ?? '').toString(),
      notes: (j['notes'] as List?)?.map((e) => e.toString()).toList() ?? [],
      size: (j['size'] as num?)?.toInt() ?? 0,
      apk: (j['apk'] ?? 'yingxun.apk').toString(),
      mirrors: (j['mirrors'] as List?)?.map((e) => e.toString()).toList() ?? [],
      hosted: j['hosted'] == true,
    );
  }
}

/// 仓库最新提交
class _Commit {
  final String sha;
  final List<String> lines;
  final String date;
  _Commit(this.sha, this.lines, this.date);
}

/// 一个加速源的实测结果
class MirrorSpeed {
  final String url;
  final double bps; // 字节每秒
  final bool supportsRange;
  final int sampleBytes;
  const MirrorSpeed(this.url, this.bps, this.supportsRange, this.sampleBytes);
}

class UpdateService {
  static const _skipKey = 'update_skipped_version';

  /// 用户点了「以后再说」，这个版本就不再主动打扰
  static Future<bool> isSkipped(String version) async {
    final p = await SharedPreferences.getInstance();
    return p.getString(_skipKey) == version;
  }

  static Future<void> skip(String version) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_skipKey, version);
  }

  static const _channel = MethodChannel('com.yingxun.im/service');

  /// 内置加速源：服务端没升级、或者自家服务器连不上时，直接走这些去 GitHub 拿清单。
  /// 顺序只是参考，实际用哪个由测速决定，不通的会被自动跳过。
  static const List<String> kBuiltinProxies = [
    'https://gh-proxy.com/',
    'https://ghfast.top/',
    'https://gh-proxy.net/',
    'https://ghproxy.net/',
    'https://ghproxy.cc/',
    'https://gh.llkk.cc/',
    'https://hub.gitmirror.com/',
    'https://mirror.ghproxy.com/',
  ];

  static const _ghBase = 'https://github.com/planessr/yx/releases/latest/download/';

  /// 服务端（或用户在后台）自定义的代理，缓存在本地，下次直接先用
  static const _proxiesKey = 'update_proxies';

  static List<String> _activeProxies = kBuiltinProxies;

  /// 启动时先把上次记下的自定义代理读出来
  static Future<void> warmUp() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = p.getStringList(_proxiesKey);
      if (saved != null && saved.isNotEmpty) {
        _activeProxies = _mergeProxies(saved, kBuiltinProxies);
      }
    } catch (_) {}
  }

  static Future<void> _saveProxies(List<String> proxies) async {
    final merged = _mergeProxies(proxies, kBuiltinProxies);
    _activeProxies = merged;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_proxiesKey, merged);
    } catch (_) {}
  }

  static List<String> _mergeProxies(List<String> a, List<String> b) {
    final out = <String>[];
    for (final x in [...a, ...b]) {
      var v = x.trim();
      if (v.isEmpty) continue;
      if (!v.startsWith('http://') && !v.startsWith('https://')) continue;
      if (!v.endsWith('/')) v = '$v/';
      if (!out.contains(v)) out.add(v);
    }
    return out;
  }

  /// 最近一次查到的线上版本，用来在提示里显示对比
  static String lastRemote = '';

  /// 问最新版本。
  /// 判断依据是仓库最新提交的哈希：有新提交就一定会有新包，
  /// 不再依赖可能滞后的清单文件。
  /// 返回 null = 已是最新；抛异常 = 线路全不通
  static Future<UpdateInfo?> check() async {
    // 并行拿两样：最新提交（判版本）、发布清单（拿大小和说明）
    final results = await Future.wait([
      _latestCommit(),
      _manifest(),
    ]);
    final commit = results[0] as _Commit?;
    final manifest = results[1] as UpdateInfo?;

    if (commit == null && manifest == null) {
      throw Exception('线路都不通');
    }

    // 后台自己发布的版本，服务器说了算：GitHub 那边有没有新提交都不管
    if (manifest?.hosted == true) {
      final v = manifest!.version;
      lastRemote = v;
      if (v == kBuildSha) return null;
      return manifest;
    }

    // 服务端已经托管发布了就用它的版本号，这是最终口径；
    // 没托管才退回「仓库最新提交」那套判断
    final hosted = manifest?.hosted == true;
    final version = hosted ? manifest!.version : (commit?.sha ?? manifest!.version);
    lastRemote = version;
    if (version == kBuildSha) return null;

    // 清单里的版本落后于最新提交，说明这次提交还在打包
    final building = !hosted &&
        commit != null &&
        manifest != null &&
        manifest.version != commit.sha;

    final notes = hosted
        ? (manifest!.notes.isNotEmpty
            ? manifest!.notes
            : (commit?.lines ?? const <String>[]))
        : ((commit != null && commit.lines.isNotEmpty)
            ? commit.lines
            : (manifest?.notes ?? const <String>[]));

    return UpdateInfo(
      version: version,
      date: commit?.date ?? manifest?.date ?? '',
      notes: notes,
      size: manifest?.size ?? 0,
      apk: manifest?.apk ?? 'yingxun.apk',
      mirrors: hosted
          ? manifest!.mirrors
          : (manifest?.mirrors.isNotEmpty == true
              ? manifest!.mirrors
              : _defaultMirrorUrls(manifest?.apk ?? 'yingxun.apk')),
      building: building,
      hosted: hosted,
    );
  }

  /// 仓库最新提交：短哈希 + 提交说明
  static Future<_Commit?> _latestCommit() async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    const path = 'https://github.com/planessr/yx/commits/main.atom';
    final urls = <String>[
      '$path?t=$ts',
      for (final p in _activeProxies) '$p$path?t=$ts',
    ];

    final completer = Completer<_Commit?>();
    var pending = urls.length;

    for (final u in urls) {
      () async {
        try {
          final res = await http
              .get(Uri.parse(u))
              .timeout(const Duration(seconds: 7));
          if (res.statusCode == 200) {
            final c = _parseCommit(utf8.decode(res.bodyBytes));
            if (c != null && !completer.isCompleted) {
              completer.complete(c);
              return;
            }
          }
        } catch (_) {}
        pending--;
        if (pending == 0 && !completer.isCompleted) completer.complete(null);
      }();
    }
    return completer.future.timeout(
      const Duration(seconds: 9),
      onTimeout: () => null,
    );
  }

  static _Commit? _parseCommit(String xml) {
    final sha =
        RegExp(r'Grit::Commit/([0-9a-fA-F]{40})').firstMatch(xml)?.group(1);
    if (sha == null) return null;

    // 只取第一条 entry 的标题当更新说明
    final entry = RegExp(r'<entry>([\s\S]*?)</entry>').firstMatch(xml);
    final titleRaw = entry == null
        ? ''
        : (RegExp(r'<title>([\s\S]*?)</title>')
                .firstMatch(entry.group(1)!)
                ?.group(1) ??
            '');
    final title = titleRaw
        .replaceAll('<![CDATA[', '')
        .replaceAll(']]>', '')
        .trim();
    final date =
        RegExp(r'<updated>([^<]+)</updated>').firstMatch(xml)?.group(1) ?? '';

    final lines = title
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    return _Commit(sha.substring(0, 7), lines, date);
  }

  static List<String> _defaultMirrorUrls(String apk) {
    final direct = '$_ghBase$apk';
    return [direct, ..._activeProxies.map((p) => '$p$direct')];
  }

  /// 拿发布清单：先问自家服务端，再并发问 GitHub 加速源
  static Future<UpdateInfo?> _manifest() async {
    try {
      final res = await http
          .get(Uri.parse('${AppState.currentServer}/api/v1/version'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        try {
          final body = jsonDecode(utf8.decode(res.bodyBytes));
          final data = body is Map ? body['data'] : null;
          if (data is Map && data['proxies'] is List) {
            final px = (data['proxies'] as List)
                .map((e) => e.toString())
                .where((e) => e.startsWith('http'))
                .toList();
            if (px.isNotEmpty) await _saveProxies(px);
          }
        } catch (_) {}
        final info = _parse(res.bodyBytes);
        if (info != null) return _withMirrors(info);
      }
    } catch (_) {}

    return _fromGithub();
  }

  /// 并发向所有加速源 + 直连要 latest.json，取最快回来的那份
  static Future<UpdateInfo?> _fromGithub() async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final urls = <String>[
      '$_ghBase latest.json'.replaceFirst(' ', ''),
      for (final p in _activeProxies) '${p}${_ghBase}latest.json',
    ];

    final completer = Completer<UpdateInfo?>();
    var pending = urls.length;

    for (final u in urls) {
      () async {
        try {
          final res = await http
              .get(Uri.parse('$u?t=$ts'))
              .timeout(const Duration(seconds: 7));
          if (res.statusCode == 200) {
            final info = _parse(res.bodyBytes);
            if (info != null && !completer.isCompleted) {
              completer.complete(_withMirrors(info));
              return;
            }
          }
        } catch (_) {}
        pending--;
        if (pending == 0 && !completer.isCompleted) completer.complete(null);
      }();
    }
    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => null,
    );
  }

  static UpdateInfo? _parse(List<int> bytes) {
    try {
      final body = jsonDecode(utf8.decode(bytes));
      if (body is Map && body['ok'] == true && body['data'] is Map) {
        return UpdateInfo.fromJson(Map<String, dynamic>.from(body['data'] as Map));
      }
      if (body is Map) {
        return UpdateInfo.fromJson(Map<String, dynamic>.from(body));
      }
    } catch (_) {}
    return null;
  }

  /// 兜底路径拿到的清单里没有加速源，自己补上
  static UpdateInfo _withMirrors(UpdateInfo i) {
    if (i.mirrors.isNotEmpty) return i;
    final apk = i.apk.isEmpty ? 'yingxun.apk' : i.apk;
    final direct = '$_ghBase$apk';
    return UpdateInfo(
      version: i.version,
      date: i.date,
      notes: i.notes,
      size: i.size,
      apk: apk,
      mirrors: [direct, ..._activeProxies.map((p) => '$p$direct')],
    );
  }

  static UpdateInfo? _compare(UpdateInfo info) {
    lastRemote = info.version;
    if (info.version == kBuildSha) return null;
    return info;
  }

  /// 下载进度
  /// 多源测速：并行各拉 256KB 采样，返回从快到慢的排序
  static Future<List<MirrorSpeed>> probe(
    List<String> mirrors, {
    void Function(String text)? onStep,
  }) async {
    final results = <MirrorSpeed>[];
    var done = 0;

    Future<void> one(String url) async {
      final client = http.Client();
      final sw = Stopwatch()..start();
      var got = 0;
      var rangeOk = false;
      try {
        final req = http.Request('GET', Uri.parse(url));
        req.headers['Range'] = 'bytes=0-262143';
        final res = await client.send(req).timeout(const Duration(seconds: 6));
        rangeOk = res.statusCode == 206;
        if (res.statusCode == 200 || res.statusCode == 206) {
          await for (final chunk in res.stream) {
            got += chunk.length;
            if (got >= 262144) break;
          }
        }
        sw.stop();
        // 只回来几十 KB 的多半是错误页，当它不可用
        if (got >= 64 * 1024 && sw.elapsedMilliseconds > 0) {
          results.add(MirrorSpeed(
            url,
            got * 1000 / sw.elapsedMilliseconds,
            rangeOk || res.statusCode == 200,
            got,
          ));
        }
      } catch (_) {
        // 这个源不通，直接丢掉
      } finally {
        client.close();
        done++;
        onStep?.call('正在测试线路 $done/${mirrors.length}');
      }
    }

    await Future.wait(mirrors.take(6).map(one));
    results.sort((a, b) => b.bps.compareTo(a.bps));
    return results;
  }

  /// 并发分段下载：用最快的两个源各下一半，合并后返回文件
  static Future<File> download(
    UpdateInfo info, {
    required List<MirrorSpeed> ranked,
    required void Function(int received, int total, double bps) onProgress,
    bool Function()? isCancelled,
  }) async {
    final total = info.size > 0 ? info.size : 0;

    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/update');
    if (!await dir.exists()) await dir.create(recursive: true);
    final dest = File('${dir.path}/yingxun-${info.version}.apk');
    if (await dest.exists()) await dest.delete();

    // 一条线走到底：多源各下一半再拼，只要有一半内容不对，装包就会报
    // "解析软件包时出现问题"。这里改成整段单源下载，失败再换下一个源。
    // 第一条永远是自家服务器：国内线路几秒就下完，
    // 不用再去试 GitHub 那些时通时不通的加速源
    final urls = <String>[
      // 服务端现签的 CDN 地址（对象存储），最快
      ...info.mirrors.where((u) => u.startsWith('http')),
      // 服务器直发兜底
      '${AppState.currentServer}/download/${info.apk}',
      ...ranked.map((e) => e.url),
      if (ranked.isEmpty && info.mirrors.isEmpty)
        'https://github.com/planessr/yx/releases/latest/download/${info.apk}',
    ];

    var lastErr = '';
    for (var i = 0; i < urls.length && i < 4; i++) {
      if (isCancelled?.call() ?? false) throw Exception('已取消');
      try {
        // 第一条是自家服务器：如果它本地还没缓存，会先自己去拉一份，
        // 这一步可能要几十秒，所以给它更长的等待时间
        await _downloadOne(
          urls[i], dest, total, onProgress, isCancelled,
          firstByteTimeout: i == 0
              ? Duration(seconds: info.hosted ? 60 : 100)
              : const Duration(seconds: 25),
        );
        if (isCancelled?.call() ?? false) throw Exception('已取消');
        await _verify(dest, total);
        return dest;
      } catch (e) {
        lastErr = e.toString();
        try {
          if (await dest.exists()) await dest.delete();
        } catch (_) {}
      }
    }
    throw Exception('下载失败：$lastErr');
  }

  /// 单源整段下载
  static Future<void> _downloadOne(
    String url,
    File dest,
    int total,
    void Function(int received, int total, double bps) onProgress,
    bool Function()? isCancelled, {
    Duration firstByteTimeout = const Duration(seconds: 25),
  }) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final res = await client.send(req).timeout(firstByteTimeout);
      if (res.statusCode != 200) {
        throw Exception('线路返回 ${res.statusCode}');
      }
      final expect = total > 0 ? total : (res.contentLength ?? 0);
      final sink = dest.openWrite();
      var got = 0;
      var lastTick = DateTime.now();
      var lastBytes = 0;
      try {
        await for (final chunk in res.stream) {
          if (isCancelled?.call() ?? false) break;
          sink.add(chunk);
          got += chunk.length;
          final now = DateTime.now();
          final ms = now.difference(lastTick).inMilliseconds;
          if (ms >= 300) {
            onProgress(got, expect > 0 ? expect : got, (got - lastBytes) * 1000 / ms);
            lastTick = now;
            lastBytes = got;
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      onProgress(got, expect > 0 ? expect : got, 0);
      if (isCancelled?.call() ?? false) throw Exception('已取消');
    } finally {
      client.close();
    }
  }

  /// 下完先自检：字节数对得上、文件头是 zip（PK），否则不交给系统安装
  static Future<void> _verify(File f, int total) async {
    final len = await f.length();
    if (len < 1024 * 1024) {
      throw Exception('下载不完整（$len 字节）');
    }
    if (total > 0 && len != total) {
      throw Exception('大小不符（$len/$total）');
    }
    final head = await f.openRead(0, 4).first;
    if (head.length < 4 || head[0] != 0x50 || head[1] != 0x4B) {
      throw Exception('文件不是安装包');
    }
  }

  /// 交给系统安装
  static Future<bool> install(File apk) async {
    try {
      final r = await _channel.invokeMethod<bool>('installApk', {'path': apk.path});
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 是否已授予「安装未知应用」权限
  static Future<bool> canInstall() async {
    try {
      final r = await _channel.invokeMethod<bool>('canInstallPackages');
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openInstallSetting() async {
    try {
      await _channel.invokeMethod('openInstallSetting');
    } catch (_) {}
  }
}