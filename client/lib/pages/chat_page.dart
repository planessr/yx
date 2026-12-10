import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../utils/time_text.dart';
import '../widgets/user_avatar.dart';

class ChatPage extends StatefulWidget {
  final AppState app;
  final Chat chat;
  const ChatPage({super.key, required this.app, required this.chat});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Timer? _typingTimer;
  bool _typingSent = false;
  int _lastCount = 0;

  @override
  void initState() {
    super.initState();
    widget.app.openChat(widget.chat.id);
    widget.app.addListener(_onApp);
  }

  @override
  void dispose() {
    widget.app.removeListener(_onApp);
    widget.app.closeChat();
    _typingTimer?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onApp() {
    if (!mounted) return;
    final list = widget.app.messages[widget.chat.id] ?? [];
    if (list.length != _lastCount) {
      final grew = list.length > _lastCount;
      _lastCount = list.length;
      if (grew) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
      }
    }
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _onInputChanged(String v) {
    if (v.trim().isEmpty) return;
    if (!_typingSent) {
      widget.app.sendTyping(widget.chat.id);
      _typingSent = true;
    }
    _typingTimer?.cancel();
    _typingTimer = Timer(const Duration(seconds: 2), () {
      _typingSent = false;
    });
  }

  void _send() {
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _input.clear();
    _typingSent = false;
    widget.app.sendText(widget.chat.id, text).then((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    });
  }

  Chat get _chat {
    for (final c in widget.app.chats) {
      if (c.id == widget.chat.id) return c;
    }
    return widget.chat;
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        final chat = _chat;
        final list = app.messages[chat.id] ?? [];
        final peer = chat.peer;
        final typing = app.isPeerTyping(chat.id);

        return Scaffold(
          backgroundColor: kChatBg,
          appBar: AppBar(
            titleSpacing: 0,
            title: Row(
              children: [
                UserAvatar(
                  name: chat.title,
                  id: peer?.id ?? chat.id,
                  size: 38,
                  online: peer?.online ?? false,
                  showOnlineDot: true,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        chat.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        typing
                            ? '正在输入…'
                            : lastSeenText(peer?.lastSeen ?? 0, peer?.online ?? false),
                        style: TextStyle(
                          fontSize: 12,
                          color: typing ? kBrand : const Color(0xFF8A939F),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.more_vert_rounded),
                onPressed: () => _showChatInfo(chat),
              ),
            ],
          ),
          body: Column(
            children: [
              if (!app.realtimeConnected)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFFF3CD),
                  padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 12),
                  child: const Text(
                    '正在连接服务器…消息会在恢复后自动同步',
                    style: TextStyle(fontSize: 12, color: Color(0xFF8A6D3B)),
                  ),
                ),
              Expanded(
                child: list.isEmpty
                    ? _emptyState(chat)
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
                        itemCount: list.length + 1,
                        itemBuilder: (context, i) {
                          if (i == 0) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Center(
                                child: Text(
                                  chat.peer == null ? '' : '与 ${chat.title} 的对话',
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF9AA3AF)),
                                ),
                              ),
                            );
                          }
                          final m = list[i - 1];
                          final prev = i >= 2 ? list[i - 2] : null;
                          final showDay = needDayDivider(prev?.createdAt ?? 0, m.createdAt);
                          return Column(
                            children: [
                              if (showDay) _dayDivider(m.createdAt),
                              _bubble(m, chat),
                            ],
                          );
                        },
                      ),
              ),
              _composer(),
            ],
          ),
        );
      },
    );
  }

  Widget _emptyState(Chat chat) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          UserAvatar(name: chat.title, id: chat.peer?.id ?? chat.id, size: 80),
          const SizedBox(height: 14),
          Text(chat.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          const Text('还没有消息，发一句试试', style: TextStyle(fontSize: 13, color: Color(0xFF8A939F))),
        ],
      ),
    );
  }

  Widget _dayDivider(int ms) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(dayLabel(ms), style: const TextStyle(fontSize: 11, color: Color(0xFF6B7280))),
        ),
      ),
    );
  }

  Widget _bubble(Message m, Chat chat) {
    final mine = m.senderId == widget.app.me?.id;
    final peerRead = widget.app.peerLastRead[chat.id] ?? 0;
    final read = mine && m.id != 0 && m.id <= peerRead;

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        child: Container(
          margin: EdgeInsets.only(
            left: mine ? 24 : 0,
            right: mine ? 0 : 24,
            bottom: 6,
          ),
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
          decoration: BoxDecoration(
            color: mine ? kBrand : Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(mine ? 16 : 4),
              bottomRight: Radius.circular(mine ? 4 : 16),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 3,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                m.text,
                style: TextStyle(
                  fontSize: 15.5,
                  height: 1.35,
                  color: mine ? Colors.white : const Color(0xFF14181F),
                ),
              ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    bubbleTime(m.createdAt),
                    style: TextStyle(
                      fontSize: 10.5,
                      color: mine ? Colors.white.withValues(alpha: 0.8) : const Color(0xFF9AA3AF),
                    ),
                  ),
                  if (mine) ...[
                    const SizedBox(width: 4),
                    _statusIcon(m, read),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusIcon(Message m, bool read) {
    if (m.status == MsgStatus.sending) {
      return SizedBox(
        width: 11,
        height: 11,
        child: CircularProgressIndicator(
          strokeWidth: 1.4,
          color: Colors.white.withValues(alpha: 0.8),
        ),
      );
    }
    if (m.status == MsgStatus.failed) {
      return const Icon(Icons.error_outline, size: 13, color: Color(0xFFFFD1D1));
    }
    return Icon(
      read ? Icons.done_all_rounded : Icons.done_rounded,
      size: 13,
      color: read ? const Color(0xFFB9F0FF) : Colors.white.withValues(alpha: 0.8),
    );
  }

  Widget _composer() {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0xFFE8EBEF), width: 0.7)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Container(
                constraints: const BoxConstraints(minHeight: 42),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F7),
                  borderRadius: BorderRadius.circular(21),
                ),
                child: TextField(
                  controller: _input,
                  minLines: 1,
                  maxLines: 5,
                  textAlignVertical: TextAlignVertical.center,
                  textInputAction: TextInputAction.send,
                  onChanged: _onInputChanged,
                  onSubmitted: (_) => _send(),
                  style: const TextStyle(fontSize: 15),
                  decoration: const InputDecoration(
                    hintText: '发消息…',
                    hintStyle: TextStyle(color: Color(0xFF9AA3AF), fontSize: 15),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _input,
              builder: (context, value, _) {
                final has = value.text.trim().isNotEmpty;
                return GestureDetector(
                  onTap: has ? _send : null,
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: has ? kBrand : const Color(0xFFDDE3EA),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.send_rounded, color: Colors.white, size: 20),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showChatInfo(Chat chat) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(name: chat.title, id: chat.peer?.id ?? 0, size: 72),
            const SizedBox(height: 12),
            Text(chat.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(
              '@${chat.peer?.username ?? ''}',
              style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
            ),
            const SizedBox(height: 8),
            Text(
              lastSeenText(chat.peer?.lastSeen ?? 0, chat.peer?.online ?? false),
              style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
            ),
            const SizedBox(height: 20),
            const Text(
              '当前版本支持文本消息，图片、文件、语音在下一阶段接入',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Color(0xFFB0B7C3)),
            ),
          ],
        ),
      ),
    );
  }
}