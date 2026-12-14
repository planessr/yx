import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 本机记着的账号：头像、昵称、还有登录凭证。
///
/// 规则（和微信一致）：
///  · 一台手机可以记很多个账号，点头像就能进，不用再敲密码；
///  · 一个账号只留最新的那份凭证，账号在别处登录过，这里的凭证会失效，
///    此时点头像会让他补一次密码；
///  · 退出登录会删掉凭证，但账号本身还留在列表里，方便下次点。
class SavedAccount {
  final int id;
  final String username;
  final String nickname;
  final String avatar;

  /// 登录凭证，空字符串表示这台手机没存（需要重新输密码）
  final String token;

  const SavedAccount({
    required this.id,
    required this.username,
    required this.nickname,
    required this.avatar,
    required this.token,
  });

  bool get ready => token.isNotEmpty;

  String get shownName => nickname.trim().isNotEmpty ? nickname : username;

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'nickname': nickname,
        'avatar': avatar,
        'token': token,
      };

  static SavedAccount fromJson(Map<String, dynamic> j) => SavedAccount(
        id: (j['id'] as num?)?.toInt() ?? 0,
        username: j['username'] as String? ?? '',
        nickname: j['nickname'] as String? ?? '',
        avatar: j['avatar'] as String? ?? '',
        token: j['token'] as String? ?? '',
      );

  SavedAccount copyWith({String? nickname, String? avatar, String? token}) =>
      SavedAccount(
        id: id,
        username: username,
        nickname: nickname ?? this.nickname,
        avatar: avatar ?? this.avatar,
        token: token ?? this.token,
      );
}

class AccountBook {
  static const _key = 'saved_accounts_v1';

  static Future<List<SavedAccount>> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return list
          .whereType<Map>()
          .map((e) => SavedAccount.fromJson(Map<String, dynamic>.from(e)))
          .where((a) => a.id > 0)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<SavedAccount> list) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode(list.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  /// 登录成功后记住这个账号：已经有的就更新资料和凭证，并挪到最前面
  static Future<List<SavedAccount>> upsert(SavedAccount a) async {
    final list = await load();
    list.removeWhere((e) => e.id == a.id);
    list.insert(0, a);
    await save(list);
    return list;
  }

  static Future<List<SavedAccount>> removeById(int id) async {
    final list = await load();
    list.removeWhere((e) => e.id == id);
    await save(list);
    return list;
  }

  /// 只清凭证、账号留着：退出登录后头像还在，点一下补密码就能回来
  static Future<List<SavedAccount>> clearToken(int id) async {
    final list = await load();
    for (var i = 0; i < list.length; i++) {
      if (list[i].id == id) list[i] = list[i].copyWith(token: '');
    }
    await save(list);
    return list;
  }
}