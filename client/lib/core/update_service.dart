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

  UpdateInfo({
    required this.version,
    required this.date,
    required this.notes,
    required this.size,
    required this.apk,
    required this.mirrors,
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

  /// 问服务端要最新版本
  /// 返回 null = 已是最新；抛异常 = 问不到（网络或服务端没配好）
  static Future<UpdateInfo?> check() async {
    final res = await http
        .get(Uri.parse('${AppState.kServer}/api/v1/version'))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      throw Exception('服务器返回 ${res.statusCode}');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map || body['ok'] != true) {
      throw Exception('版本信息不完整');
    }
    final data = body['data'];
    if (data is! Map) throw Exception('版本信息不完整');
    final info = UpdateInfo.fromJson(Map<String, dynamic>.from(data));
    if (info == null) throw Exception('版本信息不完整');
    // 哈希一样就是最新，不用打扰
    if (info.version == kBuildSha) return null;
    return info;
  }

  /// 下载进度
  static void Function(int received, int total, double bps)? _progress;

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
    _progress = onProgress;
    final total = info.size > 0 ? info.size : 0;

    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/update');
    if (!await dir.exists()) await dir.create(recursive: true);
    final dest = File('${dir.path}/yingxun-${info.version}.apk');
    if (await dest.exists()) await dest.delete();

    // 探测出来都没速度，就退回直连 GitHub
    final sources = ranked.isNotEmpty
        ? ranked
        : [MirrorSpeed('https://github.com/planessr/yx/releases/latest/download/${info.apk}', 0, true, 0)];

    final raf = await dest.open(mode: FileMode.write);
    if (total > 0) await raf.truncate(total);

    // 两个源同时写一个文件，位置必须互斥，否则串数据
    Future<void> lock = Future.value();
    Future<T> guard<T>(Future<T> Function() fn) {
      final prev = lock;
      final c = Completer<void>();
      lock = c.future;
      return prev.then((_) => fn()).whenComplete(c.complete);
    }

    final received = <int, int>{};
    var lastTick = DateTime.now();
    var lastBytes = 0;
    var curBps = 0.0;

    void tick() {
      final now = DateTime.now();
      final sum = received.values.fold<int>(0, (a, b) => a + b);
      final ms = now.difference(lastTick).inMilliseconds;
      if (ms >= 400) {
        curBps = (sum - lastBytes) * 1000 / ms;
        lastTick = now;
        lastBytes = sum;
      }
      _progress?.call(sum, total, curBps);
    }

    Future<void> grab(MirrorSpeed src, int index, int start, int end) async {
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(src.url));
        req.headers['Range'] = 'bytes=$start-$end';
        final res = await client.send(req).timeout(const Duration(seconds: 20));
        if (res.statusCode != 206 && res.statusCode != 200) {
          throw Exception('HTTP ${res.statusCode}');
        }
        var pos = start;
        // 服务器不认 Range（回 200 整段）时，先把 start 之前的字节丢掉
        var skip = res.statusCode == 206 ? 0 : start;
        final buf = <int>[];

        Future<void> flush() async {
          if (buf.isEmpty) return;
          final data = List<int>.from(buf);
          buf.clear();
          final at = pos;
          pos += data.length;
          await guard(() async {
            await raf.setPosition(at);
            await raf.writeFrom(data);
          });
          received[index] = (received[index] ?? 0) + data.length;
        }

        await for (final chunk in res.stream) {
          if (isCancelled?.call() ?? false) return;
          var c = chunk;
          if (skip > 0) {
            if (c.length <= skip) {
              skip -= c.length;
              continue;
            }
            c = c.sublist(skip);
            skip = 0;
          }
          buf.addAll(c);
          if (buf.length >= 32 * 1024) {
            await flush();
            if (end > 0 && pos > end) break;
            tick();
          }
        }
        await flush();
      } finally {
        client.close();
      }
    }

    try {
      if (total <= 0) {
        // 不知道大小就老实单线程整段下
        await grab(sources.first, 0, 0, 0);
        received[0] = received[0] ?? 0;
      } else if (sources.length >= 2) {
        final half = total ~/ 2;
        final a = grab(sources[0], 0, 0, half - 1);
        final b = grab(sources[1], 1, half, total - 1);
        try {
          await Future.wait([a, b]);
        } catch (_) {
          // 有一个断了，剩下那段用第一个源补齐
          final gotA = received[0] ?? 0;
          final gotB = received[1] ?? 0;
          if (gotA < half) {
            await grab(sources[0], 0, gotA, half - 1);
          }
          if (gotB < total - half) {
            await grab(sources.first, 1, half + gotB, total - 1);
          }
        }
      } else {
        await grab(sources.first, 0, 0, total - 1);
      }
    } finally {
      await raf.close();
      _progress = null;
    }
    return dest;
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