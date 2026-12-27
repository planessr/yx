import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'device_info.dart';

import 'package:http/http.dart' as http;

import '../models/models.dart';
import 'build_info.dart';

/// 直传凭证：往 uploadUrl 推文件，成功后用 id 发消息
class PresignTicket {
  final int id;
  final String uploadUrl;
  PresignTicket({required this.id, required this.uploadUrl});
}

/// 附件是否走「手机直传对象存储」。
/// 打开时：手机直接把文件推给你配的对象存储，服务器只存一条记录，不占服务器带宽和磁盘；
/// 推送失败（密钥过期、桶权限变了）会自动退回服务端自己的磁盘，不会让消息发不出去。
const bool kDirectUpload = true;

class ApiException implements Exception {
  final String message;

  /// HTTP 状态码，网络层失败时为 0。用来区分「登录过期」和「网络不通」
  final int status;
  ApiException(this.message, [this.status = 0]);

  bool get unauthorized => status == 401;

  @override
  String toString() => message;
}

/// 用户主动取消发送：cancel() 会立刻掐断底层上传连接。
class UploadCancelled implements Exception {
  const UploadCancelled();

  @override
  String toString() => '已取消发送';
}

/// 一次上传的取消句柄。AppState 按 clientMsgId 持有，长按删除时调用 cancel。
class UploadToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  void Function()? _onCancel;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }

  /// uploadDirect 每次新建 HttpClient 时把「强制关闭」绑上来
  void bind(void Function() close) => _onCancel = close;

  void unbind() => _onCancel = null;
}

class ApiClient {
  String baseUrl;
  String? token;

  ApiClient({this.baseUrl = 'http://127.0.0.1:8088', this.token});

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> get _headers => {
    'Content-Type': 'application/json; charset=utf-8',
    // 服务端据此在后台显示每个人装的是哪个版本
    'X-App-Version': kBuildSha,
    'X-App-OS': 'android',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<dynamic> _request(
    String method,
    String path, {
    Object? body,
    Duration? timeout,
  }) async {
    final to = timeout ?? const Duration(seconds: 10);
    late http.Response res;
    try {
      if (method == 'GET') {
        res = await http.get(_uri(path), headers: _headers).timeout(to);
      } else {
        res = await http
            .post(_uri(path), headers: _headers, body: jsonEncode(body ?? {}))
            .timeout(to);
      }
    } catch (e) {
      // 超时和连不上都归到 status=0，上层可以据此做一次幂等重试
      throw ApiException('连不上服务器，请检查网络后重试', 0);
    }

    if (res.statusCode == 401) {
      throw ApiException('登录状态已失效，请重新登录', 401);
    }

    Map<String, dynamic> json;
    try {
      json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException('服务器开小差了，请稍后再试', res.statusCode);
    }
    if (json['ok'] != true) {
      throw ApiException(json['error']?.toString() ?? '请求失败', res.statusCode);
    }
    return json['data'];
  }

  /// 注册页要用的开关：邀请码是否必填、邮局配好没有
  Future<Map<String, dynamic>> authConfig() async {
    final data = await _request('GET', '/api/v1/auth/config');
    return data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> register(
    String username,
    String password,
    String nickname, {
    String invite = '',
    String email = '',
    String emailCode = '',
  }) async {
    final data = await _request(
      'POST',
      '/api/v1/auth/register',
      body: {
        'username': username,
        'password': password,
        'nickname': nickname,
        if (invite.isNotEmpty) 'invite': invite,
        if (email.isNotEmpty) 'email': email,
        if (emailCode.isNotEmpty) 'email_code': emailCode,
        'device_id': await DeviceInfo.id(),
        'device_name': DeviceInfo.name,
      },
    );
    return data as Map<String, dynamic>;
  }

  /// 账号栏可以填用户名，也可以填邮箱
  Future<Map<String, dynamic>> login(String username, String password) async {
    final data = await _request(
      'POST',
      '/api/v1/auth/login',
      body: {
        'username': username,
        'password': password,
        'device_id': await DeviceInfo.id(),
        'device_name': DeviceInfo.name,
      },
    );
    return data as Map<String, dynamic>;
  }

  /// 新设备登录时提交邮箱验证码，换回 token
  Future<Map<String, dynamic>> loginVerify(String ticket, String code) async {
    final data = await _request(
      'POST',
      '/api/v1/auth/login/verify',
      body: {
        'ticket': ticket,
        'code': code,
        'device_id': await DeviceInfo.id(),
        'device_name': DeviceInfo.name,
      },
    );
    return data as Map<String, dynamic>;
  }

  /// 邮箱验证码免密登录
  Future<Map<String, dynamic>> loginWithEmail(String email, String code) async {
    final data = await _request(
      'POST',
      '/api/v1/auth/login/email',
      body: {
        'email': email,
        'code': code,
        'device_id': await DeviceInfo.id(),
        'device_name': DeviceInfo.name,
      },
    );
    return data as Map<String, dynamic>;
  }

  /// 发邮箱验证码：register / login / reset
  Future<Map<String, dynamic>> sendEmailCode(
    String email,
    String purpose,
  ) async {
    final data = await _request(
      'POST',
      '/api/v1/auth/email/code',
      body: {'email': email, 'purpose': purpose},
    );
    return data as Map<String, dynamic>;
  }

  /// 登录状态下发码：password / bind_old / bind_new
  Future<Map<String, dynamic>> sendMyEmailCode(
    String purpose, {
    String email = '',
  }) async {
    final data = await _request(
      'POST',
      '/api/v1/me/email/code',
      body: {'purpose': purpose, if (email.isNotEmpty) 'email': email},
    );
    return data as Map<String, dynamic>;
  }

  Future<void> resetPassword(
    String email,
    String code,
    String newPassword,
  ) async {
    await _request(
      'POST',
      '/api/v1/auth/password/reset',
      body: {'email': email, 'code': code, 'new_password': newPassword},
    );
  }

  /// 改密码：绑了邮箱传 code，老账号传旧密码
  Future<void> changePassword({
    String code = '',
    String oldPassword = '',
    required String newPassword,
  }) async {
    await _request(
      'POST',
      '/api/v1/me/password',
      body: {
        'new_password': newPassword,
        if (code.isNotEmpty) 'code': code,
        if (oldPassword.isNotEmpty) 'old_password': oldPassword,
      },
    );
  }

  Future<void> bindEmail({
    String oldCode = '',
    required String newEmail,
    required String newCode,
  }) async {
    await _request(
      'POST',
      '/api/v1/me/email/bind',
      body: {
        'new_email': newEmail,
        'new_code': newCode,
        if (oldCode.isNotEmpty) 'old_code': oldCode,
      },
    );
  }

  Future<bool> setSecureLogin(bool on) async {
    final data = await _request(
      'POST',
      '/api/v1/me/security',
      body: {'secure_login': on},
    );
    return (data as Map<String, dynamic>)['secure_login'] as bool? ?? on;
  }

  Future<List<Map<String, dynamic>>> listDevices() async {
    final data = await _request('GET', '/api/v1/me/devices');
    return ((data as Map<String, dynamic>)['devices'] as List? ?? [])
        .map((e) => e as Map<String, dynamic>)
        .toList();
  }

  Future<void> removeDevice(String deviceId) async {
    await _request(
      'POST',
      '/api/v1/me/devices/remove',
      body: {'device_id': deviceId},
    );
  }

  Future<User> me() async {
    return User.fromJson(
      await _request('GET', '/api/v1/me') as Map<String, dynamic>,
    );
  }

  Future<List<User>> searchUsers(String q) async {
    final data = await _request(
      'GET',
      '/api/v1/users?q=${Uri.encodeComponent(q)}',
    );
    return (data as List)
        .map((e) => User.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<List<Chat>> listChats() async {
    final data = await _request('GET', '/api/v1/chats');
    return (data as List)
        .map((e) => Chat.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<Chat> createDirect(int peerId) async {
    final data = await _request(
      'POST',
      '/api/v1/chats/direct',
      body: {'peer_id': peerId},
    );
    return Chat.fromJson(data as Map<String, dynamic>);
  }

  Future<MessagePage> messages(
    int chatId, {
    int beforeId = 0,
    int limit = 30,
    int afterId = 0,
  }) async {
    final q = afterId > 0
        ? '?after_id=$afterId'
        : (beforeId > 0
              ? '?before_id=$beforeId&limit=$limit'
              : '?limit=$limit');
    final data = await _request(
      'GET',
      '/api/v1/chats/$chatId/messages$q',
    ) as Map<String, dynamic>;
    return MessagePage.fromJson(data);
  }

  /// 聊天记录关键词搜索（服务端解密后比对）
  Future<MessageSlice> searchMessages(
    int chatId,
    String query, {
    int limit = 50,
  }) async {
    final data = await _request(
      'GET',
      '/api/v1/chats/$chatId/search?q=${Uri.encodeQueryComponent(query)}&limit=$limit',
    ) as Map<String, dynamic>;
    return MessageSlice.fromJson(data);
  }

  /// 会话里的图片 / 视频 / 文件清单
  Future<MessageSlice> chatMedia(
    int chatId, {
    String kind = 'image',
    int beforeId = 0,
    int limit = 60,
  }) async {
    final b = beforeId > 0 ? '&before_id=$beforeId' : '';
    final data = await _request(
      'GET',
      '/api/v1/chats/$chatId/media?kind=$kind&limit=$limit$b',
    ) as Map<String, dynamic>;
    return MessageSlice.fromJson(data);
  }

  Future<Message> sendMessage(
    int chatId,
    String text, {
    String? clientMsgId,
    int replyTo = 0,
    String type = 'text',
    Media? media,
  }) async {
    final data = await _request(
      'POST',
      '/api/v1/chats/$chatId/messages',
      body: {
        'client_msg_id': clientMsgId ?? '',
        'type': type,
        'text': text,
        'reply_to': replyTo,
        if (media != null) 'media': media.toJson(),
      },
      // 发消息要落库+推送给在线成员，弱网下给足时间；超时后上层会用同一
      // client_msg_id 幂等重试，不会重复发
      timeout: const Duration(seconds: 30),
    );
    return Message.fromJson(data as Map<String, dynamic>);
  }

  /// 给消息点一个表情回应；同一个表情再点一次就是取消
  Future<String> react(int messageId, String emoji) async {
    final d = await _request(
      'POST',
      '/api/v1/messages/$messageId/react',
      body: {'emoji': emoji},
    ) as Map<String, dynamic>;
    return d['reactions'] as String? ?? '';
  }

  /// 双人对局心跳：把这一方的动作转给对方（不落库）
  Future<void> gameRelay(
    int chatId,
    String kind,
    Map<String, dynamic> payload,
  ) async {
    await _request(
      'POST',
      '/api/v1/chats/$chatId/game',
      body: {'kind': kind, 'payload': payload},
    );
  }

  // ---------- 一起养的萤火虫 ----------
  Future<Map<String, dynamic>> petState(int chatId) async {
    final j = await _request('GET', '/api/v1/chats/$chatId/pet');
    return Map<String, dynamic>.from(j as Map);
  }

  Future<Map<String, dynamic>> petAction(int chatId, String kind) async {
    final j = await _request(
      'POST',
      '/api/v1/chats/$chatId/pet/action',
      body: {'kind': kind},
    );
    return Map<String, dynamic>.from(j as Map);
  }

  /// 发起领养：对方同意才算数
  Future<Map<String, dynamic>> petClaim(int chatId) async {
    final j = await _request('POST', '/api/v1/chats/$chatId/pet/claim');
    return Map<String, dynamic>.from(j as Map);
  }

  Future<Map<String, dynamic>> petClaimAnswer(int chatId, bool agree) async {
    final j = await _request(
      'POST',
      '/api/v1/chats/$chatId/pet/claim/answer',
      body: {'agree': agree},
    );
    return Map<String, dynamic>.from(j as Map);
  }

  /// "先不要"：这张卡以后不再弹
  Future<Map<String, dynamic>> petDismiss(int chatId) async {
    final j = await _request('POST', '/api/v1/chats/$chatId/pet/dismiss');
    return Map<String, dynamic>.from(j as Map);
  }

  Future<Map<String, dynamic>> petName(int chatId, String name) async {
    final j = await _request(
      'POST',
      '/api/v1/chats/$chatId/pet/name',
      body: {'name': name},
    );
    return Map<String, dynamic>.from(j as Map);
  }

  // ---------- 好友 ----------

  Future<List<User>> friends() async {
    final d = await _request('GET', '/api/v1/friends') as Map<String, dynamic>;
    final list = (d['friends'] as List?) ?? [];
    return list.map((e) => User.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<List<FriendRequest>> friendRequests() async {
    final d = await _request(
      'GET',
      '/api/v1/friends/requests',
    ) as Map<String, dynamic>;
    final list = (d['requests'] as List?) ?? [];
    return list
        .map((e) => FriendRequest.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 全部好友申请记录：别人申请我的、我申请别人的，含已同意 / 已拒绝
  Future<List<FriendRequest>> friendHistory() async {
    final d = await _request(
      'GET',
      '/api/v1/friends/history',
    ) as Map<String, dynamic>;
    final list = (d['requests'] as List?) ?? [];
    return list
        .map((e) => FriendRequest.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 给好友设备注（空字符串就是清掉）
  Future<String> setFriendRemark(int userId, String remark) async {
    final d = await _request(
      'POST',
      '/api/v1/friends/remark',
      body: {'user_id': userId, 'remark': remark},
    ) as Map<String, dynamic>;
    return d['remark'] as String? ?? remark;
  }

  Future<bool> requestFriend(int userId, String message) async {
    final d = await _request(
      'POST',
      '/api/v1/friends/request',
      body: {'user_id': userId, 'message': message},
    ) as Map<String, dynamic>;
    return d['auto_accepted'] == true;
  }

  Future<void> respondFriend(int id, bool accept) async {
    await _request(
      'POST',
      '/api/v1/friends/respond',
      body: {'id': id, 'accept': accept},
    );
  }

  /// 拉黑：服务端会顺手把好友关系断掉，之后双方都发不出消息、打不通电话
  Future<void> blockUser(int userId) async {
    await _request('POST', '/api/v1/friends/block', body: {'user_id': userId});
  }

  /// 当前节日挂件模式（空串 = 关闭），公开接口不用登录
  Future<String> festivalMode() async {
    final data = await _request('GET', '/api/v1/festival');
    if (data is Map) return (data['mode'] as String?) ?? '';
    return '';
  }

  /// 附件大小上限（MB），后台可改，客户端别写死
  Future<Map<String, int>> limits() async {
    final data = await _request('GET', '/api/v1/limits');
    final m = data as Map<String, dynamic>;
    int g(String k, int d) => (m[k] as num?)?.toInt() ?? d;
    return {
      'image': g('image', 20),
      'video': g('video', 50),
      'audio': g('audio', 8),
      'file': g('file', 20),
    };
  }

  /// 关系状态：有没有好友、我拉黑了他没有、他拉黑了我没有
  /// 生成附件直链：对方复制到浏览器就能下载，不用装 App、不用登录
  Future<String> shareMedia(int mediaId) async {
    final data = await _request('POST', '/api/v1/media/$mediaId/share');
    final d = data as Map<String, dynamic>;
    return (d['url'] ?? '').toString();
  }

  Future<Map<String, dynamic>> friendRelation(int userId) async {
    final data = await _request(
      'GET',
      '/api/v1/friends/relation?user_id=$userId',
    );
    return data as Map<String, dynamic>;
  }

  Future<void> unblockUser(int userId) async {
    await _request(
      'POST',
      '/api/v1/friends/unblock',
      body: {'user_id': userId},
    );
  }

  /// 删除聊天记录：both 为 true 时连对方那边一起清
  Future<void> clearChat(int chatId, {bool both = false}) async {
    await _request('POST', '/api/v1/chats/$chatId/clear', body: {'both': both});
  }

  Future<void> setChatPinned(int chatId, bool pinned) async {
    await _request(
      'POST',
      '/api/v1/chats/$chatId/pin',
      body: {'pinned': pinned},
    );
  }

  Future<void> removeFriend(int userId) async {
    await _request('POST', '/api/v1/friends/remove', body: {'user_id': userId});
  }

  // ---------- 资料 ----------

  Future<User> updateProfile({
    String? nickname,
    int? avatarMediaId,
    int? age,
    String? region,
    String? gender,
    String? pokeSuffix,
  }) async {
    final d = await _request(
      'POST',
      '/api/v1/me/profile',
      body: {
        'nickname': nickname ?? '',
        'avatar_media_id': avatarMediaId ?? 0,
        // 不传就不动，传空就是清空
        if (age != null) 'age': age,
        if (region != null) 'region': region,
        if (gender != null) 'gender': gender,
        if (pokeSuffix != null) 'poke_suffix': pokeSuffix,
      },
    ) as Map<String, dynamic>;
    return User.fromJson(d['user'] as Map<String, dynamic>);
  }

  /// 头像直传服务器本地，不经过对象存储
  Future<User> uploadAvatar(File file) async {
    final req = http.MultipartRequest('POST', _uri('/api/v1/me/avatar'));
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    req.files.add(await http.MultipartFile.fromPath('file', file.path));
    http.StreamedResponse res;
    try {
      res = await req.send().timeout(const Duration(minutes: 2));
    } catch (e) {
      throw ApiException('上传失败，请检查网络后重试');
    }
    final body = await res.stream.bytesToString();
    final json = jsonDecode(body) as Map<String, dynamic>;
    if (json['ok'] != true) {
      throw ApiException(json['error']?.toString() ?? '上传失败');
    }
    return User.fromJson(
      (json['data'] as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  Future<User> updateUsername(String username) async {
    final d = await _request(
      'POST',
      '/api/v1/me/username',
      body: {'username': username},
    ) as Map<String, dynamic>;
    return User.fromJson(d['user'] as Map<String, dynamic>);
  }

  /// 上传图片或视频，回调返回 0~1 的上传进度
  Future<int> uploadFile(
    File file, {
    void Function(double)? onProgress,
    String role = '',
  }) async {
    final size = await file.length();
    final name = file.path.split(Platform.pathSeparator).last;
    var sent = 0;

    final stream = file.openRead().transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, sink) {
          sent += chunk.length;
          if (onProgress != null && size > 0) {
            onProgress((sent / size).clamp(0.0, 1.0));
          }
          sink.add(chunk);
        },
      ),
    );

    final req = http.MultipartRequest('POST', _uri('/api/v1/upload'));
    if (token != null) req.headers['Authorization'] = 'Bearer $token';
    req.files.add(http.MultipartFile('file', stream, size, filename: name));
    if (role.isNotEmpty) req.fields['role'] = role;

    http.StreamedResponse res;
    try {
      res = await req.send().timeout(const Duration(minutes: 10));
    } catch (e) {
      throw ApiException('上传失败，请检查网络后重试');
    }

    final body = await res.stream.bytesToString();
    Map<String, dynamic> json;
    try {
      json = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException('上传失败，请稍后再试');
    }
    if (json['ok'] != true) {
      throw ApiException(json['error']?.toString() ?? '上传失败');
    }
    return (json['data'] as Map<String, dynamic>)['id'] as int;
  }

  /// 问服务端要一个直传地址。服务端没配对象存储会返回 501。
  /// 返回 null 表示走老的本机上传。
  Future<PresignTicket?> presign(
    String filename,
    int size,
    int chatId, {
    String role = '',
  }) async {
    // 走对象存储直传（用户自己配的 S3/COS）。没配就返回 null，由服务端接盘。
    if (!kDirectUpload) return null;
    final http.Response resp;
    try {
      resp = await http
          .post(
            _uri('/api/v1/media/presign'),
            headers: {
              'Content-Type': 'application/json',
              if (token != null) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'filename': filename,
              'size': size,
              'chat_id': chatId,
              if (role.isNotEmpty) 'role': role,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw ApiException('连不上服务器，稍后再试', 0);
    }
    if (resp.statusCode == 501) return null;
    Map<String, dynamic> json;
    try {
      json = jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException('上传失败，请稍后再试');
    }
    if (json['ok'] != true) {
      throw ApiException(json['error']?.toString() ?? '上传失败');
    }
    final d = json['data'] as Map<String, dynamic>;
    return PresignTicket(
      id: d['id'] as int,
      uploadUrl: d['upload_url'] as String,
    );
  }

  /// 直接把文件推给对象存储，不经过自己的服务器。
  /// 进度按套接字真正发出去的字节算：addStream 带背压，
  /// 手机磁盘读得快也不会提前把进度冲到 100%。
  ///
  /// 有些 S3 兼容服务（自建 MinIO 套 Cloudflare 之类）会在字节已经落桶后
  /// 回 502/504 或直接断连，所以这里对瞬时错误自动重试一次；
  /// 真失败时把对象存储返回的错误原话带出来，不再只给一个笼统提示。
  Future<void> uploadDirect(
    String uploadUrl,
    File file, {
    void Function(double)? onProgress,
    UploadToken? token,
  }) async {
    final size = await file.length();

    for (var attempt = 0; attempt < 2; attempt++) {
      if (token?.isCancelled ?? false) throw const UploadCancelled();
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      token?.bind(() => client.close(force: true));
      // 空闲看门狗：进度条跑完后如果对象存储/Cloudflare 一直不回响应，
      // 或发送中途链路静默卡死（没有任何字节流动），45 秒无活动就掐断，
      // 走下面的重试/核对，避免界面永久挂在「上传中」。
      var lastActivity = DateTime.now();
      final watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
        if (DateTime.now().difference(lastActivity) >
            const Duration(seconds: 45)) {
          client.close(force: true);
        }
      });
      try {
        final req = await client.putUrl(Uri.parse(uploadUrl));
        req.contentLength = size;
        // 不主动设 Content-Type：预签名 URL 可能签了这个头，设错会被拒
        var sent = 0;
        final src = file.openRead().transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (chunk, sink) {
              sent += chunk.length;
              lastActivity = DateTime.now();
              if (onProgress != null && size > 0) {
                onProgress((sent / size).clamp(0.0, 1.0));
              }
              sink.add(chunk);
            },
          ),
        );
        final res = await req
            .addStream(src)
            .then((_) => req.close())
            .timeout(const Duration(minutes: 15));
        lastActivity = DateTime.now();
        // 响应体很小（S3 的 XML 或 Cloudflare 的错误页），单独给 30 秒，
        // 防止响应头到了、body 却迟迟不结束而无限等待。
        final body = await res
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));

        if (res.statusCode < 300) {
          onProgress?.call(1);
          return;
        }

        final detail = storageErrorDetail(res.statusCode, body);
        final transient =
            res.statusCode == 408 ||
            res.statusCode == 429 ||
            res.statusCode >= 500;
        final err = ApiException(
          '对象存储拒绝了上传（HTTP ${res.statusCode}）：$detail',
          res.statusCode,
        );
        // 408/429/5xx 多半是网关或对象存储抖动，同一个预签名地址幂等重传一次
        if (transient && attempt == 0) {
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        throw err;
      } on ApiException {
        rethrow;
      } catch (e) {
        // 用户主动取消：不要重试、不要让上层再去 commit，直接退出
        if (token?.isCancelled ?? false) throw const UploadCancelled();
        // 连接被重置、超时、看门狗掐断、TLS 中断等：字节可能已经传完，
        // 交给上层用 commit 核对对象是否真的在，这里先重试一次
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        throw ApiException('上传中断，请检查网络后重试（${e.runtimeType}）', 0);
      } finally {
        watchdog.cancel();
        token?.unbind();
        client.close(force: true);
      }
    }
    throw ApiException('上传失败，请检查网络后重试', 0);
  }

  /// 从 S3/MinIO/Cloudflare 的错误响应里抠出能看懂的原因。
  static String storageErrorDetail(int status, String body) {
    final b = body.trim();
    if (b.isEmpty) return '对象存储没有返回错误内容（HTTP $status）';
    final code = RegExp(r'<Code>([^<]+)</Code>').firstMatch(b)?.group(1);
    final msg = RegExp(r'<Message>([^<]+)</Message>').firstMatch(b)?.group(1);
    final parts = [code, msg].whereType<String>().where((s) => s.isNotEmpty);
    if (parts.isNotEmpty) return parts.join(' ');
    final oneLine = b.replaceAll(RegExp(r'\s+'), ' ').trim();
    return oneLine.length > 200 ? oneLine.substring(0, 200) : oneLine;
  }

  /// 传完回报服务端，让它确认文件真的在
  Future<int> commitMedia(int id) async {
    final data = await _request(
      'POST',
      '/api/v1/media/$id/commit',
      timeout: const Duration(seconds: 25),
    );
    final d = data as Map<String, dynamic>;
    return (d['size'] as num?)?.toInt() ?? 0;
  }

  /// 下载附件到本地，返回保存路径。
  /// 两条路都试一遍：先要服务端直接给对象存储的地址（手机自己的网络一般
  /// 能连上，服务器机房不一定能出网），拿不到再让服务端把内容转发过来。
  Future<String> downloadMedia(
    int mediaId,
    String savePath, {
    void Function(double)? onProgress,
  }) async {
    final routes = <String>[
      '/api/v1/media/$mediaId?direct=1',
      '/api/v1/media/$mediaId',
    ];
    var lastWhy = '';
    for (final r in routes) {
      final why = await _downloadOnce(r, savePath, onProgress);
      if (why == null) return savePath;
      lastWhy = why;
      // 文件本身没了、或者明确没权限，换条路也没用，别再耗一遍流量
      if (why.contains('已被清理') || why.contains('找不到这个文件')) break;
    }
    throw ApiException(lastWhy.isEmpty ? '下载失败，稍后再试' : lastWhy);
  }

  /// 下一条路。成功返回 null，失败返回原因（直接拿去给用户看）。
  Future<String?> _downloadOnce(
    String path,
    String savePath,
    void Function(double)? onProgress,
  ) async {
    http.StreamedResponse res;
    try {
      final req = http.Request('GET', _uri(path));
      if (token != null) req.headers['Authorization'] = 'Bearer $token';
      res = await http.Client().send(req).timeout(const Duration(minutes: 10));
    } catch (e) {
      return '连不上服务器，检查一下网络';
    }
    if (res.statusCode != 200 && res.statusCode != 206) {
      // 服务端会带一句中文原因，直接透出来，别只报个数字
      var msg = '';
      try {
        final body = await res.stream.bytesToString();
        final j = jsonDecode(body);
        if (j is Map) msg = (j['error'] ?? '').toString();
      } catch (_) {}
      // 403 基本就是云存储那边认不出这份文件了（密钥换过、链接过期、桶权限变了），
      // 对用户来说只有一句话有意义：这个文件下不了了，让发的人重发一次。
      const expired = '文件已过期';
      switch (res.statusCode) {
        case 403:
        case 404:
        case 410:
          return expired;
        case 502:
        case 503:
        case 504:
          return msg.isNotEmpty ? msg : '服务器取不到这个文件，稍后再试';
      }
      return msg.isNotEmpty
          ? '服务端返回 HTTP ${res.statusCode}：$msg'
          : '服务端返回 HTTP ${res.statusCode}';
    }
    final total = res.contentLength ?? 0;
    final file = File(savePath);
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    var got = 0;
    try {
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (onProgress != null && total > 0) {
          onProgress((got / total).clamp(0.0, 1.0));
        }
      }
    } finally {
      await sink.close();
    }
    if (total > 0 && got != total) {
      return '只收到 $got/$total 字节，网络断了';
    }
    return null;
  }

  /// 附件的元信息：类型、扩展名、原始文件名、大小。
  /// 老消息里没存文件名，靠它把"这是什么文件"补回来。
  Future<Map<String, dynamic>> mediaMeta(int mediaId) async {
    final data = await _request('GET', '/api/v1/media/$mediaId/meta');
    return (data as Map<String, dynamic>?) ?? <String, dynamic>{};
  }

  /// 把一条消息转发到若干会话，返回成功条数
  Future<int> forwardMessage(int messageId, List<int> chatIds) async {
    final data = await _request(
      'POST',
      '/api/v1/messages/$messageId/forward',
      body: {'chat_ids': chatIds},
    );
    final d = data as Map<String, dynamic>?;
    return (d?['sent'] as num?)?.toInt() ?? 0;
  }

  /// 上报通话进度：接不通时能在服务端日志里看到卡在哪一步，不用猜
  Future<void> callDiag(
    String callId,
    String step, [
    String detail = '',
  ]) async {
    try {
      await _request(
        'POST',
        '/api/v1/call/diag',
        body: {'call_id': callId, 'step': step, 'detail': detail},
      );
    } catch (_) {
      // 诊断上报失败不影响通话本身
    }
  }

  /// 拉连麦配置（STUN / TURN），服务端配了自建中转服就会带上
  Future<List<Map<String, dynamic>>> iceServers() async {
    final data = await _request('GET', '/api/v1/ice') as Map<String, dynamic>;
    final list = data['ice_servers'] as List? ?? [];
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// 告诉服务端"我已经拿到了"，触发删除倒计时
  /// 改自己发过的文字消息
  Future<void> editMessage(int id, String text) async {
    await _request('POST', '/api/v1/messages/$id/edit', body: {'text': text});
  }

  /// 删消息，对方那边也会消失
  /// 换掉媒体消息里的附件
  Future<void> replaceMessageMedia(
    int id,
    int mediaId, {
    int duration = 0,
    int width = 0,
    int height = 0,
    String name = '',
  }) async {
    await _request(
      'POST',
      '/api/v1/messages/$id/replace',
      body: {
        'media_id': mediaId,
        'duration': duration,
        'width': width,
        'height': height,
        'name': name,
      },
    );
  }

  Future<void> deleteMessage(int id) async {
    await _request('POST', '/api/v1/messages/$id/delete');
  }

  Future<void> ackMedia(int mediaId) async {
    await _request('POST', '/api/v1/media/$mediaId/ack', body: const {});
  }

  /// 把服务端返回的相对路径拼成可访问的完整地址
  String fileUrl(String path) {
    if (path.startsWith('http')) return path;
    return '$baseUrl$path';
  }

  Future<void> markRead(int chatId, int messageId) async {
    await _request(
      'POST',
      '/api/v1/chats/$chatId/read',
      body: {'message_id': messageId},
    );
  }

  String get wsUrl {
    final u = baseUrl
        .replaceFirst('http://', 'ws://')
        .replaceFirst('https://', 'wss://');
    return '$u/ws?token=${Uri.encodeComponent(token ?? '')}';
  }
}

class MessagePage {
  final List<Message> messages;
  final bool hasMore;
  final int peerLastRead;

  MessagePage({
    required this.messages,
    required this.hasMore,
    required this.peerLastRead,
  });

  factory MessagePage.fromJson(Map<String, dynamic> j) => MessagePage(
    messages: (j['messages'] as List? ?? [])
        .map((e) => Message.fromJson(e as Map<String, dynamic>))
        .toList(),
    hasMore: j['has_more'] as bool? ?? false,
    peerLastRead: (j['peer_last_read'] as num?)?.toInt() ?? 0,
  );
}

/// 只带一页消息的结果（搜索、附件清单用）
class MessageSlice {
  final List<Message> messages;
  final bool hasMore;

  MessageSlice({required this.messages, required this.hasMore});

  factory MessageSlice.fromJson(Map<String, dynamic> j) => MessageSlice(
    messages: (j['messages'] as List? ?? [])
        .map((e) => Message.fromJson(e as Map<String, dynamic>))
        .toList(),
    hasMore: j['has_more'] as bool? ?? false,
  );
}
