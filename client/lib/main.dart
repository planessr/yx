import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/app_state.dart';
import 'core/native_bridge.dart';
import 'core/call_manager.dart';
import 'core/theme.dart';
import 'models/models.dart';
import 'pages/call_page.dart';
import 'pages/chat_page.dart';
import 'pages/home_page.dart';
import 'pages/login_page.dart';
import 'pages/video_call_page.dart';
import 'widgets/voice_call_window.dart';
import 'widgets/video_call_window.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _trustOwnCa();
  runApp(const YunxinApp());
}

/// 服务端用的是自签证书，Dart 自带的根证书库里没有它。
/// 这里把自己那张根证书塞进 SecurityContext：之后所有走 dart:io 的请求
/// （http、Image.network、WebSocket）都信任它，别人的伪造证书一律拒绝。
Future<void> _trustOwnCa() async {
  try {
    final data = await rootBundle.load('assets/certs/yx_ca.pem');
    final ctx = SecurityContext(withTrustedRoots: true)
      ..setTrustedCertificatesBytes(data.buffer.asUint8List());
    HttpOverrides.global = _CaOverrides(ctx);
  } catch (e) {
    debugPrint('[TLS] 内置根证书加载失败：$e');
  }
}

class _CaOverrides extends HttpOverrides {
  _CaOverrides(this.ctx);

  final SecurityContext ctx;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(ctx);
}

class YunxinApp extends StatefulWidget {
  const YunxinApp({super.key});

  /// 全局唯一的状态对象。放在这里而不是 State 私有字段，
  /// 是为了让测试能直接拿到同一份状态（外观、登录态都靠它）。
  static final AppState instance = AppState();

  @override
  State<YunxinApp> createState() => _YunxinAppState();
}

class _YunxinAppState extends State<YunxinApp> {
  final AppState _app = YunxinApp.instance;
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  int? _handledChatId;
  bool _callPageOpen = false;
  bool _videoCallPageOpen = false;
  bool _kickedShown = false;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onAppChanged);
    _app.call.addListener(_onCallChanged);
    _app.vcall.addListener(_onVideoCallChanged);
    _app.init();
  }

  @override
  void dispose() {
    _app.removeListener(_onAppChanged);
    _app.call.removeListener(_onCallChanged);
    _app.vcall.removeListener(_onVideoCallChanged);
    _app.dispose();
    super.dispose();
  }

  /// 视频通话：独立的一套页面，和语音那套的推页逻辑互不影响
  void _onVideoCallChanged() {
    final nav = _navKey.currentState;
    if (nav == null) return;
    final st = _app.vcall.state;
    final minimized = _app.vcall.minimized;
    if (st != CallState.idle && !_videoCallPageOpen && !minimized) {
      _videoCallPageOpen = true;
      nav
          .push(
            MaterialPageRoute(
              builder: (_) => VideoCallPage(call: _app.vcall),
              fullscreenDialog: true,
            ),
          )
          .then((_) => _videoCallPageOpen = false);
    } else if (st == CallState.idle && _videoCallPageOpen) {
      _videoCallPageOpen = false;
      nav.pop();
    }
  }

  /// 小窗点回来：先复位再推页
  void _expandVideoCall() {
    final nav = _navKey.currentState;
    if (nav == null || _videoCallPageOpen) return;
    _app.vcall.restore();
    _videoCallPageOpen = true;
    nav
        .push(
          MaterialPageRoute(
            builder: (_) => VideoCallPage(call: _app.vcall),
            fullscreenDialog: true,
          ),
        )
        .then((_) => _videoCallPageOpen = false);
  }

  /// 通话状态一变就把全屏界面推上来，结束后再收掉
  void _onCallChanged() {
    final nav = _navKey.currentState;
    if (nav == null) return;
    final st = _app.call.state;

    if (st != CallState.idle && !_callPageOpen && !_app.call.minimized) {
      _callPageOpen = true;
      nav
          .push(
            MaterialPageRoute(
              builder: (_) => CallPage(call: _app.call),
              fullscreenDialog: true,
            ),
          )
          .then((_) => _callPageOpen = false);
    } else if (st == CallState.idle && _callPageOpen) {
      _callPageOpen = false;
      nav.pop();
    }
    if (st == CallState.idle) {
      // 通话结束，不再保持"压在锁屏上层"
      NativeBridge.clearLockScreenFlag();
    }
  }

  /// 语音小窗点回来：先复位再推页
  void _expandVoiceCall() {
    final nav = _navKey.currentState;
    if (nav == null || _callPageOpen) return;
    _app.call.restore();
    _callPageOpen = true;
    nav
        .push(
          MaterialPageRoute(
            builder: (_) => CallPage(call: _app.call),
            fullscreenDialog: true,
          ),
        )
        .then((_) => _callPageOpen = false);
  }

  /// 账号被顶下线 / 被管理员处理：弹一次说明，再退回登录页
  void _onAppChanged() {
    final why = _app.kickedReason;
    if (why != null && !_kickedShown) {
      _kickedShown = true;
      final other = why.contains('另一台设备') || why.contains('其他设备');
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final nav = _navKey.currentState;
        if (nav == null) {
          _kickedShown = false;
          return;
        }
        await showDialog<void>(
          context: nav.context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: Text(other ? '账号已在另一台设备登录' : why),
            content: Text(
              other
                  ? '这台手机已经退出登录了。\n\n如果刚才是你自己在别的手机上登录，那就是正常现象，重新登录一下就能继续用。\n\n如果不是你本人操作，说明密码可能被别人知道了，建议马上改密码。'
                  : '你已被下线，请重新登录。',
              style: const TextStyle(height: 1.6),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
        await _app.logout();
        _kickedShown = false;
      });
    }

    final id = _app.pendingOpenChatId;
    if (id == null) return;
    if (!_app.loggedIn) return; // 还没登录，先留着，登录后再跳
    if (id == _handledChatId) return;
    _handledChatId = id;
    _app.pendingOpenChatId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _openChat(id));
  }

  Future<void> _openChat(int chatId) async {
    final nav = _navKey.currentState;
    if (nav == null) return;

    Chat? chat;
    for (final c in _app.chats) {
      if (c.id == chatId) {
        chat = c;
        break;
      }
    }
    if (chat == null) {
      await _app.loadChats(silent: true);
      for (final c in _app.chats) {
        if (c.id == chatId) {
          chat = c;
          break;
        }
      }
    }
    if (chat == null) return;
    nav.push(
      MaterialPageRoute(
        builder: (_) => ChatPage(app: _app, chat: chat!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 整个 MaterialApp 都要跟着 app 状态重建：以前只包了 home，
    // 切浅色/深色时 themeMode 变了但 MaterialApp 没重建，界面上完全没反应
    return AnimatedBuilder(
      animation: _app,
      builder: (context, _) => MaterialApp(
        title: '萤讯',
        debugShowCheckedModeBanner: false,
        navigatorKey: _navKey,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: _app.themeMode,
        // 切换时不要过渡动画：200 毫秒的渐变在低端机上经常被切成半深半浅，
        // 看着就像"点了没反应"
        themeAnimationDuration: Duration.zero,
        // 保险：再按当前状态显式给整棵界面套一层主题。
        // 有的机型上 MaterialApp 自己挑主题会滞后，这个 builder 包在 Navigator 外面，
        // 页面、弹窗、底部弹层全都吃这一层的主题，不会再出现"选了深色界面还是白的"
        builder: (context, child) {
          final dark = switch (_app.themeMode) {
            ThemeMode.dark => true,
            ThemeMode.light => false,
            ThemeMode.system =>
              MediaQuery.platformBrightnessOf(context) == Brightness.dark,
          };
          final base = Theme(
            data: dark ? AppTheme.dark() : AppTheme.light(),
            child: child ?? const SizedBox.shrink(),
          );
          if (!_app.loggedIn) return base;
          // 视频通话小窗压在整个 App 之上，聊天、翻页都照用
          return Stack(
            children: [
              base,
              VideoCallWindow(call: _app.vcall, onExpand: _expandVideoCall),
              VoiceCallWindow(call: _app.call, onExpand: _expandVoiceCall),
            ],
          );
        },
        home: Builder(
          builder: (context) {
            if (_app.booting) {
              return const Scaffold(
                backgroundColor: Color(0xFF0E1621),
                body: Center(child: CircularProgressIndicator(color: kBrand)),
              );
            }
            return _app.loggedIn ? HomePage(app: _app) : LoginPage(app: _app);
          },
        ),
      ),
    );
  }
}
