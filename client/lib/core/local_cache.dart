import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// 本地缓存：会话列表、消息、头像。
/// 目的只有一个——本地有的就不再问服务器要，省带宽也省等待。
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

  // ---------------- 会话列表 ----------------

  static Future<void> saveChats(List<Chat> chats) async {
    try {
      final d = await _base();
      final f = File('${d.path}/chats.json');
      final data = chats.map((c) => c.toJson()).toList();
      await f.writeAsString(jsonEncode(data));
    } catch (_) {}
  }

  static Future<List<Chat>> loadChats() async {
    try {
      final d = await _base();
      final f = File('${d.path}/chats.json');
      if (!await f.exists()) return [];
      final raw = await f.readAsString();
      if (raw.isEmpty) return [];
      final list = jsonDecode(raw) as List;
      return list.map((e) => Chat.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  // ---------------- 消息 ----------------

  static Future<void> saveMessages(int chatId, List<Message> msgs) async {
    try {
      final d = await _base();
      final dir = Directory('${d.path}/msgs');
      if (!await dir.exists()) await dir.create(recursive: true);
      // 只留最近的，太老的历史按需再拉
      final cut = msgs.length > 300 ? msgs.sublist(msgs.length - 300) : msgs;
      final f = File('${dir.path}/$chatId.json');
      await f.writeAsString(jsonEncode(cut.map((m) => m.toJson()).toList()));
    } catch (_) {}
  }

  static Future<List<Message>> loadMessages(int chatId) async {
    try {
      final d = await _base();
      final f = File('${d.path}/msgs/$chatId.json');
      if (!await f.exists()) return [];
      final raw = await f.readAsString();
      if (raw.isEmpty) return [];
      final list = jsonDecode(raw) as List;
      return list
          .map((e) => Message.fromJson(e as Map<String, dynamic>))
          .where((m) => m.id > 0)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> dropMessages(int chatId) async {
    try {
      final d = await _base();
      final f = File('${d.path}/msgs/$chatId.json');
      if (await f.exists()) await f.delete();
    } catch (_) {}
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
