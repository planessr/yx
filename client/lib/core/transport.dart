import 'dart:async';
import 'dart:convert';

import 'native_bridge.dart';
import 'realtime.dart';

/// 实时通道的统一接口。
/// Android 用原生前台服务（后台不会被回收），其它平台用 Dart 侧连接。
abstract class RealtimeTransport {
  void Function(Map<String, dynamic> event)? onEvent;
  void Function(bool connected)? onConnectionChange;

  bool get connected;
  void connect();
  void close();
  void sendTyping(int chatId);
  void sendRead(int chatId, int messageId);

  /// 通用上行，通话信令走这里
  void sendEvent(Map<String, dynamic> event);
}

/// 桌面 / 网页 / iOS：直接在当前进程里连
class DartTransport implements RealtimeTransport {
  final RealtimeClient _client;

  DartTransport(this._client) {
    _client.onEvent = (e) => onEvent?.call(e);
    _client.onConnectionChange = (c) => onConnectionChange?.call(c);
  }

  @override
  void Function(Map<String, dynamic> event)? onEvent;

  @override
  void Function(bool connected)? onConnectionChange;

  @override
  bool get connected => _client.connected;

  @override
  void connect() => _client.connect();

  @override
  void close() => _client.close();

  @override
  void sendRead(int chatId, int messageId) => _client.sendRead(chatId, messageId);

  @override
  void sendTyping(int chatId) => _client.sendTyping(chatId);

  @override
  void sendEvent(Map<String, dynamic> event) => _client.send(event);
}

/// Android 用：原生服务优先（能后台常驻），8 秒还没连上就让 Dart 自己连一条，
/// 保证 App 在前台时一定能收发，不至于卡在"连接中"。
class HybridTransport implements RealtimeTransport {
  final NativeTransport _native;
  final DartTransport _dart;

  HybridTransport({required this._native, required this._dart});

  Timer? _fallback;
  bool _usingDart = false;
  bool _connected = false;

  @override
  void Function(Map<String, dynamic> event)? onEvent;

  @override
  void Function(bool connected)? onConnectionChange;

  void _mark(bool v) {
    if (_connected == v) return;
    _connected = v;
    onConnectionChange?.call(v);
  }

  @override
  bool get connected => _connected;

  @override
  void connect() {
    _native.onEvent = (e) {
      if (!_usingDart) onEvent?.call(e);
    };
    _native.onConnectionChange = (ok) {
      if (ok) {
        _fallback?.cancel();
        if (_usingDart) {
          _dart.close();
          _usingDart = false;
        }
      } else {
        // 原生又断了：给它 8 秒，不行就换 Dart 顶上
        _armFallback();
      }
      _mark(ok);
    };

    _dart.onEvent = (e) {
      if (_usingDart) onEvent?.call(e);
    };
    _dart.onConnectionChange = (ok) {
      if (_usingDart) _mark(ok);
    };

    _native.connect();

    _armFallback();
  }

  /// 原生迟迟连不上就换 Dart 直连，前台先能用
  void _armFallback() {
    _fallback?.cancel();
    _fallback = Timer(const Duration(seconds: 8), () {
      if (_native.connected || _usingDart) return;
      _usingDart = true;
      _dart.connect();
    });
  }

  @override
  void close() {
    _fallback?.cancel();
    _usingDart = false;
    _dart.close();
    _native.close();
    _mark(false);
  }

  @override
  void sendEvent(Map<String, dynamic> event) {
    // 原生通道没连上时别硬塞给它，那会静默丢包（通话信令丢了就是接不通）。
    // 改走 Dart 直连，那边有离线队列，连上后自动补发。
    if (_usingDart) {
      _dart.sendEvent(event);
    } else if (_native.connected) {
      _native.sendEvent(event);
    } else {
      // 原生没连上：立刻拉起 Dart 直连，别让信令干等 8 秒的兜底。
      // 消息会先排进 Dart 的离线队列，连上就自动补发。
      if (!_dart.connected) _dart.connect();
      _dart.sendEvent(event);
    }
  }

  @override
  void sendRead(int chatId, int messageId) {
    if (_usingDart) {
      _dart.sendRead(chatId, messageId);
    } else {
      _native.sendRead(chatId, messageId);
    }
  }

  @override
  void sendTyping(int chatId) {
    if (_usingDart) {
      _dart.sendTyping(chatId);
    } else {
      _native.sendTyping(chatId);
    }
  }
}

/// Android：连接由原生前台服务持有，这里只负责转发。
/// 好处是整个进程只有一条连接，不会出现重复推送。
class NativeTransport implements RealtimeTransport {
  final String Function() baseUrl;
  final String? Function() token;
  final int? Function() userId;

  NativeTransport({
    required this.baseUrl,
    required this.token,
    required this.userId,
  });

  StreamSubscription? _sub;
  bool _connected = false;

  @override
  void Function(Map<String, dynamic> event)? onEvent;

  @override
  void Function(bool connected)? onConnectionChange;

  @override
  bool get connected => _connected;

  void _setConnected(bool v) {
    if (_connected == v) return;
    _connected = v;
    onConnectionChange?.call(v);
  }

  @override
  void connect() {
    _sub ??= NativeBridge.events.listen(
      (ev) {
        final type = ev['type'] as String?;
        switch (type) {
          case '_connected':
            _setConnected(true);
            break;
          case '_disconnected':
            _setConnected(false);
            break;
          case 'call_action':
            onEvent?.call({
              'type': 'call_action',
              'data': {
                'action': ev['action'] ?? '',
                'call_id': ev['call_id'] ?? '',
                'from': ev['from'] ?? 0,
                'from_name': ev['from_name'] ?? '',
              },
            });
            break;
          case 'open_chat':
            final chatId = (ev['chat_id'] as num?)?.toInt() ?? 0;
            if (chatId > 0) {
              onEvent?.call({
                'type': 'open_chat',
                'data': {'chat_id': chatId},
              });
            }
            break;
          default:
            final raw = ev['raw'];
            if (raw is String) {
              try {
                final decoded = jsonDecode(raw);
                if (decoded is Map<String, dynamic>) {
                  onEvent?.call(decoded);
                }
              } catch (_) {}
            }
        }
      },
      onError: (_) => _setConnected(false),
    );

    final b = baseUrl();
    final t = token();
    final u = userId();
    if (b.isNotEmpty && t != null && t.isNotEmpty && u != null) {
      NativeBridge.startService(baseUrl: b, token: t, userId: u).then((ok) async {
        if (!ok) {
          _setConnected(false);
          return;
        }
        // 服务可能早就连好了，事件在我们订阅之前就发过，主动问一次
        final c = await NativeBridge.isConnected();
        if (c) _setConnected(true);
      });
    }
  }

  @override
  void close() {
    _sub?.cancel();
    _sub = null;
    _setConnected(false);
    NativeBridge.stopService();
  }

  @override
  void sendRead(int chatId, int messageId) {
    // 已读回执由原生连接负责，这里通过服务转发
    NativeBridge.sendCommand({
      'type': 'read',
      'data': {'chat_id': chatId, 'message_id': messageId},
    });
  }

  @override
  void sendTyping(int chatId) {
    NativeBridge.sendCommand({
      'type': 'typing',
      'data': {'chat_id': chatId},
    });
  }

  @override
  void sendEvent(Map<String, dynamic> event) => NativeBridge.sendCommand(event);
}

/// 按平台挑选实现
RealtimeTransport createTransport({
  required String Function() baseUrl,
  required String Function() wsUrl,
  required String? Function() token,
  required int? Function() userId,
}) {
  if (NativeBridge.supported) {
    return HybridTransport(
      native: NativeTransport(baseUrl: baseUrl, token: token, userId: userId),
      dart: DartTransport(RealtimeClient(wsUrl)),
    );
  }
  return DartTransport(RealtimeClient(wsUrl));
}