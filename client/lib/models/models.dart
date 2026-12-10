class User {
  final int id;
  final String username;
  final String nickname;
  final String avatar;
  final bool online;
  final int lastSeen;

  const User({
    required this.id,
    required this.username,
    required this.nickname,
    required this.avatar,
    required this.online,
    required this.lastSeen,
  });

  factory User.fromJson(Map<String, dynamic> j) => User(
        id: (j['id'] as num).toInt(),
        username: j['username'] as String? ?? '',
        nickname: j['nickname'] as String? ?? '',
        avatar: j['avatar'] as String? ?? '',
        online: j['online'] as bool? ?? false,
        lastSeen: (j['last_seen'] as num?)?.toInt() ?? 0,
      );

  User copyWith({bool? online, int? lastSeen}) => User(
        id: id,
        username: username,
        nickname: nickname,
        avatar: avatar,
        online: online ?? this.online,
        lastSeen: lastSeen ?? this.lastSeen,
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
  final MsgStatus status;

  const Message({
    required this.id,
    required this.chatId,
    required this.senderId,
    required this.clientMsgId,
    required this.type,
    required this.text,
    required this.replyTo,
    required this.createdAt,
    this.status = MsgStatus.sent,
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
      );

  Message copyWith({int? id, MsgStatus? status}) => Message(
        id: id ?? this.id,
        chatId: chatId,
        senderId: senderId,
        clientMsgId: clientMsgId,
        type: type,
        text: text,
        replyTo: replyTo,
        createdAt: createdAt,
        status: status ?? this.status,
      );
}

class Chat {
  final int id;
  final String type;
  final String title;
  final User? peer;
  final Message? lastMessage;
  final int unreadCount;
  final int updatedAt;

  const Chat({
    required this.id,
    required this.type,
    required this.title,
    this.peer,
    this.lastMessage,
    required this.unreadCount,
    required this.updatedAt,
  });

  factory Chat.fromJson(Map<String, dynamic> j) => Chat(
        id: (j['id'] as num).toInt(),
        type: j['type'] as String? ?? 'direct',
        title: j['title'] as String? ?? '',
        peer: j['peer'] == null ? null : User.fromJson(j['peer'] as Map<String, dynamic>),
        lastMessage: j['last_message'] == null
            ? null
            : Message.fromJson(j['last_message'] as Map<String, dynamic>),
        unreadCount: (j['unread_count'] as num?)?.toInt() ?? 0,
        updatedAt: (j['updated_at'] as num?)?.toInt() ?? 0,
      );

  Chat copyWith({
    String? title,
    User? peer,
    Message? lastMessage,
    int? unreadCount,
    int? updatedAt,
  }) =>
      Chat(
        id: id,
        type: type,
        title: title ?? this.title,
        peer: peer ?? this.peer,
        lastMessage: lastMessage ?? this.lastMessage,
        unreadCount: unreadCount ?? this.unreadCount,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}