import 'build_info.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import 'local_cache.dart';
import 'send_feedback.dart';
import 'update_service.dart';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:video_compress/video_compress.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'account_book.dart';
import 'api_client.dart';
import 'festival.dart';
import 'call_manager.dart';
import 'video_call.dart' hide CallState;
import 'native_bridge.dart';
import 'transport.dart';

/// 新设备登录：密码对了但设备没被信任，需要再补一次邮箱验证码
class NeedVerifyException implements Exception {
  final String ticket;
  final String email;
  NeedVerifyException(this.ticket, this.email);
  @override
  String toString() => '这是一台新设备，需要邮箱验证';
}

class AppState extends ChangeNotifier {
  static const _kServer = 'server_url';
  // 内置地址改一次就把版本号 +1，老手机上存的旧地址会自动作废
  static const _kServerVer = 'server_ver';
  static const _serverVer = '3';
  static const _kToken = 'auth_token';
  static const _kPinned = 'pinned_chat_ids';
  static const _kCustom = 'custom_server_on';

  /// 内置服务器地址，界面上不再展示也不允许普通用户改
  static const kServer = 'https://47.108.151.153:8080';

  /// 当前实际在用的地址，换服务器后这里跟着变
  static String currentServer = kServer;

  final ApiClient api = ApiClient();
  RealtimeTransport? _rt;
  SharedPreferences? _prefs;

  bool booting = true;

  /// 外观：跟随系统 / 浅色 / 深色
  ThemeMode themeMode = ThemeMode.system;

  Future<void> setThemeMode(ThemeMode m) async {
    themeMode = m;
    await _prefs?.setString('theme_mode', m.name);
    notifyListeners();
  }

  bool get loggedIn => api.token != null && me != null;
  bool connecting = false;

  /// 曾经连上过：用来区分「连接中」和「连接失败」
  bool hasEverConnected = false;

  /// 是否放开自定义地址（连点版本号七次打开，平时是关的）
  bool customServerEnabled = false;

  String serverUrl = kServer;
  User? me;

  List<Chat> chats = [];

  /// 本机置顶的会话 id
  final Set<int> pinnedIds = {};
  final Map<int, List<Message>> messages = {};
  final Map<int, bool> hasMore = {};
  final Map<int, int> peerLastRead = {};
  final Map<int, DateTime> _typingAt = {};

  /// 通知栏接听后，等来电事件到达再真正接通
  // 从通知点"接听"时记下是哪一通、什么时候点的。
  // 以前只用一个布尔，一旦当时没接上，后面每一通来电都会自动被接起来，
  // 表现就是"还没接就自己变成正在接通/连接中"，而且再也接不通。
  String? _pendingAcceptCallId;
  DateTime? _pendingAcceptAt;

  /// 语音通话状态机
  late final CallManager call = CallManager(
    sendSignal: (type, data) => _rt?.sendEvent({'type': type, 'data': data}),
    fetchIceServers: () => api.iceServers(),
    onDiag: (callId, step) => api.callDiag(callId, step),
  );

  /// 视频通话：独立的一套状态机，语音那套（call）完全没动
  late final VideoCallManager vcall = VideoCallManager(
    sendSignal: (type, data) => _rt?.sendEvent({'type': type, 'data': data}),
    fetchIceServers: () => api.iceServers(),
    onDiag: (callId, step) => api.callDiag(callId, step),
  );

  /// 每条待发送媒体的上传进度，key 是 client_msg_id
  final Map<String, double> uploadProgress = {};

  /// 每条待发送媒体的取消句柄，长按「取消发送并删除」时用
  final Map<String, UploadToken> _uploadTokens = {};

  /// 正在下载的附件进度，key 是服务端文件编号
  /// 本机记住的账号（头像、昵称、凭证），登录页点头像就能进
  List<SavedAccount> savedAccounts = [];

  /// 账号在别的设备登录了：存下原因，界面弹一次提示再退出
  String? kickedReason;

  final Map<int, double> downloadProgress = {};

  /// 附件元信息（类型、扩展名、原始文件名），key 是文件编号。
  /// 老消息里没存名字，靠这个接口补，气泡上才知道是什么文件。
  final Map<int, Map<String, dynamic>> mediaMetaCache = {};

  /// 只要开始拉了就算「在下载」，不能在收到第一块数据之后才算，
  /// 否则服务端没给长度（没有 Content-Length）时界面永远不显示进度。
  bool isDownloading(int mediaId) =>
      _mediaFetching.contains(mediaId) || downloadProgress.containsKey(mediaId);

  Map<String, dynamic>? mediaMetaOf(int mediaId) => mediaMetaCache[mediaId];

  /// 问一下服务端这个附件是什么文件，问过一次就记住
  void ensureMediaMeta(Media? m) {
    if (m == null || m.id == 0) return;
    if (mediaMetaCache.containsKey(m.id)) return;
    if (_metaFetching.contains(m.id)) return;
    _metaFetching.add(m.id);
    Future(() async {
      try {
        mediaMetaCache[m.id] = await api.mediaMeta(m.id);
        notifyListeners();
      } catch (_) {
        // 服务端还没升级或者文件没了，就按扩展名兜着显示
      } finally {
        _metaFetching.remove(m.id);
      }
    });
  }

  final Set<int> _metaFetching = {};

  /// 已下载到本地或刚发出去的文件，key 是服务端文件编号
  final Map<int, String> _mediaPaths = {};

  /// 正在下载的文件编号，避免重复请求
  final Set<int> _mediaFetching = {};

  /// 同一个附件正在下载中，后来的人直接等这一份结果
  final Map<int, Future<String?>> _mediaInflight = {};

  /// 已经被删掉的会话（对方删了对话），聊天页据此退出
  final Set<int> removedChatIds = {};

  /// 已经被服务端清理、拿不到的文件
  final Set<int> _mediaGone = {};

  /// 取某个附件的本地路径，没有就返回 null
  String? mediaPathOf(Media? m) {
    if (m == null || m.id == 0) return null;
    return _mediaPaths[m.id];
  }

  /// 缩略图本地路径（key 是缩略图文件编号）
  final Map<int, String> _thumbPaths = {};
  final Set<int> _thumbFetching = {};

  String? thumbPathOf(Media? m) {
    if (m == null || m.thumbId == 0) return null;
    return _thumbPaths[m.thumbId];
  }

  /// 把缩略图拉下来。这张小图不会过期，聊天列表靠它显示
  void ensureThumb(Message m) {
    final media = m.media;
    if (media == null || media.thumbId == 0) return;
    final id = media.thumbId;
    if (_thumbPaths.containsKey(id) || _thumbFetching.contains(id)) return;
    _thumbFetching.add(id);
    Future(() async {
      try {
        final dir = await _mediaDir();
        final path = '${dir.path}/$id.t.jpg';
        final f = File(path);
        if (!await f.exists() || await f.length() == 0) {
          await api.downloadMedia(id, path);
        }
        _thumbPaths[id] = path;
        notifyListeners();
      } catch (_) {
        // 缩略图都拿不到就退回原来的占位样式
      } finally {
        _thumbFetching.remove(id);
      }
    });
  }

  /// 这个附件是不是已经彻底没了
  bool mediaGone(Media? m) {
    if (m == null) return false;
    // 早期版本的消息没有编号，服务端那份已经取不到了
    if (m.id == 0) return true;
    return _mediaGone.contains(m.id);
  }

  Future<Directory> _mediaDir() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory('${base.path}/media');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// 把附件拉到本地。服务端那边一旦确认收到就会删，所以这一步是唯一机会。
  /// 扫一遍本地目录，把已经下载过的附件恢复到内存里
  Future<void> _loadLocalMedia() async {
    try {
      final dir = await _mediaDir();
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        final id = int.tryParse(name.split('.').first);
        if (id == null || id <= 0) continue;
        if (name.contains('.t.')) {
          _thumbPaths[id] = e.path;
        } else {
          _mediaPaths[id] = e.path;
        }
      }
      if (_mediaPaths.isNotEmpty) notifyListeners();
    } catch (_) {}
  }

  /// 不同附件落到本地用什么后缀
  String _extFor(Message m) {
    switch (m.type) {
      case 'video':
        return 'mp4';
      case 'audio':
        return 'm4a';
      case 'file':
        final n = m.media?.name ?? '';
        final i = n.lastIndexOf('.');
        return i > 0 && n.length - i <= 6
            ? n.substring(i + 1).toLowerCase()
            : 'bin';
      default:
        return 'jpg';
    }
  }

  /// 媒体下载完成后通知界面刷新。
  /// 返回本地路径；失败返回 null，原因写进 lastError。
  /// 同一条同时被多处调，只发一次请求，其他调用一起等这一份结果。
  Future<String?> ensureMedia(Message m, {bool retry = false}) {
    final media = m.media;
    if (media == null || media.id == 0) return Future.value(null);
    final cached = _mediaPaths[media.id];
    if (cached != null) return Future.value(cached);
    final running = _mediaInflight[media.id];
    if (running != null) return running;
    // 之前失败过的，只有用户自己再点一次才重试
    if (_mediaGone.contains(media.id)) {
      if (!retry) return Future.value(null);
      _mediaGone.remove(media.id);
    }
    final job = _fetchMedia(m, media);
    _mediaInflight[media.id] = job;
    return job.whenComplete(() => _mediaInflight.remove(media.id));
  }

  Future<String?> _fetchMedia(Message m, Media media) async {
    _mediaFetching.add(media.id);
    try {
      final dir = await _mediaDir();
      final ext = _extFor(m);
      final path = '${dir.path}/${media.id}.$ext';
      final f = File(path);
      final ok =
          await f.exists() &&
          (media.size <= 0 || await f.length() == media.size);
      if (!ok) {
        // 先把进度归零挂上去：点下去立刻就能看到圈在转，
        // 不至于「点了没反应，过一会儿文件突然出现」。
        downloadProgress[media.id] = 0;
        notifyListeners();
        var lastTick = 0;
        await api.downloadMedia(
          media.id,
          path,
          onProgress: (p) {
            // 和上传一样压一下频率，画面上才看得出百分比在走
            final now = DateTime.now().millisecondsSinceEpoch;
            if (p >= 1 || now - lastTick >= 80) {
              lastTick = now;
              downloadProgress[media.id] = p.clamp(0.0, 1.0);
              notifyListeners();
            }
          },
        );
      }
      _mediaPaths[media.id] = path;
      _mediaGone.remove(media.id);
      lastError = null;
      // 自己发的不算"对方已收到"，交给服务端自己判断
      if (m.senderId != me?.id) {
        try {
          await api.ackMedia(media.id);
        } catch (_) {}
      }
      notifyListeners();
      return path;
    } catch (e) {
      _mediaGone.add(media.id);
      lastError = e.toString().replaceFirst('ApiException: ', '');
      notifyListeners();
      return null;
    } finally {
      downloadProgress.remove(media.id);
      _mediaFetching.remove(media.id);
      notifyListeners();
    }
  }

  /// 把一条消息转发到若干会话
  Future<int> forwardMessage(Message m, List<int> chatIds) async {
    final n = await api.forwardMessage(m.id, chatIds);
    notifyListeners();
    return n;
  }

  int? currentChatId;
  String? lastError;

  /// 用户点了通知栏消息，需要跳转到某个会话（由界面层消费）
  int? pendingOpenChatId;

  bool get realtimeConnected => _rt?.connected ?? false;

  /// 这次连接是什么时候开始的：超过 8 秒还没连上，就不再糊"连接中"
  DateTime? _connectStartedAt;

  /// 三档连接状态：连上 / 正在连 / 连不上
  LinkState get linkState {
    if (realtimeConnected) return LinkState.connected;
    final waited = _connectStartedAt == null
        ? 99
        : DateTime.now().difference(_connectStartedAt!).inSeconds;
    if (hasEverConnected || waited >= 8) return LinkState.failed;
    return LinkState.connecting;
  }

  /// 顶部状态条文案：连上就返回 null，不占位置
  String? get linkHint {
    if (realtimeConnected) return null;
    final waited = _connectStartedAt == null
        ? 99
        : DateTime.now().difference(_connectStartedAt!).inSeconds;
    if (hasEverConnected || waited >= 8) return '连接失败，点此重试';
    return '连接中…';
  }

  /// 手动重连（点顶部提示条时调用）
  void reconnect() {
    if (api.token == null || me == null) return;
    connecting = true;
    hasEverConnected = false;
    notifyListeners();
    _rt?.close();
    _rt = null;
    _startRealtime();
  }

  /// 隐藏入口开关：打开后才允许改地址
  Future<void> setCustomServerEnabled(bool on) async {
    customServerEnabled = on;
    await _prefs?.setBool(_kCustom, on);
    if (!on) {
      serverUrl = kServer;
      currentServer = kServer;
      api.baseUrl = kServer;
      await _prefs?.setString(_kServer, kServer);
    }
    notifyListeners();
  }

  /// 所有会话未读总数（底部导航角标）
  int get totalUnread => chats.fold(0, (s, c) => s + c.unreadCount);

  /// 正在输入的人（会话内）
  bool isPeerTyping(int chatId) {
    Chat? chat;
    for (final c in chats) {
      if (c.id == chatId) {
        chat = c;
        break;
      }
    }
    final peerId = chat?.peer?.id;
    if (peerId == null) return false;
    final at = _typingAt[peerId];
    if (at == null) return false;
    return DateTime.now().difference(at).inSeconds < 4;
  }

  // ---------------- 启动 ----------------

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    loadFirstAts();
    savedAccounts = await AccountBook.load();
    SendFeedback.init();

    // 应用内覆盖升级后，旧版本留下的缓存可能和新版对不上，会表现成一堆莫名其妙的毛病
    // （通知不出、界面卡、头像错乱……）。这里发现构建版本变了就先自动清一次本地缓存，
    // 登录状态和服务器上的聊天记录都不动，只是把本地的附件和临时数据重来一遍。
    final lastSha = _prefs?.getString('last_build_sha');
    if (lastSha != null &&
        lastSha.isNotEmpty &&
        lastSha != 'dev' &&
        lastSha != kBuildSha) {
      await clearLocalCache();
    }
    if (kBuildSha != 'dev') {
      await _prefs?.setString('last_build_sha', kBuildSha);
    }

    // 更新用的加速源先认出来，后面检查更新不用等
    UpdateService.warmUp();
    // 上次存的附件先认回来，省得重复下载（服务端那份可能已经被清了）
    await _loadLocalMedia();
    customServerEnabled = _prefs?.getBool(_kCustom) ?? false;
    // 地址以用户填的为准，换服务器（比如搬到国内 IP）不用重新打包
    var saved = _prefs?.getString(_kServer);
    final savedVer = _prefs?.getString(_kServerVer);
    if (savedVer != _serverVer) {
      saved = null;
      await _prefs?.setString(_kServerVer, _serverVer);
    }
    serverUrl = (saved != null && saved.isNotEmpty) ? saved : kServer;
    currentServer = serverUrl;
    api.baseUrl = serverUrl;
    // 节日挂件：先按上次缓存显示，再从服务器拉最新开关（公开接口，不用登录）
    Festival.setLocal(_prefs?.getString('festival_mode') ?? '');
    _loadFestival();
    // 外观偏好
    final tm = _prefs?.getString('theme_mode');
    themeMode = switch (tm) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

    for (final v in _prefs?.getStringList(_kPinned) ?? const <String>[]) {
      final id = int.tryParse(v);
      if (id != null) pinnedIds.add(id);
    }

    final token = _prefs?.getString(_kToken);
    if (token != null && token.isNotEmpty) {
      api.token = token;

      // 上次登录过的资料本地有，就直接进首页，不等服务器
      final cachedReads = await LocalCache.loadPeerReads();
      if (cachedReads.isNotEmpty) {
        peerLastRead.addAll(cachedReads);
      }
      final cachedMe = await LocalCache.loadMe();
      if (cachedMe != null) {
        me = cachedMe;
        booting = false;
        notifyListeners();
        _startRealtime();
        loadChats(silent: true);
        _refreshMe();
        return;
      }

      // 本地还没有资料（升级上来的第一次），给服务器一次机会，超时也不清登录态
      try {
        me = await api.me();
        await LocalCache.saveMe(me!);
        _startRealtime();
        await loadChats();
      } on ApiException catch (e) {
        if (e.unauthorized) {
          // 只有服务器明确说登录失效，才真的退出去
          api.token = null;
          await _prefs?.remove(_kToken);
        }
      } catch (_) {
        // 网络问题：什么都不做，下次再试
      }
    }
    booting = false;
    notifyListeners();
  }

  /// 拉服务端当前节日挂件开关并应用（头像贴纸 + 桌面图标）
  Future<void> _loadFestival() async {
    try {
      final m = await api.festivalMode();
      _applyFestival(m);
    } catch (_) {}
  }

  void _applyFestival(String mode) {
    final k = Festival.presetOf(mode)?.key ?? '';
    Festival.apply(k);
    _prefs?.setString('festival_mode', k);
  }

  /// 清掉本机缓存：聊天记录、附件（图片/视频/语音/文件）、头像、临时文件。
  /// [includeLogin] 为 true 时连登录态一起清掉。返回释放的字节数。
  Future<int> clearLocalCache({bool includeLogin = false}) async {
    var freed = 0;

    // 附件目录（图片、视频、语音、文件都在这里）
    try {
      final dir = await _mediaDir();
      await for (final e in dir.list()) {
        try {
          if (e is File) {
            freed += await e.length();
            await e.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}

    // 缓存目录（聊天记录 json、已读位置、我的资料、头像缓存）
    freed += await LocalCache.clearAll();

    // 录音、压缩产生的临时文件
    try {
      final tmp = await getTemporaryDirectory();
      await for (final e in tmp.list()) {
        try {
          if (e is File) {
            final n = e.path.split(Platform.pathSeparator).last;
            if (n.startsWith('yx_') || n.startsWith('yingxun-')) {
              freed += await e.length();
              await e.delete();
            }
          }
        } catch (_) {}
      }
    } catch (_) {}

    // 内存里的也一起清，界面立刻变空
    _mediaPaths.clear();
    _thumbPaths.clear();
    _mediaGone.clear();
    _mediaFetching.clear();
    _thumbFetching.clear();
    messages.clear();
    chats = [];
    removedChatIds.clear();
    peerLastRead.clear();
    _readReported.clear();
    lastError = null;

    if (includeLogin) {
      await logout();
    }
    notifyListeners();
    return freed;
  }

  /// 后台校验登录态：网络不好当没发生，只有 401 才退出登录
  Future<void> _refreshMe() async {
    try {
      final u = await api.me();
      me = u;
      await LocalCache.saveMe(u);
      // 昵称、头像可能改过，账号簿里的资料跟着刷新
      await _rememberMe();
      notifyListeners();
    } on ApiException catch (e) {
      if (e.unauthorized) {
        // 服务端说「账号已在另一台设备登录」时，也走弹窗提示那一套
        if (e.message.contains('另一台设备')) {
          kickedReason = e.message;
          notifyListeners();
          return;
        }
        await logout();
      }
      // 其它情况保持登录，等实时通道重连
    } catch (_) {}
  }

  // ---------------- 账号 ----------------

  Future<void> setServer(String url) async {
    var u = url.trim();
    if (u.isEmpty) u = 'http://127.0.0.1:8088';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    final changed = serverUrl != u;
    serverUrl = u;
    currentServer = u;
    api.baseUrl = u;
    await _prefs?.setString(_kServer, u);
    // 换了地址要立刻用新地址重连，否则还在拿旧地址死磕
    if (changed && me != null && (api.token ?? '').isNotEmpty) {
      _rt?.close();
      _rt = null;
      _startRealtime();
    }
    notifyListeners();
  }

  Future<void> login(String username, String password) async {
    await setServer(serverUrl);
    final data = await api.login(username.trim(), password);
    // 新设备第一次登录，服务端要求补邮箱验证码，先把票据抛给界面
    if (data['need_verify'] == true) {
      throw NeedVerifyException(
        data['ticket']?.toString() ?? '',
        data['email']?.toString() ?? '',
      );
    }
    await _afterAuth(data);
  }

  /// 新设备二次验证，票据 + 验证码换登录态
  Future<void> loginVerify(String ticket, String code) async {
    await setServer(serverUrl);
    await _afterAuth(await api.loginVerify(ticket, code.trim()));
  }

  /// 邮箱验证码免密登录
  Future<void> loginWithEmail(String email, String code) async {
    await setServer(serverUrl);
    await _afterAuth(await api.loginWithEmail(email.trim(), code.trim()));
  }

  Future<void> register(
    String username,
    String password,
    String nickname, {
    String invite = '',
    String email = '',
    String emailCode = '',
  }) async {
    await setServer(serverUrl);
    final data = await api.register(
      username.trim(),
      password,
      nickname.trim(),
      invite: invite.trim(),
      email: email.trim(),
      emailCode: emailCode.trim(),
    );
    await _afterAuth(data);
  }

  /// 注册页要知道邀请码是不是必填、邮箱发信有没有配好
  Future<Map<String, dynamic>> authConfig() async {
    await setServer(serverUrl);
    return api.authConfig();
  }

  /// 邮箱绑定 / 换绑之后刷新本机用户信息，让「我」页立刻显示新邮箱
  Future<void> refreshMe() async {
    if (api.token == null) return;
    try {
      me = await api.me();
      await LocalCache.saveMe(me!);
      notifyListeners();
    } catch (_) {}
  }

  /// 改自己的文字消息，对方那边同步更新
  Future<void> editMessage(int chatId, int id, String text) async {
    final list = messages[chatId];
    if (list != null) {
      final i = list.indexWhere((m) => m.id == id);
      if (i >= 0) {
        list[i] = list[i].copyWith(
          text: text,
          editedAt: DateTime.now().millisecondsSinceEpoch,
        );

        notifyListeners();
      }
    }
    await api.editMessage(id, text);
  }

  /// 删掉还没发出去的本地消息（发送失败的那条，id 还是 0），
  /// 只动本机列表，不调服务端
  void deleteLocalMessage(int chatId, String clientMsgId) {
    final list = messages[chatId];
    if (list == null) return;
    list.removeWhere((m) => m.clientMsgId == clientMsgId);
    uploadProgress.remove(clientMsgId);
    notifyListeners();
  }

  /// 取消一条还在发送中的消息：立刻掐断上传连接，并移除本地气泡。
  /// 上传协程检测到取消后会静默退出，不会再把气泡加回来或弹失败提示。
  void cancelSending(int chatId, String clientMsgId) {
    _uploadTokens[clientMsgId]?.cancel();
    _uploadTokens.remove(clientMsgId);
    deleteLocalMessage(chatId, clientMsgId);
  }

  /// 删消息，双方一起消失
  Future<void> deleteMessage(int chatId, int id) async {
    final list = messages[chatId];
    if (list != null) {
      list.removeWhere((m) => m.id == id);

      notifyListeners();
    }
    await api.deleteMessage(id);
  }

  // ---------------- 好友 ----------------

  List<User> friends = [];
  List<FriendRequest> friendRequests = [];

  /// 全部好友申请历史（双向，含已同意 / 已拒绝）
  List<FriendRequest> friendHistory = [];

  Future<void> loadFriends() async {
    try {
      friends = await api.friends();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadFriendRequests() async {
    try {
      friendRequests = await api.friendRequests();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> loadFriendHistory() async {
    try {
      friendHistory = await api.friendHistory();
      notifyListeners();
    } catch (_) {}
  }

  /// 给好友设备注：本地立刻生效，聊天标题也跟着换成备注
  Future<void> setFriendRemark(int userId, String remark) async {
    final saved = await api.setFriendRemark(userId, remark);
    friends = friends
        .map((u) => u.id == userId ? u.copyWith(remark: saved) : u)
        .toList();
    chats = chats.map((c) {
      final p = c.peer;
      if (p == null || p.id != userId) return c;
      final np = p.copyWith(remark: saved);
      return c.copyWith(
        peer: np,
        title: saved.isNotEmpty ? saved : np.nickname,
      );
    }).toList();
    notifyListeners();
    await loadFriends();
  }

  /// 返回 true 表示对方之前申请过我，直接成为好友了
  Future<bool> addFriend(int userId, String message) async {
    final auto = await api.requestFriend(userId, message);
    if (auto) {
      await loadFriends();
    }
    unawaited(loadFriendHistory());
    return auto;
  }

  Future<void> respondFriend(int id, bool accept) async {
    await api.respondFriend(id, accept);
    await loadFriendRequests();
    await loadFriendHistory();
    if (accept) await loadFriends();
  }

  Future<void> removeFriend(int userId) async {
    await api.removeFriend(userId);
    await loadFriends();
  }

  /// 拉黑：同时解除好友，之后互相都发不出消息
  Future<void> blockUser(int userId) async {
    await api.blockUser(userId);
    await loadFriends();
    notifyListeners();
  }

  Future<void> unblockUser(int userId) async {
    await api.unblockUser(userId);
    notifyListeners();
  }

  /// 删除对话。
  /// 普通会话：服务端把消息、附件、对象存储里的对象全删掉，两边都不再留着。
  /// 公告频道：只是从我的列表里收起来，记录不动，重新登录或管理员发新消息会回来。
  Future<void> deleteChat(int chatId) async {
    await api.clearChat(chatId, both: true);
    messages.remove(chatId);
    chats.removeWhere((c) => c.id == chatId);
    peerLastRead.remove(chatId);
    removedChatIds.add(chatId);
    notifyListeners();
  }

  /// 置顶 / 取消置顶：先在本机立刻生效，再顺手告诉服务器。
  /// 服务器那版还没这个接口也不会影响使用，只是换手机不同步。
  Future<void> togglePin(int chatId, bool pinned) async {
    final i = chats.indexWhere((c) => c.id == chatId);
    if (i >= 0) {
      chats[i] = chats[i].copyWith(pinned: pinned);
      sortChats();
      notifyListeners();
    }
    if (pinned) {
      pinnedIds.add(chatId);
    } else {
      pinnedIds.remove(chatId);
    }
    await _prefs?.setStringList(_kPinned, pinnedIds.map((e) => '$e').toList());
    try {
      await api.setChatPinned(chatId, pinned);
    } catch (_) {
      // 服务器没升级就先只用本地的
    }
  }

  /// 本机记着哪些对话被置顶了（服务端返回的也算进来）
  void _applyLocalPins() {
    if (pinnedIds.isEmpty) return;
    for (var i = 0; i < chats.length; i++) {
      if (pinnedIds.contains(chats[i].id) && !chats[i].pinned) {
        chats[i] = chats[i].copyWith(pinned: true);
      }
    }
  }

  /// 置顶的在前，其余按最后一条消息时间倒序
  void sortChats() {
    chats.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
  }

  Future<void> updateProfile({
    String? nickname,
    int? avatarMediaId,
    int? age,
    String? region,
    String? gender,
    String? pokeSuffix,
  }) async {
    me = await api.updateProfile(
      nickname: nickname,
      avatarMediaId: avatarMediaId,
      age: age,
      region: region,
      gender: gender,
      pokeSuffix: pokeSuffix,
    );
    notifyListeners();
  }

  /// 换头像：和附件一样直传对象存储，服务器不存图片
  Future<void> uploadAvatar(File f) async {
    final name = f.path.split(Platform.pathSeparator).last;
    final size = await f.length();
    final t = await api.presign(name, size, 0, role: 'avatar');
    if (t == null) {
      throw ApiException('还没配置对象存储，头像也不存在服务器上，先去后台配好');
    }
    try {
      await api.uploadDirect(t.uploadUrl, f);
    } catch (upErr) {
      if (!await _mediaMaybeStored(t.id, upErr)) rethrow;
    }
    try {
      await api.commitMedia(t.id);
    } catch (_) {}
    me = await api.updateProfile(avatarMediaId: t.id);
    notifyListeners();
  }

  /// 服务端已经存好了资料，直接替换本地这份并刷界面
  void applyMe(User u) {
    me = u;
    LocalCache.saveMe(u);
    notifyListeners();
  }

  Future<void> updateUsername(String name) async {
    me = await api.updateUsername(name);
    notifyListeners();
  }

  Future<void> _afterAuth(Map<String, dynamic> data) async {
    api.token = data['token'] as String;
    _loginAt = DateTime.now();
    kickedReason = null;
    me = User.fromJson(data['user'] as Map<String, dynamic>);
    await _prefs?.setString(_kToken, api.token!);
    await LocalCache.saveMe(me!);
    await _rememberMe();
    _startRealtime();
    await loadChats();
    unawaited(loadFriendRequests());
    unawaited(loadLimits());
    notifyListeners();
  }

  /// 附件大小上限（MB）：登录后向服务端问一次；进聊天页也会刷新，
  /// 后台改完不用重启服务、不用更新 App，打开聊天就拿到新值
  int limImage = 20, limVideo = 50, limAudio = 8, limFile = 20;

  Future<void> loadLimits() async {
    try {
      final m = await api.limits();
      limImage = m['image'] ?? limImage;
      limVideo = m['video'] ?? limVideo;
      limAudio = m['audio'] ?? limAudio;
      limFile = m['file'] ?? limFile;
      notifyListeners();
    } catch (_) {
      // 老服务端没有这个接口时，沿用默认值
    }
  }

  /// 刚登录成功的时间点：退出前的旧连接可能还会收到一条「被顶下线」，
  /// 那是自己把自己顶了，不能弹「账号已在另一台设备登录」吓人
  DateTime? _loginAt = DateTime.now();

  /// 把当前账号（含凭证）记到本机账号簿，下次点头像直接进
  Future<void> _rememberMe() async {
    final u = me;
    if (u == null) return;
    savedAccounts = await AccountBook.upsert(
      SavedAccount(
        id: u.id,
        username: u.username,
        nickname: u.nickname,
        avatar: u.avatar,
        token: api.token ?? '',
      ),
    );
  }

  /// 点头像直接登录：先用本机存的凭证试一次，通了就进，不用敲密码
  Future<bool> loginWithSaved(SavedAccount a) async {
    await setServer(serverUrl);
    api.token = a.token;
    try {
      final u = await api.me();
      _loginAt = DateTime.now();
      kickedReason = null;
      me = u;
      await _prefs?.setString(_kToken, a.token);
      await LocalCache.saveMe(u);
      await _rememberMe();
      _startRealtime();
      await loadChats();
      unawaited(loadFriendRequests());
      unawaited(loadLimits());
      notifyListeners();
      return true;
    } on ApiException catch (e) {
      api.token = null;
      if (e.unauthorized) {
        // 凭证过期、或者这个账号在别的设备登录过：清掉凭证，让他补一次密码
        savedAccounts = await AccountBook.clearToken(a.id);
        notifyListeners();
        return false;
      }
      rethrow;
    }
  }

  /// 从这台手机彻底移除一个账号（头像、昵称、凭证都清掉）
  Future<void> forgetAccount(int id) async {
    savedAccounts = await AccountBook.removeById(id);
    if (me?.id == id) {
      await _leave(keepCredential: true);
    } else {
      notifyListeners();
    }
  }

  /// 切换账号：留住这个账号的凭证，只是先退回登录页
  Future<void> switchAccount() => _leave(keepCredential: true);

  /// 退出登录：清掉本机凭证（账号还留在列表里，下次点一下补密码就能回来）
  Future<void> logout({bool keepCredential = false}) =>
      _leave(keepCredential: keepCredential);

  Future<void> _leave({required bool keepCredential}) async {
    final id = me?.id;
    if (id != null) {
      savedAccounts = keepCredential
          ? await AccountBook.load()
          : await AccountBook.clearToken(id);
    }
    _rt?.close();
    _rt = null;
    api.token = null;
    me = null;
    chats = [];
    messages.clear();
    removedChatIds.clear();
    peerLastRead.clear();
    _readReported.clear();
    LocalCache.savePeerReads({});
    currentChatId = null;
    kickedReason = null;
    await _prefs?.remove(_kToken);
    notifyListeners();
  }

  // ---------------- 实时通道 ----------------

  void _startRealtime() {
    _rt?.close();
    _rt = createTransport(
      baseUrl: () => api.baseUrl,
      wsUrl: () => api.wsUrl,
      token: () => api.token,
      userId: () => me?.id,
    );
    _connectStartedAt = DateTime.now();
    // 到点重算一次文案，别让用户一直看着"连接中"
    Timer(const Duration(seconds: 9), () {
      if (!realtimeConnected) notifyListeners();
    });
    _rt!.onEvent = _handleEvent;
    _rt!.onConnectionChange = (ok) {
      connecting = !ok;
      if (ok) {
        hasEverConnected = true;
        // 重连成功补一次数据，防止漏消息
        loadChats(silent: true);
        final id = currentChatId;
        if (id != null) loadMessages(id, silent: true);
      }
      notifyListeners();
    };
    _rt!.connect();
  }

  void _handleEvent(Map<String, dynamic> ev) {
    final type = ev['type'] as String? ?? '';
    if (type.startsWith('call_') || type.startsWith('webrtc_')) {
      final d = ev['data'];
      final data = d is Map
          ? Map<String, dynamic>.from(d)
          : <String, dynamic>{};

      // 从通知栏点了"接听"。冷启动时来电事件可能还没到，先记下来
      if (type == 'call_action') {
        if (data['action'] == 'open') {
          // 通知/锁屏把 App 拉起来了：先把来电界面顶上，不等服务器补推
          final cid = data['call_id'] as String? ?? '';
          if (cid.isNotEmpty) {
            call.localIncoming(
              cid,
              (data['from'] as num?)?.toInt() ?? 0,
              data['from_name'] as String? ?? '',
            );
          }
          return;
        }
        if (data['action'] == 'accept') {
          if (call.state == CallState.incoming) {
            call.accept();
          } else {
            _pendingAcceptCallId = data['call_id'] as String? ?? '';
            _pendingAcceptAt = DateTime.now();
          }
        } else if (data['action'] == 'reject') {
          if (call.inCall) call.reject();
        }
        return;
      }

      // 视频通话的信令只交给 vcall。这里最容易出错的一点：
      // 主叫发出邀请后，服务端回执（call_ringing）才带来 call_id，
      // 在那之前 vcall.callId 还是空的。以前只按 call_id 判断，
      // 回执、接听通知全被语音那套吃掉了 —— 表现就是视频永远发不出连接请求，
      // 还会把语音的状态机搞乱（接了电话铃声还在响就是这么来的）。
      // 所以除了看媒体类型和 call_id，再加一条：谁正占着线就归谁。
      final videoInvite =
          type == 'call_incoming' && (data['media'] ?? 'audio') == 'video';
      final vId = vcall.callId;
      final signaling = type.startsWith('call_') || type.startsWith('webrtc_');
      final videoBusy = vcall.inCall;
      final audioBusy = call.inCall;
      final belongsToVideo =
          videoInvite ||
          (vId != null && data['call_id'] == vId) ||
          (signaling && videoBusy && !audioBusy);
      if (belongsToVideo) {
        vcall.handleEvent(type, data);
        return;
      }

      call.handleEvent(type, data);

      // 来电刚建立，又有刚点的接听动作：必须是同一通电话、且 12 秒内点的才算
      if (type == 'call_incoming') {
        final at = _pendingAcceptAt;
        final pid = _pendingAcceptCallId;
        final id = data['call_id'] as String? ?? '';
        final fresh =
            at != null &&
            DateTime.now().difference(at) < const Duration(seconds: 12);
        if (fresh && pid != null && (pid.isEmpty || pid == id)) {
          _pendingAcceptCallId = null;
          _pendingAcceptAt = null;
          call.accept();
        }
      }
      return;
    }
    switch (ev['type']) {
      case 'message.new':
        _onNewMessage(Message.fromJson(ev['data'] as Map<String, dynamic>));
        break;
      case 'read':
        final d = ev['data'] as Map<String, dynamic>;
        final chatId = (d['chat_id'] as num).toInt();
        final reader = (d['user_id'] as num).toInt();
        if (reader != me?.id) {
          peerLastRead[chatId] = (d['last_read_message_id'] as num).toInt();
          LocalCache.savePeerReads(peerLastRead);
          notifyListeners();
        }
        break;
      case 'message.edit':
        final d = ev['data'] as Map<String, dynamic>;
        final cid = (d['chat_id'] as num).toInt();
        final mid = (d['id'] as num).toInt();
        final list = messages[cid];
        if (list != null) {
          final i = list.indexWhere((m) => m.id == mid);
          if (i >= 0) {
            list[i] = list[i].copyWith(
              text: d['text'] as String? ?? list[i].text,
              editedAt:
                  (d['edited_at'] as num?)?.toInt() ??
                  DateTime.now().millisecondsSinceEpoch,
            );
            notifyListeners();
          }
        }
        break;
      case 'message.react':
        final d = ev['data'] as Map<String, dynamic>;
        final cid = (d['chat_id'] as num).toInt();
        final mid = (d['id'] as num).toInt();
        applyReaction(mid, d['reactions'] as String? ?? '', chatId: cid);
        break;
      case 'game':
        final d = ev['data'] as Map<String, dynamic>? ?? {};
        onGameEvent?.call(d);
        break;
      case 'pet':
        // 另一半在那边喂了、摸了：这边页面也跟着变
        final d = ev['data'] as Map<String, dynamic>? ?? {};
        final cid = (d['chat_id'] as num?)?.toInt() ?? 0;
        if (cid != 0) {
          petEvent.value = d;
          final old = pets[cid];
          if (old != null) {
            pets[cid] = PetState(
              chatId: cid,
              name: d['name'] as String? ?? old.name,
              exp: (d['exp'] as num?)?.toInt() ?? old.exp,
              level: (d['level'] as num?)?.toInt() ?? old.level,
              cur: old.cur,
              need: old.need,
              vibe: (d['vibe'] as num?)?.toInt() ?? old.vibe,
              streak: (d['streak'] as num?)?.toInt() ?? old.streak,
              days: old.days,
              feedsLeft: old.feedsLeft,
              playsLeft: old.playsLeft,
              canTouch: old.canTouch,
              touchLeftMs: old.touchLeftMs,
              gain: (d['gain'] as num?)?.toInt() ?? 0,
              stage: old.stage,
            );
            notifyListeners();
          }
        }
        break;
      case 'pet_claim':
      case 'pet_claim_answer':
      case 'pet_granted':
        // 领养的状态只有服务端最权威，收到就重拉一次
        final d = ev['data'] as Map<String, dynamic>? ?? {};
        final cid = (d['chat_id'] as num?)?.toInt() ?? 0;
        if (cid != 0) {
          petEvent.value = {'chat_id': cid, ...d};
          loadPet(cid).catchError((_) => PetState.fromJson({'chat_id': cid}));
        }
        break;
      case 'message.replace':
        final d = ev['data'] as Map<String, dynamic>;
        final cid = (d['chat_id'] as num).toInt();
        final mid = (d['id'] as num).toInt();
        final list = messages[cid];
        if (list != null) {
          final i = list.indexWhere((m) => m.id == mid);
          if (i >= 0) {
            final raw = d['media'];
            final nm = raw is Map
                ? Media.fromJson(Map<String, dynamic>.from(raw))
                : null;
            list[i] = list[i].copyWith(
              media: nm,
              editedAt:
                  (d['edited_at'] as num?)?.toInt() ??
                  DateTime.now().millisecondsSinceEpoch,
            );
            notifyListeners();
          }
        }
        break;
      case 'message.delete':
        final d = ev['data'] as Map<String, dynamic>;
        final cid = (d['chat_id'] as num).toInt();
        final mid = (d['id'] as num).toInt();
        final list = messages[cid];
        if (list != null) {
          list.removeWhere((m) => m.id == mid);
          notifyListeners();
        }
        break;
      case 'kicked':
        // 刚登录完这一刻收到的「被顶下线」，是上一轮自己那条旧连接留下的，
        // 不是真有人在别处登录，直接丢掉
        final since = _loginAt == null
            ? null
            : DateTime.now().difference(_loginAt!);
        if (since != null && since.inSeconds < 20) break;
        // 账号在别的设备登录了，或者被管理员处理了：先弹原因，再退出
        final kd = (ev['data'] as Map<String, dynamic>?) ?? {};
        kickedReason = (kd['reason'] as String? ?? '').trim();
        if (kickedReason!.isEmpty) kickedReason = '账号已在另一台设备登录';
        notifyListeners();
        break;
      case 'festival':
        // 后台切换了节日挂件：头像和桌面图标立刻跟着换
        final fd = (ev['data'] as Map<String, dynamic>?) ?? {};
        _applyFestival(fd['mode'] as String? ?? '');
        break;
      case 'friend_request':
        loadFriendRequests();
        loadFriendHistory();
        break;
      case 'friend_changed':
        loadFriends();
        loadFriendRequests();
        loadFriendHistory();
        break;
      case 'chat_deleted':
        // 对方把整条对话彻底删了：我这边也从列表里去掉
        final dd = (ev['data'] as Map<String, dynamic>?) ?? {};
        final did = (dd['chat_id'] as num?)?.toInt() ?? 0;
        if (did > 0) {
          messages.remove(did);
          chats.removeWhere((c) => c.id == did);
          peerLastRead.remove(did);
          removedChatIds.add(did);
          notifyListeners();
        }
        break;
      case 'chat_cleared':
        // 对方删了这条对话，我这边也一起清掉并从列表移除
        final cd = (ev['data'] as Map<String, dynamic>?) ?? {};
        final cid = (cd['chat_id'] as num?)?.toInt() ?? 0;
        if (cid > 0) {
          messages.remove(cid);
          chats.removeWhere((c) => c.id == cid);
          removedChatIds.add(cid);
          notifyListeners();
        }
        break;
      case 'chat_removed':
        // 对方把我删了（或者我删了他）：这条对话在两边都不该再留着
        final cd = (ev['data'] as Map<String, dynamic>?) ?? {};
        final cid = (cd['chat_id'] as num?)?.toInt() ?? 0;
        if (cid > 0) {
          messages.remove(cid);
          chats.removeWhere((c) => c.id == cid);
          removedChatIds.add(cid);
          notifyListeners();
        }
        break;
      case 'chat_back':
        // 解除拉黑：对话回到列表里
        final cd = (ev['data'] as Map<String, dynamic>?) ?? {};
        final cid = (cd['chat_id'] as num?)?.toInt() ?? 0;
        if (cid > 0 && removedChatIds.remove(cid)) notifyListeners();
        loadChats();
        break;
      case 'profile_changed':
        final pd = (ev['data'] as Map<String, dynamic>?) ?? {};
        final uid = (pd['user_id'] as num?)?.toInt() ?? 0;
        final nick = pd['nickname'] as String? ?? '';
        final av = pd['avatar'] as String? ?? '';
        // 资料卡上的补充信息，对方改了这边也立刻跟着变
        final age = (pd['age'] as num?)?.toInt();
        final region = pd['region'] as String?;
        final gender = pd['gender'] as String?;
        User withExtra(User u) => u.copyWith(
          nickname: nick,
          avatar: av,
          age: age,
          region: region,
          gender: gender,
        );
        if (uid > 0) {
          for (var i = 0; i < friends.length; i++) {
            if (friends[i].id == uid) {
              friends[i] = withExtra(friends[i]);
            }
          }
          if (me != null && me!.id == uid) {
            me = withExtra(me!);
          }
          // 会话列表里的对方资料也跟着换
          for (var i = 0; i < chats.length; i++) {
            final p = chats[i].peer;
            if (p != null && p.id == uid) {
              chats[i] = chats[i].copyWith(
                title: nick.isEmpty ? chats[i].title : nick,
                peer: withExtra(p),
              );
            }
          }
          notifyListeners();
        }
        break;
      case 'presence':
        final d = ev['data'] as Map<String, dynamic>;
        final uid = (d['user_id'] as num).toInt();
        final online = d['online'] as bool? ?? false;
        chats = chats
            .map(
              (c) => c.peer?.id == uid
                  ? c.copyWith(peer: c.peer!.copyWith(online: online))
                  : c,
            )
            .toList();
        notifyListeners();
        break;
      case 'typing':
        final d = ev['data'] as Map<String, dynamic>;
        final uid = (d['user_id'] as num).toInt();
        if (uid != me?.id) {
          _typingAt[uid] = DateTime.now();
          notifyListeners();
          Timer(const Duration(seconds: 4), notifyListeners);
        }
        break;
      case 'open_chat':
        final d = ev['data'] as Map<String, dynamic>;
        final id = (d['chat_id'] as num?)?.toInt() ?? 0;
        if (id > 0) {
          pendingOpenChatId = id;
          notifyListeners();
        }
        break;
    }
  }

  void _onNewMessage(Message m) {
    // 删掉的对话又来了新消息，说明它复活了：清掉「已删除」标记，
    // 否则从通讯录像以前那样点进去会被当成空壳弹出来
    removedChatIds.remove(m.chatId);
    final list = messages[m.chatId] ??= [];
    // 用 client_msg_id 或 id 去重（多端同步会收到自己发的消息）
    final idx = list.indexWhere(
      (x) =>
          (x.id != 0 && x.id == m.id) ||
          (m.clientMsgId.isNotEmpty && x.clientMsgId == m.clientMsgId),
    );
    if (idx >= 0) {
      list[idx] = m;
    } else {
      list.add(m);
      list.sort(
        (a, b) => a.createdAt != b.createdAt
            ? a.createdAt.compareTo(b.createdAt)
            : a.id.compareTo(b.id),
      );
    }

    final isMine = m.senderId == me?.id;
    final isOpen = currentChatId == m.chatId;

    // 更新会话列表
    final ci = chats.indexWhere((c) => c.id == m.chatId);
    if (ci >= 0) {
      final c = chats[ci];
      chats[ci] = c.copyWith(
        lastMessage: m,
        updatedAt: m.createdAt,
        unreadCount: (!isMine && !isOpen)
            ? c.unreadCount + 1
            : (isOpen ? 0 : c.unreadCount),
      );
      sortChats();
    } else {
      loadChats(silent: true);
    }

    if (!isMine) {
      // 对方能发出这条消息，说明这条之前的消息她一定看过了
      final guess = m.id - 1;
      if (guess > (peerLastRead[m.chatId] ?? 0)) {
        peerLastRead[m.chatId] = guess;
        LocalCache.savePeerReads(peerLastRead);
      }
    }
    if (!isMine && isOpen) {
      markRead(m.chatId, m.id);
    }
    // 已经在前台看到这条消息了，把可能残留的通知栏条目清掉
    if (!isMine) {
      NativeBridge.cancelNotification(m.chatId);
    }
    notifyListeners();
  }

  // ---------------- 会话与消息 ----------------

  Future<void> loadChats({bool silent = false}) async {
    // 会话列表只从服务端取，本地不留
    try {
      chats = await api.listChats();
      _applyLocalPins();
      sortChats();
      notifyListeners();
    } catch (e) {
      if (!silent) {
        lastError = e.toString();
        notifyListeners();
      }
    }
  }

  Future<Chat> startDirectChat(User peer) async {
    // 已有会话就直接用本地的，省一次网络往返，点进去是秒开的
    for (final c in chats) {
      if (c.peer?.id == peer.id) return c;
    }
    final chat = await api.createDirect(peer.id);
    // 之前删过这条对话：服务端是复用同一个 chat 的，这里必须把「已删除」的
    // 标记清掉，否则一进聊天页就被 _onApp 判定成空壳直接弹回去，只能重启 App 才好
    removedChatIds.remove(chat.id);
    messages.remove(chat.id);
    final idx = chats.indexWhere((c) => c.id == chat.id);
    if (idx >= 0) {
      chats[idx] = chat;
    } else {
      chats = [chat, ...chats];
      sortChats();
    }
    notifyListeners();
    return chat;
  }

  Future<List<User>> searchUsers(String q) => api.searchUsers(q);

  Future<void> openChat(int chatId) async {
    currentChatId = chatId;
    // 聊天文字只在服务端，进会话一律从线上拉
    NativeBridge.cancelNotification(chatId);
    final ci = chats.indexWhere((c) => c.id == chatId);
    if (ci >= 0 && chats[ci].unreadCount != 0) {
      chats[ci] = chats[ci].copyWith(unreadCount: 0);
    }
    notifyListeners();
    await loadMessages(chatId);
    final list = messages[chatId];
    if (list != null && list.isNotEmpty) {
      markRead(chatId, list.last.id);
    }
  }

  void closeChat() {
    currentChatId = null;
  }

  Future<void> loadMessages(
    int chatId, {
    int beforeId = 0,
    bool silent = false,
  }) async {
    try {
      final local = messages[chatId] ?? [];
      final lastId = local.isEmpty ? 0 : local.last.id;
      // 本地已经有内容，就只问增量，省流量
      final page = await api.messages(
        chatId,
        beforeId: beforeId,
        afterId: (beforeId == 0 && lastId > 0) ? lastId : 0,
      );
      // 只有服务端明确给出更靠后的已读位置才更新，缺字段时保留本地记录
      if (page.peerLastRead > (peerLastRead[chatId] ?? 0)) {
        peerLastRead[chatId] = page.peerLastRead;
        LocalCache.savePeerReads(peerLastRead);
      } else if (!peerLastRead.containsKey(chatId)) {
        peerLastRead[chatId] = page.peerLastRead;
      }
      // 增量接口在旧服务端上不带「对方读到哪」，补一次轻量请求把双勾捞回来
      if ((peerLastRead[chatId] ?? 0) == 0) {
        try {
          final probe = await api.messages(chatId, limit: 1);
          if (probe.peerLastRead > (peerLastRead[chatId] ?? 0)) {
            peerLastRead[chatId] = probe.peerLastRead;
            await LocalCache.savePeerReads(peerLastRead);
          }
        } catch (_) {}
      }
      final list = messages[chatId] ??= [];
      for (final m in page.messages) {
        if (!list.any((x) => x.id == m.id)) list.add(m);
      }
      list.sort(
        (a, b) => a.createdAt != b.createdAt
            ? a.createdAt.compareTo(b.createdAt)
            : a.id.compareTo(b.id),
      );
      // 对方在这个会话里最后说过话，就说明那条之前的消息她已经读过了
      int? lastPeerMsgId;
      for (final m in list.reversed) {
        if (m.senderId != me?.id && m.id > 0) {
          lastPeerMsgId = m.id;
          break;
        }
      }
      if (lastPeerMsgId != null) {
        final guess = lastPeerMsgId - 1;
        if (guess > (peerLastRead[chatId] ?? 0)) {
          peerLastRead[chatId] = guess;
          await LocalCache.savePeerReads(peerLastRead);
        }
      }

      hasMore[chatId] = page.hasMore;

      notifyListeners();
    } catch (e) {
      if (!silent) {
        lastError = e.toString();
        notifyListeners();
      }
    }
  }

  Future<void> loadOlder(int chatId) async {
    final list = messages[chatId];
    if (list == null || list.isEmpty) return;
    if (hasMore[chatId] != true) return;
    await loadMessages(chatId, beforeId: list.first.id);
  }

  Future<void> sendText(int chatId, String text, {int replyTo = 0}) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final clientId = 'c${DateTime.now().microsecondsSinceEpoch}';
    final list = messages[chatId] ??= [];
    final temp = Message(
      id: 0,
      chatId: chatId,
      senderId: me!.id,
      clientMsgId: clientId,
      type: 'text',
      text: t,
      replyTo: replyTo,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MsgStatus.sending,
    );
    list.add(temp);
    notifyListeners();

    try {
      final saved = await api.sendMessage(
        chatId,
        t,
        clientMsgId: clientId,
        replyTo: replyTo,
      );
      // 真的发到服务器了才响一声、震一下
      SendFeedback.play();
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list[i] = saved;
      final ci = chats.indexWhere((c) => c.id == chatId);
      if (ci >= 0) {
        chats[ci] = chats[ci].copyWith(
          lastMessage: saved,
          updatedAt: saved.createdAt,
        );
      }

      notifyListeners();
    } catch (e) {
      final why = _whyOf(e);
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) {
        if (_isBlockedReason(why)) {
          // 被拉黑这种压根发不出去，别在聊天里留一条红色气泡
          list.removeAt(i);
        } else {
          list[i] = list[i].copyWith(status: MsgStatus.failed);
        }
      }
      lastError = why;
      notifyListeners();
      throw ApiException(why);
    }
  }

  /// 服务端那句话直接拿来用，别套一层 "Exception:"
  /// 给界面用：把异常翻成一句能直接弹给用户的话
  String errText(Object e) => _whyOf(e);

  static String _whyOf(Object e) {
    if (e is ApiException) return e.message;
    var t = e.toString();
    if (t.startsWith('ApiException: ')) t = t.substring(14);
    return t;
  }

  static bool _isBlockedReason(String why) =>
      why.contains('拉黑') || why.contains('还不是好友');

  /// 生成一张小缩略图：图片压到 360px，视频取首帧
  Future<File?> _makeThumb(File src, String kind) async {
    final tmp = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    if (kind == 'image') {
      final out = await FlutterImageCompress.compressAndGetFile(
        src.absolute.path,
        '${tmp.path}/yx_thumb_$stamp.jpg',
        minWidth: 360,
        quality: 62,
      );
      return out == null ? null : File(out.path);
    }
    try {
      return await VideoCompress.getFileThumbnail(src.path, quality: 60);
    } catch (_) {
      return null;
    }
  }

  /// 缩略图上传失败不影响消息本身，所以整段都吞掉异常
  Future<int> _uploadThumb(File f, int chatId) async {
    final name = f.path.split(Platform.pathSeparator).last;
    try {
      final size = await f.length();
      final t = await api.presign(name, size, chatId, role: 'thumb');
      if (t != null) {
        await api.uploadDirect(t.uploadUrl, f);
        try {
          await api.commitMedia(t.id);
        } catch (_) {}
        return t.id;
      }
      // 缩略图也不走服务器：没配存储就干脆不要缩略图
      return 0;
    } catch (_) {
      return 0;
    }
  }

  /// 发送附件。[kind] 取 image / video / audio / file。
  /// [original] 只在图片上生效，为 true 表示按原图发送。
  /// 每个会话里最早一条消息的时间，用来算「认识第 N 天」。
  /// 只往更早的方向更新，翻历史不会把日期改晚。
  final Map<int, int> chatFirstAt = {};

  void noteFirstMessage(int chatId, int createdAt) {
    if (chatId <= 0 || createdAt <= 0) return;
    final cur = chatFirstAt[chatId] ?? 0;
    if (cur != 0 && createdAt >= cur) return;
    chatFirstAt[chatId] = createdAt;
    final p = _prefs;
    if (p != null) {
      unawaited(p.setInt('first_at_$chatId', createdAt));
    }
  }

  void loadFirstAts() {
    final p = _prefs;
    if (p == null) return;
    for (final k in p.getKeys()) {
      if (!k.startsWith('first_at_')) continue;
      final id = int.tryParse(k.substring('first_at_'.length));
      final v = p.getInt(k);
      if (id != null && v != null && v > 0) chatFirstAt[id] = v;
    }
  }

  /// 每个私聊里养的那只萤火虫（按会话缓着，进页面先拿服务端的）
  final Map<int, PetState> pets = {};

  /// 别人动了萤火虫时的通知，养成页面订阅它做动画
  final ValueNotifier<Map<String, dynamic>?> petEvent =
      ValueNotifier<Map<String, dynamic>?>(null);

  Future<PetState> loadPet(int chatId) async {
    final j = await api.petState(chatId);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  /// 喂食 / 摸摸 / 逗它玩，返回动完之后的完整状态
  Future<PetState> petAction(int chatId, String kind) async {
    final j = await api.petAction(chatId, kind);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  /// 发起领养（要对方点头）
  Future<PetState> claimPet(int chatId) async {
    final j = await api.petClaim(chatId);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  /// 回应对方的领养邀请
  Future<PetState> answerPetClaim(int chatId, bool agree) async {
    final j = await api.petClaimAnswer(chatId, agree);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  /// 先不要：以后不再弹
  Future<PetState> dismissPetClaim(int chatId) async {
    final j = await api.petDismiss(chatId);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  Future<PetState> renamePet(int chatId, String name) async {
    final j = await api.petName(chatId, name);
    final p = PetState.fromJson(j);
    pets[chatId] = p;
    notifyListeners();
    return p;
  }

  /// 对局事件回调：跳一跳页面进来时挂上，退出时置空
  void Function(Map<String, dynamic> data)? onGameEvent;

  /// 发给对方的对局动作（不落库，对方在线才收得到）
  Future<void> gameRelay(
    int chatId,
    String kind,
    Map<String, dynamic> payload,
  ) async {
    try {
      await api.gameRelay(chatId, kind, payload);
    } catch (_) {
      // 对局心跳丢了不提示，下一拍会补上
    }
  }

  /// 双击头像拍一拍
  Future<void> sendPoke(int chatId) async {
    final clientId = 'p${DateTime.now().microsecondsSinceEpoch}';
    final list = messages[chatId] ??= [];
    final temp = Message(
      id: 0,
      chatId: chatId,
      senderId: me!.id,
      clientMsgId: clientId,
      type: 'poke',
      text: '',
      replyTo: 0,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MsgStatus.sending,
    );
    list.add(temp);
    notifyListeners();
    try {
      final saved = await api.sendMessage(
        chatId,
        '',
        clientMsgId: clientId,
        type: 'poke',
      );
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list[i] = saved;
      final ci = chats.indexWhere((c) => c.id == chatId);
      if (ci >= 0) {
        chats[ci] = chats[ci].copyWith(
          lastMessage: saved,
          updatedAt: saved.createdAt,
        );
      }
      notifyListeners();
    } catch (e) {
      final why = _whyOf(e);
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list.removeAt(i);
      lastError = why;
      notifyListeners();
      throw ApiException(why);
    }
  }

  /// 发一条位置：坐标放正文里，不传附件
  Future<void> sendLocation(
    int chatId,
    double lat,
    double lng, {
    double accuracy = 0,
    String label = '',
  }) async {
    final clientId = 'l${DateTime.now().microsecondsSinceEpoch}';
    final body = jsonEncode({
      'lat': double.parse(lat.toStringAsFixed(6)),
      'lng': double.parse(lng.toStringAsFixed(6)),
      if (accuracy > 0) 'acc': accuracy.round(),
      if (label.isNotEmpty) 'label': label,
    });
    final list = messages[chatId] ??= [];
    final temp = Message(
      id: 0,
      chatId: chatId,
      senderId: me!.id,
      clientMsgId: clientId,
      type: 'location',
      text: body,
      replyTo: 0,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MsgStatus.sending,
    );
    list.add(temp);
    notifyListeners();
    try {
      final saved = await api.sendMessage(
        chatId,
        body,
        clientMsgId: clientId,
        type: 'location',
      );
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list[i] = saved;
      final ci = chats.indexWhere((c) => c.id == chatId);
      if (ci >= 0) {
        chats[ci] = chats[ci].copyWith(
          lastMessage: saved,
          updatedAt: saved.createdAt,
        );
      }
      notifyListeners();
    } catch (e) {
      final why = _whyOf(e);
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list.removeAt(i);
      lastError = why;
      notifyListeners();
      throw ApiException(why);
    }
  }

  /// 给一条消息点表情，同一个人同一个表情再点一次是取消
  Future<void> react(Message m, String emoji) async {
    final list = messages[m.chatId];
    if (list == null || m.id == 0) return;
    final i = list.indexWhere((x) => x.id == m.id);
    if (i < 0) return;
    final before = list[i].reactions;
    final next = <String, List<int>>{
      for (final e in before.entries) e.key: List<int>.from(e.value),
    };
    final ids = next[emoji] ?? <int>[];
    final myId = me?.id ?? 0;
    if (ids.contains(myId)) {
      ids.remove(myId);
    } else {
      ids.add(myId);
    }
    if (ids.isEmpty) {
      next.remove(emoji);
    } else {
      next[emoji] = ids;
    }
    list[i] = list[i].copyWith(reactions: next);
    notifyListeners();
    try {
      await api.react(m.id, emoji);
    } catch (e) {
      final j = list.indexWhere((x) => x.id == m.id);
      if (j >= 0) {
        list[j] = list[j].copyWith(reactions: before);
        lastError = _whyOf(e);
        notifyListeners();
      }
    }
  }

  /// 把服务端下发的 reactions 原始 JSON 贴到对应消息上
  void applyReaction(int msgId, String raw, {int chatId = 0}) {
    Iterable<int> keys = chatId > 0 ? [chatId] : messages.keys;
    for (final cid in keys) {
      final list = messages[cid];
      if (list == null) continue;
      final i = list.indexWhere((x) => x.id == msgId);
      if (i < 0) continue;
      final parsed = <String, List<int>>{};
      if (raw.trim().isNotEmpty) {
        try {
          final m = jsonDecode(raw) as Map<String, dynamic>;
          m.forEach((k, v) {
            if (v is List) {
              final ids = v
                  .whereType<num>()
                  .map((e) => e.toInt())
                  .where((e) => e > 0)
                  .toList();
              if (ids.isNotEmpty) parsed[k] = ids;
            }
          });
        } catch (_) {}
      }
      list[i] = list[i].copyWith(reactions: parsed);
      notifyListeners();
      return;
    }
  }

  /// 发一张贴纸。正文只放贴纸编号，素材在两边 App 里，不占存储也不走流量。
  Future<void> sendSticker(
    int chatId,
    String stickerId, {
    int replyTo = 0,
  }) async {
    if (stickerId.isEmpty) return;
    final clientId = 'c${DateTime.now().microsecondsSinceEpoch}';
    final list = messages[chatId] ??= [];
    final temp = Message(
      id: 0,
      chatId: chatId,
      senderId: me!.id,
      clientMsgId: clientId,
      type: 'sticker',
      text: stickerId,
      replyTo: replyTo,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MsgStatus.sending,
    );
    list.add(temp);
    notifyListeners();

    try {
      final saved = await api.sendMessage(
        chatId,
        stickerId,
        clientMsgId: clientId,
        replyTo: replyTo,
        type: 'sticker',
      );
      SendFeedback.play();
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list[i] = saved;
      final ci = chats.indexWhere((c) => c.id == chatId);
      if (ci >= 0) {
        chats[ci] = chats[ci].copyWith(
          lastMessage: saved,
          updatedAt: saved.createdAt,
        );
      }
      notifyListeners();
    } catch (e) {
      final why = _whyOf(e);
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) {
        if (_isBlockedReason(why)) {
          list.removeAt(i);
        } else {
          list[i] = list[i].copyWith(status: MsgStatus.failed);
        }
      }
      lastError = why;
      notifyListeners();
      throw ApiException(why);
    }
  }

  /// 直传报错后核对对象是否其实已经落桶。
  /// 网络中断、5xx、408/429 这类错误下，字节可能已经传完（自建 MinIO 套
  /// Cloudflare 时常见 502/504 但对象已在桶里），让服务端 commit 核对一次；
  /// 4xx 是对象存储明确拒绝（签名/权限/超限/格式），对象一定不存在，直接报错。
  Future<bool> _mediaMaybeStored(int mediaId, Object err) async {
    if (err is ApiException) {
      const definite = {400, 401, 403, 404, 413, 415};
      if (definite.contains(err.status)) return false;
    }
    try {
      await api.commitMedia(mediaId);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> sendMedia(
    int chatId,
    File file, {
    String kind = 'image',
    bool isVideo = false,
    required bool original,
    File? prepared,
    String? displayName,
    int duration = 0,
  }) async {
    if (isVideo) kind = 'video';
    final clientId = 'c${DateTime.now().microsecondsSinceEpoch}';
    final list = messages[chatId] ??= [];
    // 文件消息在上传前就把名字和大小挂在临时消息上，气泡立刻能显示成一张纸
    final localName =
        displayName ?? file.path.split(Platform.pathSeparator).last;
    var localSize = 0;
    if (kind == 'file') {
      try {
        localSize = await file.length();
      } catch (_) {}
    }
    final temp = Message(
      id: 0,
      chatId: chatId,
      senderId: me!.id,
      clientMsgId: clientId,
      type: kind,
      text: '',
      replyTo: 0,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MsgStatus.sending,
      localPath: file.path,
      media: kind == 'file' ? Media(name: localName, size: localSize) : null,
    );
    list.add(temp);
    uploadProgress[clientId] = 0;
    final token = UploadToken();
    _uploadTokens[clientId] = token;
    notifyListeners();

    File? compressed;
    try {
      // 图片且不选原图时才压缩，视频一律原样上传
      var toSend = file;
      if (kind == 'image' && !original) {
        compressed = prepared ?? await _compressImage(file);
        if (compressed != null) toSend = compressed;
      } else if (kind == 'video' && prepared != null) {
        // 视频在外面已经压好了，直接传压缩版
        compressed = prepared;
        toSend = prepared;
      }

      uploadProgress[clientId] = 0;
      notifyListeners();

      // 进度回调一秒可能来几百次，每次都重绘整页会掉帧、看着像直接跳到 100%。
      // 这里压到最多 80ms 一次，关键节点（0 和传完）一定放出去。
      var lastTick = 0;
      void tick(double p) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (p >= 1 || now - lastTick >= 80) {
          lastTick = now;
          uploadProgress[clientId] = p.clamp(0.0, 1.0);
          notifyListeners();
        }
      }

      // 服务端配了对象存储就直接传过去，不占自己服务器的上行
      int mediaId;
      final filename = toSend.path.split(Platform.pathSeparator).last;
      final total = await toSend.length();
      PresignTicket? ticket;
      ticket = await api.presign(filename, total, chatId);
      if (ticket == null) {
        // 服务器磁盘一个字节都不碰：存储没配好就明确报错，让用户去后台配
        throw ApiException('还没配置对象存储，文件不会存在服务器上，先去后台配好再发');
      }
      if (ticket != null) {
        try {
          await api.uploadDirect(
            ticket.uploadUrl,
            toSend,
            onProgress: tick,
            token: token,
          );
        } catch (upErr) {
          // 用户主动取消：直接静默退出，不做 commit 核对、不发消息
          if (token.isCancelled) rethrow;
          // 手机这边可能收到了 Cloudflare/MinIO 的 502、504 或断连，
          // 但字节其实已经落桶。让服务端核对一次：能确认（或校验不了但放行）
          // 就继续发消息，只有服务端明确说对象不存在时才把这次上传判失败。
          if (!await _mediaMaybeStored(ticket.id, upErr)) rethrow;
        }
        if (token.isCancelled) return;
        // commit 只是让服务端在后台核对对象大小/是否存在，发消息只校验 presign
        // 时建好的附件记录，并不依赖 commit 结果。自建 MinIO 套 Cloudflare 时
        // 这一步可能要等十几二十秒，不能让用户对着「确认中」干等：改成后台跑，
        // 校验失败也不影响已经传完的消息（服务端本身也会放行）。
        unawaited(
          api.commitMedia(ticket.id).then<void>((_) {}, onError: (Object _) {}),
        );
        mediaId = ticket.id;
      } else {
        mediaId = await api.uploadFile(toSend, onProgress: tick);
      }
      if (token.isCancelled) return;

      final size = await toSend.length();

      // 聊天里只放缩略图，原文件 7 天后服务端就删了，不占空间
      var thumbId = 0;
      if (kind == 'image' || kind == 'video') {
        try {
          final thumb = await _makeThumb(toSend, kind);
          if (thumb != null) {
            thumbId = await _uploadThumb(thumb, chatId);
            if (thumbId > 0) {
              try {
                final dir = await _mediaDir();
                final tp = '${dir.path}/$thumbId.t.jpg';
                await thumb.copy(tp);
                _thumbPaths[thumbId] = tp;
              } catch (_) {}
            }
          }
        } catch (_) {}
      }

      final media = Media(
        id: mediaId,
        size: size,
        thumbId: thumbId,
        original: original || kind != 'image',
        duration: duration,
        name: displayName ?? '',
      );

      // 服务器那头的文件迟早会被清掉，本地必须先留一份，自己随时能看
      try {
        final dir = await _mediaDir();
        final ext = kind == 'image'
            ? 'jpg'
            : (displayName != null && displayName.contains('.'))
            ? displayName.split('.').last
            : kind == 'video'
            ? 'mp4'
            : kind == 'audio'
            ? 'm4a'
            : 'bin';
        final path = '${dir.path}/$mediaId.$ext';
        await toSend.copy(path);
        _mediaPaths[mediaId] = path;
      } catch (_) {}

      if (token.isCancelled) return;
      // 弱网下可能服务器已经存好、响应却超时：用同一个 client_msg_id 再发一次，
      // 服务端按幂等键返回原消息，不会重复发。
      Message saved;
      try {
        saved = await api.sendMessage(
          chatId,
          '',
          clientMsgId: clientId,
          type: kind,
          media: media,
        );
      } on ApiException catch (e) {
        if (token.isCancelled) rethrow;
        final retryable = e.status == 0 || e.status >= 500;
        if (!retryable) rethrow;
        await Future<void>.delayed(const Duration(seconds: 1));
        if (token.isCancelled) rethrow;
        saved = await api.sendMessage(
          chatId,
          '',
          clientMsgId: clientId,
          type: kind,
          media: media,
        );
      }
      // 发消息的请求没法即时掐断，但用户已在等待期间删除：
      // 不把本地气泡替换成已发送，也不更新会话列表（服务端若已落库，
      // 会通过新消息推送以正常消息出现，可再删）。
      if (token.isCancelled) return;
      SendFeedback.play();
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) list[i] = saved;
      final ci = chats.indexWhere((c) => c.id == chatId);
      if (ci >= 0) {
        chats[ci] = chats[ci].copyWith(
          lastMessage: saved,
          updatedAt: saved.createdAt,
        );
      }
    } catch (e) {
      // 用户主动取消：气泡已由 cancelSending 删除，静默结束，不标失败、不弹错
      if (token.isCancelled) return;
      final why = _whyOf(e);
      final i = list.indexWhere((x) => x.clientMsgId == clientId);
      if (i >= 0) {
        if (_isBlockedReason(why)) {
          list.removeAt(i);
        } else {
          list[i] = list[i].copyWith(status: MsgStatus.failed);
        }
      }
      lastError = why;
      notifyListeners();
      throw ApiException(why);
    } finally {
      _uploadTokens.remove(clientId);
      uploadProgress.remove(clientId);
      // 压缩产生的临时文件用完就删
      if (compressed != null) {
        try {
          if (await compressed.exists()) await compressed.delete();
        } catch (_) {}
      }
      notifyListeners();
    }
  }

  /// 换掉一条自己媒体消息里的附件：先压缩再上传，然后就地替换
  Future<bool> replaceMedia(
    int chatId,
    Message old,
    File picked, {
    required String kind,
    String name = '',
    int duration = 0,
  }) async {
    File? packed;
    try {
      var toSend = picked;
      if (kind == 'image') {
        packed = await _compressImage(picked);
        if (packed != null) toSend = packed;
      } else if (kind == 'video') {
        packed = await compressVideo(picked);
        if (packed != null) toSend = packed;
      }

      final filename = toSend.path.split(Platform.pathSeparator).last;
      final total = await toSend.length();
      int mediaId;
      PresignTicket? ticket;
      ticket = await api.presign(filename, total, chatId);
      if (ticket == null) {
        throw ApiException('还没配置对象存储，文件不会存在服务器上，先去后台配好再发');
      }
      if (ticket != null) {
        try {
          await api.uploadDirect(ticket.uploadUrl, toSend);
        } catch (upErr) {
          if (!await _mediaMaybeStored(ticket.id, upErr)) rethrow;
        }
        // 同 sendMedia：commit 只做后台核对，不挡住替换消息
        unawaited(
          api.commitMedia(ticket.id).then<void>((_) {}, onError: (Object _) {}),
        );
        mediaId = ticket.id;
      } else {
        mediaId = await api.uploadFile(toSend);
      }

      final size = await toSend.length();
      await api.replaceMessageMedia(
        old.id,
        mediaId,
        duration: duration,
        name: name,
      );

      // 新附件本地留一份，界面立刻能看到
      String? localPath = picked.path;
      try {
        final dir = await _mediaDir();
        final ext = kind == 'image'
            ? 'jpg'
            : kind == 'video'
            ? 'mp4'
            : (name.contains('.') ? name.split('.').last : 'bin');
        final path = '${dir.path}/$mediaId.$ext';
        await toSend.copy(path);
        _mediaPaths[mediaId] = path;
        localPath = path;
      } catch (_) {}

      final list = messages[chatId] ?? [];
      final i = list.indexWhere((m) => m.id == old.id);
      if (i >= 0) {
        list[i] = list[i].copyWith(
          media: Media(id: mediaId, size: size, duration: duration, name: name),
          localPath: localPath,
          editedAt: DateTime.now().millisecondsSinceEpoch,
        );
      }

      notifyListeners();
      return true;
    } catch (e) {
      lastError = e.toString();
      return false;
    } finally {
      if (packed != null) {
        try {
          if (await packed.exists()) await packed.delete();
        } catch (_) {}
      }
    }
  }

  /// 发送前先把压缩结果算出来，好让用户看到到底能压到多大
  Future<File?> prepareImage(File input) => _compressImage(input);

  /// 压缩图片：限制长边 1600、质量 82，肉眼看不出差别但体积小很多
  Future<File?> _compressImage(File input) async {
    try {
      final dir = Directory.systemTemp;
      final target =
          '${dir.path}/yx_${DateTime.now().microsecondsSinceEpoch}.jpg';
      final out = await FlutterImageCompress.compressAndGetFile(
        input.absolute.path,
        target,
        quality: 82,
        minWidth: 1600,
        minHeight: 1600,
      );
      if (out == null) return null;
      // 压缩后反而更大就不划算，直接用原图
      final a = await input.length();
      final b = await File(out.path).length();
      if (b >= a) {
        await File(out.path).delete();
        return null;
      }
      return File(out.path);
    } catch (_) {
      return null;
    }
  }

  /// 压缩视频：中等质量重编码，30 秒短片一般能控制在 10MB 上下
  Future<File?> compressVideo(File input) async {
    try {
      final info = await VideoCompress.compressVideo(
        input.path,
        quality: VideoQuality.MediumQuality,
        deleteOrigin: false,
        includeAudio: true,
      ).timeout(const Duration(seconds: 180));
      final out = info?.file;
      if (out == null) return null;
      // 压完反而更大就没意义
      final a = await input.length();
      final b = await out.length();
      if (b >= a) return null;
      return out;
    } catch (_) {
      return null;
    }
  }

  /// 每个会话已经成功上报过的最新的已读位置，避免重复请求
  final Map<int, int> _readReported = {};

  Future<void> markRead(int chatId, int messageId) async {
    if (messageId <= 0) return;
    if ((_readReported[chatId] ?? 0) >= messageId) return;
    // 实时通道先发一份，对方在线就是秒变双勾
    _rt?.sendRead(chatId, messageId);
    // 再走 HTTP 落库：长连接断着的时候也不会把已读弄丢
    try {
      await api.markRead(chatId, messageId);
      _readReported[chatId] = messageId;
    } catch (_) {
      // 网络不行就下次再报，不记已上报
    }
    notifyListeners();
  }

  void sendTyping(int chatId) {
    _rt?.sendTyping(chatId);
  }
}

/// 连接状态的三种结果
enum LinkState { connected, connecting, failed }
