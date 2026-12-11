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
    return NativeTransport(baseUrl: baseUrl, token: token, userId: userId);
  }
  return DartTransport(RealtimeClient(wsUrl));
}