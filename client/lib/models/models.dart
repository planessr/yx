import 'dart:convert';

import '../core/call_record.dart';
import '../core/game_invite_mark.dart';
import '../core/rich_mark.dart';

class User {
  final int id;
  final String username;
  final String nickname;
  final String avatar;
  final bool online;
  final int lastSeen;
  // 资料卡上的补充信息，0 或空字符串表示没填，界面上就不显示
  final int age;
  final String region;
  final String gender;

  /// 管理员：能往「萤讯团队」频道里发言
  final bool isAdmin;

  /// 脱敏邮箱，如 ab***@qq.com；没绑就是空
  final String email;
  final bool emailBound;

  /// 新设备登录是否需要邮箱验证
  final bool secureLogin;

  /// 拍一拍后缀：别人双击我头像时显示「拍了拍我的___」
  final String pokeSuffix;

  /// 好友备注名：只有我自己设了才有，别人看不到
  final String remark;

  const User({
    required this.id,
    required this.username,
    required this.nickname,
    required this.avatar,
    required this.online,
    required this.lastSeen,
    this.age = 0,
    this.region = '',
    this.gender = '',
    this.isAdmin = false,
    this.email = '',
    this.emailBound = false,
    this.secureLogin = true,
    this.pokeSuffix = '',
    this.remark = '',
  });

  /// 界面上显示的名字：有备注就用备注
  String get displayName => remark.isNotEmpty ? remark : nickname;

  factory User.fromJson(Map<String, dynamic> j) => User(
    id: (j['id'] as num).toInt(),
    username: j['username'] as String? ?? '',
    nickname: j['nickname'] as String? ?? '',
    avatar: j['avatar'] as String? ?? '',
    online: j['online'] as bool? ?? false,
    lastSeen: (j['last_seen'] as num?)?.toInt() ?? 0,
    age: (j['age'] as num?)?.toInt() ?? 0,
    region: j['region'] as String? ?? '',
    gender: j['gender'] as String? ?? '',
    isAdmin: j['is_admin'] as bool? ?? false,
    email: j['email'] as String? ?? '',
    emailBound: j['email_bound'] as bool? ?? false,
    secureLogin: j['secure_login'] as bool? ?? true,
    pokeSuffix: j['poke_suffix'] as String? ?? '',
    remark: j['remark'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'username': username,
    'nickname': nickname,
    'avatar': avatar,
    'online': online,
    'last_seen': lastSeen,
    if (age > 0) 'age': age,
    if (region.isNotEmpty) 'region': region,
    if (gender.isNotEmpty) 'gender': gender,
    if (isAdmin) 'is_admin': true,
    if (email.isNotEmpty) 'email': email,
    'email_bound': emailBound,
    'secure_login': secureLogin,
    if (remark.isNotEmpty) 'remark': remark,
  };

  User copyWith({
    bool? online,
    int? lastSeen,
    String? nickname,
    String? avatar,
    String? username,
    String? email,
    bool? emailBound,
    bool? secureLogin,
    int? age,
    String? region,
    String? gender,
    String? pokeSuffix,
    String? remark,
  }) => User(
    id: id,
    username: username ?? this.username,
    nickname: nickname ?? this.nickname,
    avatar: avatar ?? this.avatar,
    online: online ?? this.online,
    lastSeen: lastSeen ?? this.lastSeen,
    age: age ?? this.age,
    region: region ?? this.region,
    gender: gender ?? this.gender,
    isAdmin: isAdmin,
    email: email ?? this.email,
    emailBound: emailBound ?? this.emailBound,
    secureLogin: secureLogin ?? this.secureLogin,
    pokeSuffix: pokeSuffix ?? this.pokeSuffix,
    remark: remark ?? this.remark,
  );
}

/// 图片或视频附件
class Media {
  final int id; // 服务端文件编号，下载、确认都靠它
  final String url;
  final int width;
  final int height;
  final int size;
  final int duration; // 视频或语音时长，秒
  final int thumbId; // 缩略图编号，聊天列表里先显示这张小图
  final bool original; // 是否原图
  final String name; // 原始文件名，文件消息用

  const Media({
    this.id = 0,
    this.url = '',
    this.width = 0,
    this.height = 0,
    this.size = 0,
    this.duration = 0,
    this.thumbId = 0,
    this.original = false,
    this.name = '',
  });

  factory Media.fromJson(Map<String, dynamic> j) => Media(
    id: (j['id'] as num?)?.toInt() ?? 0,
    url: j['url'] as String? ?? '',
    width: (j['width'] as num?)?.toInt() ?? 0,
    height: (j['height'] as num?)?.toInt() ?? 0,
    size: (j['size'] as num?)?.toInt() ?? 0,
    duration: (j['duration'] as num?)?.toInt() ?? 0,
    thumbId: (j['thumb_id'] as num?)?.toInt() ?? 0,
    original: j['original'] as bool? ?? false,
    name: j['name'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'width': width,
    'height': height,
    'size': size,
    'duration': duration,
    if (thumbId > 0) 'thumb_id': thumbId,
    'original': original,
    if (name.isNotEmpty) 'name': name,
  };

  Media copyWith({
    int? id,
    int? width,
    int? height,
    int? size,
    bool? original,
  }) => Media(
    id: id ?? this.id,
    url: url,
    thumbId: thumbId,
    width: width ?? this.width,
    height: height ?? this.height,
    size: size ?? this.size,
    duration: duration,
    original: original ?? this.original,
  );
}

enum MsgStatus { sending, sent, failed }

class Message {
  final int id; // 0 表示还在本地排队
  final int chatId;
  final int senderId;
  final String clientMsgId;
  final String type;
  final String text;
  final int replyTo;
  final int createdAt;

  /// 改过的时间，0 表示没改过
  final int editedAt;
  final MsgStatus status;
  final Media? media;

  /// 表情回应：{'❤️': [用户编号...], '😂': [...]}
  final Map<String, List<int>> reactions;

  /// 本地文件路径，只在发送过程中用，用来显示缩略图
  final String? localPath;

  const Message({
    required this.id,
    required this.chatId,
    required this.senderId,
    required this.clientMsgId,
    required this.type,
    required this.text,
    required this.replyTo,
    required this.createdAt,
    this.editedAt = 0,
    this.status = MsgStatus.sent,
    this.media,
    this.localPath,
    this.reactions = const {},
  });

  factory Message.fromJson(Map<String, dynamic> j) => Message(
    id: (j['id'] as num).toInt(),
    chatId: (j['chat_id'] as num).toInt(),
    senderId: (j['sender_id'] as num).toInt(),
    clientMsgId: j['client_msg_id'] as String? ?? '',
    type: j['type'] as String? ?? 'text',
    text: j['text'] as String? ?? '',
    replyTo: (j['reply_to'] as num?)?.toInt() ?? 0,
    createdAt: (j['created_at'] as num).toInt(),
    editedAt: (j['edited_at'] as num?)?.toInt() ?? 0,
    media: j['media'] == null
        ? null
        : Media.fromJson(j['media'] as Map<String, dynamic>),
    reactions: _parseReactions(j['reactions']),
  );

  static Map<String, List<int>> _parseReactions(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return const {};
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, List<int>>{};
      m.forEach((k, v) {
        if (v is List) {
          final ids = v
              .whereType<num>()
              .map((e) => e.toInt())
              .where((e) => e > 0)
              .toList();
          if (ids.isNotEmpty) out[k] = ids;
        }
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  Message copyWith({
    int? id,
    MsgStatus? status,
    Media? media,
    String? localPath,
    String? text,
    int? editedAt,
    Map<String, List<int>>? reactions,
  }) => Message(
    id: id ?? this.id,
    chatId: chatId,
    senderId: senderId,
    clientMsgId: clientMsgId,
    type: type,
    text: text ?? this.text,
    replyTo: replyTo,
    createdAt: createdAt,
    editedAt: editedAt ?? this.editedAt,
    status: status ?? this.status,
    media: media ?? this.media,
    localPath: localPath ?? this.localPath,
    reactions: reactions ?? this.reactions,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'chat_id': chatId,
    'sender_id': senderId,
    'client_msg_id': clientMsgId,
    'type': type,
    'text': text,
    'reply_to': replyTo,
    'created_at': createdAt,
    'edited_at': editedAt,
    if (media != null) 'media': media!.toJson(),
  };

  /// 会话列表里显示的简短描述
  String get preview {
    if (type == 'text') {
      final inv = inviteSummary(text);
      if (inv != null) return inv;
      if (hasUnknownCard(text)) return '〔请更新版本查看〕';
      final plain = stripCardMarks(text);
      if (plain != text) return plain.isEmpty ? '〔新卡片〕' : plain;
    }
    if (type == 'image') return '[图片]';
    if (type == 'video') return '[视频]';
    if (type == 'audio') return '[语音]';
    if (type == 'file') return '[文件] ${media?.name ?? ''}'.trim();
    if (type == 'call') return CallRecord.previewOf(text);
    if (type == 'sticker') return '[贴纸]';
    if (type == 'poke') return '拍了拍你';
    if (type == 'location') return '[位置]';
    return text;
  }
}

class Chat {
  final int id;
  final String type;
  final String title;
  final User? peer;
  final Message? lastMessage;
  final int unreadCount;
  final int updatedAt;
  final bool pinned;

  const Chat({
    required this.id,
    required this.type,
    required this.title,
    this.peer,
    this.lastMessage,
    required this.unreadCount,
    required this.updatedAt,
    this.pinned = false,
  });

  factory Chat.fromJson(Map<String, dynamic> j) => Chat(
    id: (j['id'] as num).toInt(),
    type: j['type'] as String? ?? 'direct',
    title: j['title'] as String? ?? '',
    peer: j['peer'] == null
        ? null
        : User.fromJson(j['peer'] as Map<String, dynamic>),
    lastMessage: j['last_message'] == null
        ? null
        : Message.fromJson(j['last_message'] as Map<String, dynamic>),
    unreadCount: (j['unread_count'] as num?)?.toInt() ?? 0,
    updatedAt: (j['updated_at'] as num?)?.toInt() ?? 0,
    pinned: j['pinned'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'title': title,
    if (peer != null) 'peer': peer!.toJson(),
    if (lastMessage != null) 'last_message': lastMessage!.toJson(),
    'unread_count': unreadCount,
    'updated_at': updatedAt,
    'pinned': pinned,
  };

  Chat copyWith({
    String? title,
    User? peer,
    Message? lastMessage,
    int? unreadCount,
    int? updatedAt,
    bool? pinned,
  }) => Chat(
    id: id,
    type: type,
    title: title ?? this.title,
    peer: peer ?? this.peer,
    lastMessage: lastMessage ?? this.lastMessage,
    unreadCount: unreadCount ?? this.unreadCount,
    updatedAt: updatedAt ?? this.updatedAt,
    pinned: pinned ?? this.pinned,
  );
}

/// 好友申请
class FriendRequest {
  final int id;
  final int fromId;
  final int toId;
  final String status; // pending / accepted / rejected
  final String message;
  final int createdAt;
  final int updatedAt;
  final User? peer;

  const FriendRequest({
    required this.id,
    required this.fromId,
    this.toId = 0,
    this.status = 'pending',
    this.message = '',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.peer,
  });

  /// 我发出去的申请（别人申请我是 false）
  bool outgoingFrom(int meId) => fromId == meId;

  factory FriendRequest.fromJson(Map<String, dynamic> j) => FriendRequest(
    id: (j['id'] as num?)?.toInt() ?? 0,
    fromId: (j['from_id'] as num?)?.toInt() ?? 0,
    toId: (j['to_id'] as num?)?.toInt() ?? 0,
    status: j['status'] as String? ?? 'pending',
    message: j['message'] as String? ?? '',
    createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
    updatedAt: (j['updated_at'] as num?)?.toInt() ?? 0,
    peer: j['peer'] == null
        ? null
        : User.fromJson(j['peer'] as Map<String, dynamic>),
  );
}

/// 一起养的萤火虫：两个人共养一只，成长值和心情都存在服务端
class PetState {
  final int chatId;
  final String name;
  final int exp;
  final int level;
  final int cur; // 这一级已经攒了多少
  final int need; // 这一级还差多少
  final int vibe; // 心情 0..100
  final int streak; // 连续照料天数
  final int days; // 一起养了多少天
  final int feedsLeft;
  final int playsLeft;
  final bool canTouch;
  final int touchLeftMs;
  final int gain; // 刚刚这次动作涨了多少
  final String stage;

  // 领养：0 还没申请 / 1 一方申请了等对方点头 / 2 已经领养
  final int claimState;
  final int claimBy;
  final int claimHint;
  final int streakDays; // 连续聊天几天
  final bool canClaim; // 够 3 天、还没申请

  const PetState({
    required this.chatId,
    required this.name,
    required this.exp,
    required this.level,
    required this.cur,
    required this.need,
    required this.vibe,
    required this.streak,
    required this.days,
    required this.feedsLeft,
    required this.playsLeft,
    required this.canTouch,
    required this.touchLeftMs,
    required this.gain,
    required this.stage,
    this.claimState = 0,
    this.claimBy = 0,
    this.claimHint = 0,
    this.streakDays = 0,
    this.canClaim = false,
  });

  /// 领养了才在聊天页飘出来
  bool get claimed => claimState == 2;

  /// 还差几天才够领养
  int get daysLeft => streakDays >= 3 ? 0 : 3 - streakDays;

  factory PetState.fromJson(Map<String, dynamic> j) => PetState(
    chatId: (j['chat_id'] as num?)?.toInt() ?? 0,
    name: j['name'] as String? ?? '小萤',
    exp: (j['exp'] as num?)?.toInt() ?? 0,
    level: (j['level'] as num?)?.toInt() ?? 1,
    cur: (j['cur'] as num?)?.toInt() ?? 0,
    need: (j['need'] as num?)?.toInt() ?? 120,
    vibe: (j['vibe'] as num?)?.toInt() ?? 70,
    streak: (j['streak'] as num?)?.toInt() ?? 1,
    days: (j['days'] as num?)?.toInt() ?? 1,
    feedsLeft: (j['feeds_left'] as num?)?.toInt() ?? 0,
    playsLeft: (j['plays_left'] as num?)?.toInt() ?? 0,
    canTouch: j['can_touch'] as bool? ?? false,
    touchLeftMs: (j['touch_left_ms'] as num?)?.toInt() ?? 0,
    gain: (j['gain'] as num?)?.toInt() ?? 0,
    stage: j['stage'] as String? ?? '萤火',
    claimState: (j['claim_state'] as num?)?.toInt() ?? 0,
    claimBy: (j['claim_by'] as num?)?.toInt() ?? 0,
    claimHint: (j['claim_hint'] as num?)?.toInt() ?? 0,
    streakDays: (j['streak_days'] as num?)?.toInt() ?? 0,
    canClaim: j['can_claim'] as bool? ?? false,
  );

  double get progress => need <= 0 ? 1 : (cur / need).clamp(0.0, 1.0);
}
