import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// 本地缓存：只放图片类的东西（头像），以及不涉及聊天内容的已读位置。
/// 聊天文字一律只存在服务端，本机不落地。
class LocalCache {
  static Directory? _dir;

  static Future<Directory> _base() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}/cache');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  /// 把 cache 目录整个清空，返回释放的字节数
  static Future<int> clearAll() async {
    var freed = 0;
    try {
      final d = await _base();
      await for (final e in d.list(recursive: true)) {
        try {
          if (e is File) {
            freed += await e.length();
            await e.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}
    return freed;
  }

  // ---------------- 对方的已读位置 ----------------

  /// 存一份「对方读到哪条」，服务端某次没带回来时也不会把双勾冲掉
  static Future<void> savePeerReads(Map<int, int> map) async {
    try {
      final d = await _base();
      await File('${d.path}/peer_reads.json')
          .writeAsString(jsonEncode(map.map((k, v) => MapEntry('$k', v))));
    } catch (_) {}
  }

  static Future<Map<int, int>> loadPeerReads() async {
    try {
      final d = await _base();
      final f = File('${d.path}/peer_reads.json');
      if (!await f.exists()) return {};
      final raw = await f.readAsString();
      if (raw.isEmpty) return {};
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m.map((k, v) => MapEntry(int.parse(k), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  // ---------------- 自己的资料 ----------------

  static Future<void> saveMe(User u) async {
    try {
      final d = await _base();
      await File('${d.path}/me.json').writeAsString(jsonEncode(u.toJson()));
    } catch (_) {}
  }

  static Future<User?> loadMe() async {
    try {
      final d = await _base();
      final f = File('${d.path}/me.json');
      if (!await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.isEmpty) return null;
      return User.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  // ---------------- 头像 ----------------

  /// 头像存本地一份，key 变了才重新下
  static Future<File?> avatarFile(int userId, String key) async {
    try {
      final d = await _base();
      final dir = Directory('${d.path}/avatars');
      if (!await dir.exists()) await dir.create(recursive: true);
      final f = File('${dir.path}/${userId}_${key.hashCode}.img');
      return f;
    } catch (_) {
      return null;
    }
  }

  /// 清掉某个用户以前存过的旧头像
  static Future<void> cleanOldAvatars(int userId, String keepPath) async {
    try {
      final d = await _base();
      final dir = Directory('${d.path}/avatars');
      if (!await dir.exists()) return;
      await for (final e in dir.list()) {
        if (e is File && e.path.contains('/${userId}_') && e.path != keepPath) {
          await e.delete();
        }
      }
    } catch (_) {}
  }
}
