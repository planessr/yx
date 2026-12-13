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

  @override
  State<YunxinApp> createState() => _YunxinAppState();
}

class _YunxinAppState extends State<YunxinApp> {
  final AppState _app = AppState();
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  int? _handledChatId;
  bool _callPageOpen = false;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onAppChanged);
    _app.call.addListener(_onCallChanged);
    _app.init();
  }

  @override
  void dispose() {
    _app.removeListener(_onAppChanged);
    _app.call.removeListener(_onCallChanged);
    _app.dispose();
    super.dispose();
  }

  /// 通话状态一变就把全屏界面推上来，结束后再收掉
  void _onCallChanged() {
    final nav = _navKey.currentState;
    if (nav == null) return;
    final st = _app.call.state;

    if (st != CallState.idle && !_callPageOpen) {
      _callPageOpen = true;
      nav
          .push(MaterialPageRoute(
            builder: (_) => CallPage(call: _app.call),
            fullscreenDialog: true,
          ))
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

  /// 收到"点通知进会话"的指令后，切到对应聊天页
  void _onAppChanged() {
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
    nav.push(MaterialPageRoute(builder: (_) => ChatPage(app: _app, chat: chat!)));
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