import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/status.dart' as ws_status;

/// WebSocket 实时通道：断线自动重连 + 心跳保活
class RealtimeClient {
  final String Function() urlBuilder;

  RealtimeClient(this.urlBuilder);

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _heartbeat;
  Timer? _reconnectTimer;

  bool _closed = false;
  bool _connected = false;
  int _retry = 0;

  void Function(Map<String, dynamic> event)? onEvent;
  void Function(bool connected)? onConnectionChange;

  bool get connected => _connected;

  void connect() {
    _closed = false;
    _open();
  }

  void _open() {
    if (_closed) return;
    try {
      final ch = WebSocketChannel.connect(Uri.parse(urlBuilder()));
      _channel = ch;
      _sub = ch.stream.listen(
        _onData,
        onDone: _onDisconnect,
        onError: (_) => _onDisconnect(),
        cancelOnError: true,
      );
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(const Duration(seconds: 25), (_) {
        try {
          ch.sink.add(jsonEncode({'type': 'ping'}));
        } catch (_) {}
      });
      _retry = 0;
      _markConnected(true);
    } catch (_) {
      _onDisconnect();
    }
  }

  void _onData(dynamic raw) {
    try {
      final ev = jsonDecode(raw as String) as Map<String, dynamic>;
      if (ev['type'] == 'ready') {
        _markConnected(true);
      }
      onEvent?.call(ev);
    } catch (_) {}
  }

  void _onDisconnect() {
    _markConnected(false);
    _heartbeat?.cancel();
    _sub?.cancel();
    _sub = null;
    _channel = null;
    if (_closed) return;
    _retry = (_retry + 1).clamp(1, 10);
    final delay = Duration(seconds: [1, 2, 3, 5, 8, 13, 20, 30][_retry.clamp(1, 8) - 1]);
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, _open);
  }

  void _markConnected(bool v) {
    if (_connected == v) return;
    _connected = v;
    onConnectionChange?.call(v);
  }

  void send(Map<String, dynamic> event) {
    try {
      _channel?.sink.add(jsonEncode(event));
    } catch (_) {}
  }

  void sendTyping(int chatId) => send({
        'type': 'typing',
        'data': {'chat_id': chatId},
      });

  void sendRead(int chatId, int messageId) => send({
        'type': 'read',
        'data': {'chat_id': chatId, 'message_id': messageId},
      });

  void close() {
    _closed = true;
    _heartbeat?.cancel();
    _reconnectTimer?.cancel();
    _sub?.cancel();
    try {
      _channel?.sink.close(ws_status.normalClosure);
    } catch (_) {}
    _channel = null;
    _markConnected(false);
  }
}