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

/// 版本流水里的一条（服务端 /api/v1/app/history 下发）
class ReleaseRow {
  final String version;
  final String date;
  final String sha;
  final List<String> notes;
  final int size;

  const ReleaseRow({
    required this.version,
    required this.date,
    required this.sha,
    required this.notes,
    required this.size,
  });

  String get sizeText {
    if (size <= 0) return '';
    final mb = size / 1024 / 1024;
    return '${mb.toStringAsFixed(1)} MB';
  }

  /// 提交哈希只露前 7 位，后面那一长串没意义
  String get short {
    if (version.isEmpty) return '未知';
    return version.length > 7 ? version.substring(0, 7) : version;
  }

  static ReleaseRow? fromJson(Map<String, dynamic> j) {
    final v = (j['version'] ?? '').toString();
    if (v.isEmpty) return null;
    return ReleaseRow(
      version: v,
      date: (j['date'] ?? '').toString(),
      sha: (j['sha'] ?? '').toString(),
      notes: (j['notes'] as List?)?.map((e) => e.toString()).toList() ?? [],
      size: (j['size'] as num?)?.toInt() ?? 0,
    );
  }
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

  /// 什么也不用预热了：更新只走自家服务器，不再维护 GitHub 加速源列表
  static Future<void> warmUp() async {}

  /// 最近一次查到的线上版本，用来在提示里显示对比
  static String lastRemote = '';

  /// 问最新版本。
  /// 判断依据是仓库最新提交的哈希：有新提交就一定会有新包，
  /// 不再依赖可能滞后的清单文件。
  /// 返回 null = 已是最新；抛异常 = 线路全不通
  static Future<UpdateInfo?> check() async {
    // 只问自家服务器。后台发布过什么版本就是什么版本，
    // 走对象存储 CDN 还是服务器直发也由服务器决定，客户端一个 GitHub 域名都不碰
    final info = await _manifest();
    if (info == null) {
      throw Exception('连不上服务器');
    }
    if (info.version.isEmpty) {
      // 服务器还没发布过任何安装包，就是最新
      return null;
    }
    lastRemote = info.version;
    if (info.version == kBuildSha) return null;
    return info;
  }

  /// 问服务端要版本流水，页面照着画时间线。
  /// 服务端还没这个接口（旧服务端）就返回空表，页面自己退化成只显示最新一版
  static Future<List<ReleaseRow>> history() async {
    try {
      final res = await http
          .get(Uri.parse('${AppState.currentServer}/api/v1/app/history'))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      final raw = (body is Map && body['ok'] == true && body['data'] is Map)
          ? body['data']
          : body;
      if (raw is! Map) return const [];
      final items = raw['items'];
      if (items is! List) return const [];
      final out = <ReleaseRow>[];
      for (final e in items) {
        if (e is Map) {
          final row = ReleaseRow.fromJson(Map<String, dynamic>.from(e));
          if (row != null) out.add(row);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 不管新旧，只要服务端发过版就返回那一版（更新页要拿它当「最新版本」）
  static Future<UpdateInfo?> latest() => _manifest();

  /// 只问自家服务端 /api/v1/version，失败就是失败，不去 GitHub 兜底
  static Future<UpdateInfo?> _manifest() async {
    try {
      final res = await http
          .get(Uri.parse('${AppState.currentServer}/api/v1/version'))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      final raw = (body is Map && body['ok'] == true && body['data'] is Map)
          ? body['data']
          : body;
      if (raw is! Map) return null;
      final data = Map<String, dynamic>.from(raw);
      return UpdateInfo(
        version: (data['version'] ?? '').toString(),
        date: (data['date'] ?? '').toString(),
        notes:
            (data['notes'] as List?)?.map((e) => e.toString()).toList() ??
            const <String>[],
        size: (data['size'] as num?)?.toInt() ?? 0,
        apk: (data['apk'] ?? 'yingxun.apk').toString(),
        mirrors:
            (data['mirrors'] as List?)
                ?.map((e) => e.toString())
                .where((u) => u.startsWith('http'))
                .toList() ??
            const <String>[],
        hosted: data['hosted'] == true,
      );
    } catch (_) {
      return null;
    }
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
          results.add(
            MirrorSpeed(
              url,
              got * 1000 / sw.elapsedMilliseconds,
              rangeOk || res.statusCode == 200,
              got,
            ),
          );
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
    // 只有两条路：对象存储的 CDN，和服务器自己的下载口。
    // 服务器在 /api/v1/version 里已经把绝对地址给全了，这里不再拼任何外网地址
    final urls = <String>[];
    for (final u in [
      // 测过速的排前面，最快的那个先上
      ...ranked.map((e) => e.url),
      ...info.mirrors.where((u) => u.startsWith('http')),
      // 服务器自己的下载口永远兜底
      '${AppState.currentServer}/download/${info.apk}',
    ]) {
      if (!urls.contains(u)) urls.add(u);
    }

    var lastErr = '';
    for (var i = 0; i < urls.length && i < 4; i++) {
      if (isCancelled?.call() ?? false) throw Exception('已取消');
      try {
        // 第一条是自家服务器：如果它本地还没缓存，会先自己去拉一份，
        // 这一步可能要几十秒，所以给它更长的等待时间
        await _downloadOne(
          urls[i],
          dest,
          total,
          onProgress,
          isCancelled,
          firstByteTimeout: i == 0
              ? const Duration(seconds: 90)
              : const Duration(seconds: 30),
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
            onProgress(
              got,
              expect > 0 ? expect : got,
              (got - lastBytes) * 1000 / ms,
            );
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
      final r = await _channel.invokeMethod<bool>('installApk', {
        'path': apk.path,
      });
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
