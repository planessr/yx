import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../utils/time_text.dart';
import '../widgets/user_avatar.dart';
import 'image_viewer_page.dart';
import 'video_player_page.dart';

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

  /// 是否贴着底部。用户往上翻就先别拽他
  bool _pinned = true;

  @override
  void initState() {
    super.initState();
    _lastCount = (widget.app.messages[widget.chat.id] ?? []).length;
    widget.app.openChat(widget.chat.id);
    widget.app.addListener(_onApp);
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final gap = _scroll.position.maxScrollExtent - _scroll.offset;
      _pinned = gap < 80;
    });
    // 图片、视频慢慢把高度撑开，前几秒反复贴一次底
    for (final ms in [0, 40, 120, 260, 520, 900, 1500, 2300]) {
      Future.delayed(Duration(milliseconds: ms), () {
        if (mounted && _pinned) _jumpBottom();
      });
    }
  }

  void _jumpBottom() {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if ((max - _scroll.offset).abs() < 2) return;
    _scroll.jumpTo(max);
  }

  // 语音消息
  final AudioPlayer _player = AudioPlayer();
  AudioRecorder? _recorder;
  bool _recording = false;
  int _recSecs = 0;
  Timer? _recTimer;
  int? _playingId;
  final Set<int> _downloadingAudio = {};

  @override
  void dispose() {
    widget.app.removeListener(_onApp);
    widget.app.closeChat();
    _typingTimer?.cancel();
    _recTimer?.cancel();
    _recorder?.dispose();
    _player.dispose();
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
      if (grew && _pinned) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _jumpBottom();
          // 图还没解码完，晚一点再贴一次
          Future.delayed(const Duration(milliseconds: 240), () {
            if (mounted && _pinned) _jumpBottom();
          });
        });
      }
    }
  }

  void _scrollToBottom() {
    if (!_scroll.hasClients) return;
    _pinned = true;
    final max = _scroll.position.maxScrollExtent;
    _scroll.animateTo(
      max,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    Future.delayed(const Duration(milliseconds: 240), () {
      if (mounted && _pinned) _jumpBottom();
    });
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
          backgroundColor: Yx.dark(context) ? const Color(0xFF0B1119) : kChatBg,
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
                  avatar: peer?.avatar ?? '',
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
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        typing
                            ? '正在输入…'
                            : lastSeenText(
                                peer?.lastSeen ?? 0,
                                peer?.online ?? false,
                              ),
                        style: TextStyle(
                          fontSize: 12,
                          color: typing
                              ? Yx.accent(context)
                              : const Color(0xFF8A939F),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.call_rounded),
                tooltip: '语音通话',
                onPressed: () => _startVoiceCall(chat),
              ),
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
                  color: Yx.dark(context)
                      ? kBrand.withValues(alpha: 0.12)
                      : const Color(0xFFEFF7D9),
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 14,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.cloud_sync_rounded,
                        size: 13,
                        color: Yx.accent(context),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '正在连接，消息恢复后自动补齐',
                        style: TextStyle(
                          fontSize: 12,
                          color: Yx.accent(context),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: list.isEmpty
                    ? _emptyState(chat)
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.symmetric(
                          vertical: 14,
                          horizontal: 12,
                        ),
                        itemCount: list.length + 1,
                        itemBuilder: (context, i) {
                          if (i == 0) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Center(
                                child: Text(
                                  chat.peer == null
                                      ? ''
                                      : '与 ${chat.title} 的对话',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF9AA3AF),
                                  ),
                                ),
                              ),
                            );
                          }
                          final m = list[i - 1];
                          final prev = i >= 2 ? list[i - 2] : null;
                          final showDay = needDayDivider(
                            prev?.createdAt ?? 0,
                            m.createdAt,
                          );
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
          UserAvatar(
            name: chat.title,
            id: chat.peer?.id ?? chat.id,
            size: 80,
            avatar: chat.peer?.avatar ?? '',
          ),
          const SizedBox(height: 14),
          Text(
            chat.title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          const Text(
            '还没有消息，发一句试试',
            style: TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
          ),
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
          child: Text(
            dayLabel(ms),
            style: const TextStyle(fontSize: 11, color: Color(0xFF6B7280)),
          ),
        ),
      ),
    );
  }

  Widget _bubble(Message m, Chat chat) {
    final mine = m.senderId == widget.app.me?.id;
    final peerRead = widget.app.peerLastRead[chat.id] ?? 0;
    final read = mine && m.id != 0 && m.id <= peerRead;
    final isMedia = m.type == 'image' || m.type == 'video';
    final isVoice = m.type == 'audio';

    final peer = chat.peer;
    final avatarSize = 30.0;
    final avatar = mine
        ? UserAvatar(
            name: widget.app.me?.nickname ?? '我',
            id: widget.app.me?.id ?? 0,
            size: avatarSize,
            avatar: widget.app.me?.avatar ?? '',
          )
        : UserAvatar(
            name: peer?.nickname ?? chat.title,
            id: peer?.id ?? chat.id,
            size: avatarSize,
            avatar: peer?.avatar ?? '',
          );

    return Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (!mine) ...[avatar, const SizedBox(width: 6)],
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.70,
            ),
            child: GestureDetector(
              onLongPress: () => _showMessageMenu(m),
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: isMedia
                    ? const EdgeInsets.all(4)
                    : isVoice
                    ? const EdgeInsets.fromLTRB(10, 8, 10, 6)
                    : const EdgeInsets.fromLTRB(12, 8, 10, 6),
                decoration: BoxDecoration(
                  color: mine ? Yx.bubbleIn(context) : kBrand,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(mine ? 18 : 5),
                    bottomRight: Radius.circular(mine ? 5 : 18),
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
                    if (isMedia)
                      _mediaContent(m, mine)
                    else if (isVoice)
                      _voiceContent(m, mine)
                    else
                      Text(
                        m.text,
                        style: TextStyle(
                          fontSize: 15.5,
                          height: 1.35,
                          color: mine ? Yx.fg(context) : kBrandInk,
                        ),
                      ),
                    Padding(
                      padding: isMedia
                          ? const EdgeInsets.fromLTRB(6, 2, 6, 2)
                          : EdgeInsets.zero,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            m.editedAt > 0
                                ? '${bubbleTime(m.createdAt)} · 已编辑'
                                : bubbleTime(m.createdAt),
                            style: TextStyle(
                              fontSize: 10.5,
                              color: mine
                                  ? const Color(0xFF9AA3AF)
                                  : kBrandInk.withValues(alpha: 0.62),
                            ),
                          ),
                          if (mine) ...[
                            const SizedBox(width: 4),
                            _statusIcon(m, read),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (mine) ...[const SizedBox(width: 6), avatar],
      ],
    );
  }

  Widget _voiceContent(Message m, bool mine) {
    final secs = (m.media?.duration ?? 0).clamp(1, 60);
    final playing = _playingId == m.media?.id;
    final loading = _downloadingAudio.contains(m.media?.id);
    final sending = m.status == MsgStatus.sending;
    final width = 70.0 + secs * 2.4;
    final fg = mine ? Yx.fg(context) : kBrandInk;

    return GestureDetector(
      onTap: sending ? null : () => _playAudio(m),
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: width.clamp(90.0, 210.0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading)
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: mine ? kBrand : kBrandInk.withValues(alpha: 0.75),
                ),
              )
            else
              Icon(
                playing
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_fill_rounded,
                size: 26,
                color: mine ? kBrand : kBrandInk,
              ),
            const SizedBox(width: 6),
            Expanded(
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: mine
                      ? kBrandInk.withValues(alpha: 0.35)
                      : const Color(0xFF6B7280).withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              sending ? '发送中' : '$secs"',
              style: TextStyle(
                fontSize: 12,
                color: mine
                    ? const Color(0xFF8A939F)
                    : kBrandInk.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mediaContent(Message m, bool mine) {
    final sending = m.status == MsgStatus.sending;
    final progress = widget.app.uploadProgress[m.clientMsgId];
    final local = widget.app.mediaPathOf(m.media);
    final gone = widget.app.mediaGone(m.media);

    // 本地没有就顺手拉一份，服务端那边随时可能清掉
    if (!sending && local == null && !gone) {
      widget.app.ensureMedia(m);
    }

    if (m.type == 'image') {
      Widget img;
      if (sending && m.localPath != null) {
        // 自己刚选的图，先用本地文件顶着
        img = Image.file(
          File(m.localPath!),
          width: 200,
          height: 200,
          fit: BoxFit.cover,
          errorBuilder: (c, e, s) => _mediaPlaceholder(),
        );
      } else if (local != null) {
        img = Image.file(
          File(local),
          width: 200,
          height: 200,
          fit: BoxFit.cover,
          errorBuilder: (c, e, s) => _mediaPlaceholder(),
        );
      } else if (gone) {
        img = _mediaGoneBox();
      } else {
        img = _mediaLoadingBox();
      }

      return GestureDetector(
        onTap: () {
          if (local == null) return;
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) =>
                  ImageViewerPage(filePath: local, heroTag: 'img_${m.id}'),
            ),
          );
        },
        onLongPress: () => _showMessageMenu(m),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.center,
            children: [
              img,
              if (sending) _uploadOverlay(progress),
              if (m.status == MsgStatus.failed)
                Container(
                  width: 200,
                  height: 200,
                  color: Colors.black.withValues(alpha: 0.45),
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.refresh_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                      SizedBox(height: 4),
                      Text(
                        '发送失败',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }

    // 文件
    if (m.type == 'file') {
      final name = (m.media?.name.isNotEmpty ?? false) ? m.media!.name : '文件';
      final size = m.media?.size ?? 0;
      Future<void> save() async {
        if (local == null) {
          widget.app.ensureMedia(m);
          _toast('正在下载，稍等一下');
          return;
        }
        final ok = await NativeBridge.saveToDownloads(local, name);
        _toast(ok ? '已保存到下载目录' : '保存失败');
      }

      return GestureDetector(
        onTap: save,
        onLongPress: () => _showMessageMenu(m),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: mine
                ? (Yx.dark(context)
                      ? const Color(0xFF2B3A20)
                      : const Color(0xFFDCF3B0))
                : Yx.bubbleIn(context),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.insert_drive_file_rounded,
                size: 32,
                color: Color(0xFF7C5CFF),
              ),
              const SizedBox(width: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 190),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      size > 0 ? _sizeText(size) : '点击下载',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF8A939F),
                      ),
                    ),
                  ],
                ),
              ),
              if (sending) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: progress,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // 视频
    final dur = m.media?.duration ?? 0;
    return GestureDetector(
      onTap: () {
        if (local == null) return;
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => VideoPlayerPage(filePath: local)),
        );
      },
      onLongPress: () => _showMessageMenu(m),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 200,
          height: 150,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF243447), Color(0xFF101A26)],
                  ),
                ),
              ),
              if (!sending && local != null)
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.9),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    size: 30,
                    color: Color(0xFF14181F),
                  ),
                ),
              if (!sending && local == null && !gone)
                const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white70,
                  ),
                ),
              if (gone)
                const Text(
                  '文件已过期',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              if (dur > 0)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${(dur ~/ 60).toString().padLeft(2, '0')}:${(dur % 60).toString().padLeft(2, '0')}',
                      style: const TextStyle(color: Colors.white, fontSize: 11),
                    ),
                  ),
                ),
              if (sending) _uploadOverlay(progress),
              if (m.status == MsgStatus.failed)
                Container(
                  color: Colors.black.withValues(alpha: 0.45),
                  child: const Center(
                    child: Text(
                      '发送失败',
                      style: TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mediaPlaceholder() {
    return Container(
      width: 200,
      height: 200,
      color: const Color(0xFFE5E9F0),
      child: const Icon(
        Icons.image_rounded,
        color: Color(0xFF9AA3AF),
        size: 40,
      ),
    );
  }

  Widget _mediaLoadingBox() {
    return Container(
      width: 200,
      height: 200,
      color: const Color(0xFFE5E9F0),
      child: const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }

  Widget _mediaGoneBox() {
    return Container(
      width: 200,
      height: 200,
      color: const Color(0xFFE5E9F0),
      child: const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.timer_off_rounded, color: Color(0xFF9AA3AF), size: 32),
          SizedBox(height: 6),
          Text(
            '文件已过期',
            style: TextStyle(fontSize: 12, color: Color(0xFF9AA3AF)),
          ),
        ],
      ),
    );
  }

  Widget _uploadOverlay(double? progress) {
    return Container(
      color: Colors.black.withValues(alpha: 0.35),
      alignment: Alignment.center,
      child: SizedBox(
        width: 34,
        height: 34,
        child: CircularProgressIndicator(
          strokeWidth: 2.6,
          color: Colors.white,
          value: (progress != null && progress > 0) ? progress : null,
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
          color: const Color(0xFF8A939F),
        ),
      );
    }
    if (m.status == MsgStatus.failed) {
      return const Icon(
        Icons.error_outline,
        size: 13,
        color: Color(0xFFFFD1D1),
      );
    }
    return Icon(
      read ? Icons.done_all_rounded : Icons.done_rounded,
      size: 13,
      color: read ? kBrand : const Color(0xFF8A939F).withValues(alpha: 0.8),
    );
  }

  Widget _composer() {
    return Container(
      decoration: BoxDecoration(
        color: Yx.card(context),
        border: Border(top: BorderSide(color: Yx.line(context), width: 0.7)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            GestureDetector(
              onTap: _showAttachSheet,
              child: Container(
                width: 42,
                height: 42,
                margin: const EdgeInsets.only(right: 6),
                decoration: BoxDecoration(
                  color: Yx.chip(context),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.add_rounded,
                  color: Yx.dim(context),
                  size: 24,
                ),
              ),
            ),
            if (_recording)
              Expanded(
                child: Container(
                  height: 42,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEFEF),
                    borderRadius: BorderRadius.circular(22),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: const BoxDecoration(
                          color: Color(0xFFF04438),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '录音中 ${_recSecs}s / 60s',
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFFB42318),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _stopRecord(send: false),
                        child: const Text(
                          '取消',
                          style: TextStyle(color: Color(0xFF8A939F)),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(minHeight: 42),
                  decoration: BoxDecoration(
                    color: Yx.chip(context),
                    borderRadius: BorderRadius.circular(22),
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
                      hintStyle: TextStyle(
                        color: Color(0xFF9AA3AF),
                        fontSize: 15,
                      ),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 8),
            if (_recording)
              GestureDetector(
                onTap: () => _stopRecord(send: true),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: const BoxDecoration(
                    color: kBrand,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.send_rounded,
                    color: kBrandInk,
                    size: 20,
                  ),
                ),
              )
            else
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, value, _) {
                  final has = value.text.trim().isNotEmpty;
                  return GestureDetector(
                    onTap: has ? _send : _startRecord,
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: has ? kBrand : const Color(0xFFDDE3EA),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        has ? Icons.send_rounded : Icons.mic_rounded,
                        color: has ? kBrandInk : const Color(0xFF6B7280),
                        size: 20,
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  // ---------------- 语音 ----------------

  Future<void> _startRecord() async {
    if (_recording) return;
    final rec = AudioRecorder();
    try {
      if (!await rec.hasPermission()) {
        _toast('要发语音得先允许麦克风');
        await rec.dispose();
        return;
      }
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/yx_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await rec.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          sampleRate: 44100,
        ),
        path: path,
      );
      _recorder = rec;
      if (!mounted) return;
      setState(() {
        _recording = true;
        _recSecs = 0;
      });
      _recTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        setState(() => _recSecs++);
        if (_recSecs >= 60) _stopRecord(send: true);
      });
    } catch (e) {
      await rec.dispose();
      _toast('录音开不起来，检查一下麦克风权限');
    }
  }

  Future<void> _stopRecord({required bool send}) async {
    _recTimer?.cancel();
    _recTimer = null;
    final rec = _recorder;
    _recorder = null;
    String? path;
    try {
      path = await rec?.stop();
    } catch (_) {}
    try {
      await rec?.dispose();
    } catch (_) {}
    final secs = _recSecs < 1 ? 1 : _recSecs;
    if (mounted) {
      setState(() {
        _recording = false;
        _recSecs = 0;
      });
    }
    if (!send || path == null) return;
    final f = File(path);
    if (!await f.exists() || await f.length() < 600) {
      _toast('太短了，按住多说一句');
      return;
    }
    await widget.app.sendMedia(
      widget.chat.id,
      f,
      kind: 'audio',
      original: true,
      duration: secs,
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  Future<void> _playAudio(Message m) async {
    final media = m.media;
    if (media == null) return;
    if (_playingId == media.id) {
      await _player.pause();
      if (mounted) setState(() => _playingId = null);
      return;
    }
    var path = widget.app.mediaPathOf(media);
    if (path == null) {
      if (mounted) setState(() => _downloadingAudio.add(media.id));
      widget.app.ensureMedia(m);
      for (var i = 0; i < 60 && path == null; i++) {
        await Future.delayed(const Duration(milliseconds: 300));
        if (!mounted) return;
        path = widget.app.mediaPathOf(media);
      }
      if (mounted) setState(() => _downloadingAudio.remove(media.id));
      if (!mounted) return;
      if (path == null) {
        _toast('这条语音下不下来，检查下网络');
        return;
      }
    }
    await _startPlay(media.id, path);
  }

  Future<void> _startPlay(int mediaId, String path) async {
    try {
      await _player.setFilePath(path);
      if (!mounted) return;
      setState(() => _playingId = mediaId);
      _player.play();
      _player.playerStateStream
          .firstWhere((st) => st.processingState == ProcessingState.completed)
          .then((_) {
            if (mounted) setState(() => _playingId = null);
          })
          .catchError((_) {});
    } catch (_) {
      if (mounted) setState(() => _playingId = null);
      _toast('这条语音放不出来');
    }
  }

  // ---------------- 长按消息 ----------------

  void _showMessageMenu(Message m) {
    if (m.id == 0) {
      _toast('还在发送中');
      return;
    }
    final mine = m.senderId == widget.app.me?.id;
    final canEdit = mine && m.type == 'text';
    final isMedia =
        m.type == 'image' ||
        m.type == 'video' ||
        m.type == 'file' ||
        m.type == 'audio';
    final toGallery = m.type == 'image' || m.type == 'video';

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 20),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.type == 'text')
                ListTile(
                  leading: const Icon(Icons.copy_rounded, size: 21),
                  title: const Text('复制', style: TextStyle(fontSize: 15)),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: m.text));
                    Navigator.pop(ctx);
                    _toast('已复制');
                  },
                ),
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit_outlined, size: 21),
                  title: const Text('编辑', style: TextStyle(fontSize: 15)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _editMessage(m);
                  },
                ),
              if (isMedia && mine)
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded, size: 21),
                  title: Text(
                    m.type == 'image'
                        ? '更换图片'
                        : m.type == 'video'
                        ? '更换视频'
                        : '更换文件',
                    style: const TextStyle(fontSize: 15),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _replaceMedia(m);
                  },
                ),
              if (isMedia)
                ListTile(
                  leading: const Icon(Icons.download_rounded, size: 21),
                  title: Text(
                    toGallery ? '保存到相册' : '保存到手机',
                    style: const TextStyle(fontSize: 15),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await _saveMedia(m);
                  },
                ),
              if (mine)
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    size: 21,
                    color: Color(0xFFE53935),
                  ),
                  title: const Text(
                    '删除',
                    style: TextStyle(fontSize: 15, color: Color(0xFFE53935)),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _deleteMessage(m);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 长按自己的媒体消息 → 换一个文件上去，位置和信息都不变
  Future<void> _replaceMedia(Message m) async {
    File? picked;
    String name = '';
    try {
      if (m.type == 'image') {
        final x = await ImagePicker().pickImage(source: ImageSource.gallery);
        if (x != null) picked = File(x.path);
      } else if (m.type == 'video') {
        final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
        if (x != null) picked = File(x.path);
      } else {
        final r = await FilePicker.pickFile();
        final path = r?.path;
        if (path != null) {
          picked = File(path);
          name = r!.name;
        }
      }
    } catch (e) {
      _toast('选文件失败：$e');
      return;
    }
    if (picked == null || !mounted) return;

    _showBusy('正在更换…');
    bool ok;
    try {
      ok = await widget.app.replaceMedia(
        widget.chat.id,
        m,
        picked,
        kind: m.type,
        name: name,
      );
    } finally {
      _hideBusy();
    }
    if (!mounted) return;
    _toast(ok ? '已更换' : '更换失败，稍后再试');
  }

  Future<void> _editMessage(Message m) async {
    final c = TextEditingController(text: m.text);
    c.selection = TextSelection.collapsed(offset: c.text.length);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑消息', style: TextStyle(fontSize: 17)),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLines: 5,
          minLines: 1,
          decoration: const InputDecoration(hintText: '改点什么'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: const Color(0xFF0E1621),
            ),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || text == m.text) return;
    try {
      await widget.app.editMessage(widget.chat.id, m.id, text);
    } catch (e) {
      _toast('改不了，网络可能断了');
    }
  }

  Future<void> _deleteMessage(Message m) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这条消息？', style: TextStyle(fontSize: 17)),
        content: const Text(
          '你和他那边都会消失，删了就找不回来了。',
          style: TextStyle(fontSize: 14, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE53935),
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await widget.app.deleteMessage(widget.chat.id, m.id);
    } catch (e) {
      _toast('删不掉，网络可能断了');
    }
  }

  Future<void> _saveMedia(Message m) async {
    var local = widget.app.mediaPathOf(m.media);
    if (local == null) {
      widget.app.ensureMedia(m);
      _toast('正在下载，稍等一下再长按');
      return;
    }
    if (m.type == 'image') {
      final ok = await _saveImageToGallery(local);
      _toast(ok ? '已保存到相册' : '保存失败，检查相册权限');
    } else if (m.type == 'video') {
      final ok = await _saveVideoToGallery(local);
      _toast(ok ? '已保存到相册' : '保存失败，检查相册权限');
    } else if (m.type == 'audio') {
      final secs = m.media?.duration ?? 0;
      final ok = await NativeBridge.saveToDownloads(
        local,
        '语音_${DateTime.now().millisecondsSinceEpoch}_${secs}s.m4a',
      );
      _toast(ok ? '已保存到下载目录' : '保存失败');
    } else {
      final name = (m.media?.name.isNotEmpty ?? false) ? m.media!.name : '文件';
      final ok = await NativeBridge.saveToDownloads(local, name);
      _toast(ok ? '已保存到下载目录' : '保存失败');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  bool _busyOpen = false;

  void _showBusy(String msg) {
    if (!mounted || _busyOpen) return;
    _busyOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: Yx.card(context),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: kBrandDeep,
                  ),
                ),
                const SizedBox(width: 14),
                Text(msg, style: const TextStyle(fontSize: 14.5)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _hideBusy() {
    if (!_busyOpen) return;
    _busyOpen = false;
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
  }

  void _showAttachSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Yx.card(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '发送内容',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _attachItem(
                      Icons.camera_alt_rounded,
                      '拍摄',
                      const Color(0xFF6FBF3C),
                      () {
                        Navigator.pop(ctx);
                        _shootPhoto();
                      },
                      onLongPress: () {
                        Navigator.pop(ctx);
                        _shootVideo();
                      },
                    ),
                  ),
                  Expanded(
                    child: _attachItem(
                      Icons.videocam_rounded,
                      '录像',
                      const Color(0xFFE5533D),
                      () {
                        Navigator.pop(ctx);
                        _shootVideo();
                      },
                    ),
                  ),
                  Expanded(
                    child: _attachItem(
                      Icons.photo_library_rounded,
                      '图片',
                      const Color(0xFF4C8DFF),
                      () {
                        Navigator.pop(ctx);
                        _pickImage();
                      },
                    ),
                  ),
                  Expanded(
                    child: _attachItem(
                      Icons.video_library_rounded,
                      '视频',
                      const Color(0xFFFF8A4C),
                      () {
                        Navigator.pop(ctx);
                        _pickVideo();
                      },
                    ),
                  ),
                  Expanded(
                    child: _attachItem(
                      Icons.insert_drive_file_rounded,
                      '文件',
                      const Color(0xFF7C5CFF),
                      () {
                        Navigator.pop(ctx);
                        _pickFile();
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _attachItem(
    IconData icon,
    String label,
    Color color,
    VoidCallback onTap, {
    VoidCallback? onLongPress,
  }) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: double.infinity,
        child: Column(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: color, size: 26),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: const TextStyle(fontSize: 12, color: Color(0xFF4B5563)),
            ),
          ],
        ),
      ),
    );
  }

  /// 点一下：调系统相机拍照
  Future<void> _shootPhoto() async {
    XFile? x;
    try {
      x = await ImagePicker().pickImage(source: ImageSource.camera);
    } catch (e) {
      _toast('相机打不开：$e');
      return;
    }
    if (x == null || !mounted) return;
    await _sendPickedImage(File(x.path));
  }

  /// 长按：调系统相机录像，最多 30 秒
  Future<void> _shootVideo() async {
    XFile? x;
    try {
      x = await ImagePicker().pickVideo(
        source: ImageSource.camera,
        maxDuration: const Duration(seconds: 30),
      );
    } catch (e) {
      _toast('录像打不开：$e（可以先用相册里的视频）');
      return;
    }
    if (x == null || !mounted) return;
    await _sendPickedVideo(File(x.path));
  }

  Future<void> _pickImage() async {
    XFile? x;
    try {
      x = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (e) {
      _toast('打开相册失败：$e');
      return;
    }
    if (x == null || !mounted) return;
    await _sendPickedImage(File(x.path));
  }

  /// 相册选的、相机拍的都走这里：一律压缩后发送
  Future<void> _sendPickedImage(File f) async {
    int size = 0;
    try {
      size = await f.length();
    } catch (_) {}
    if (size > 30 * 1024 * 1024) {
      _toast('图片不能超过 30MB');
      return;
    }

    _showBusy('正在压缩图片…');
    final packed = await widget.app.prepareImage(f);
    _hideBusy();
    if (!mounted) return;

    await widget.app.sendMedia(
      widget.chat.id,
      f,
      isVideo: false,
      original: false,
      prepared: packed,
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  Future<void> _pickVideo() async {
    XFile? x;
    try {
      x = await ImagePicker().pickVideo(source: ImageSource.gallery);
    } catch (e) {
      _toast('打开相册失败');
      return;
    }
    if (x == null || !mounted) return;
    await _sendPickedVideo(File(x.path));
  }

  /// 相册选的、相机录的都走这里，统一卡 30MB
  Future<void> _sendPickedVideo(File f) async {
    int size = 0;
    try {
      size = await f.length();
    } catch (_) {}

    // 先压再传，压完还超 30MB 才拦
    File? packed;
    if (size > 2 * 1024 * 1024) {
      _showBusy('正在压缩视频…');
      try {
        packed = await widget.app.compressVideo(f);
      } finally {
        _hideBusy();
      }
      if (!mounted) return;
      if (packed != null) {
        try {
          size = await packed.length();
        } catch (_) {}
      }
    }
    if (size > 30 * 1024 * 1024) {
      if (packed != null) {
        try {
          await packed.delete();
        } catch (_) {}
      }
      _toast('视频压缩后还是超过 30MB，拍短一点吧');
      return;
    }
    await widget.app.sendMedia(
      widget.chat.id,
      f,
      kind: 'video',
      original: true,
      prepared: packed,
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  Future<void> _pickFile() async {
    PlatformFile? picked;
    try {
      picked = await FilePicker.pickFile();
    } catch (e) {
      _toast('打开文件管理器失败');
      return;
    }
    if (picked == null) return;
    final path = picked.path;
    if (path == null) return;
    final f = File(path);
    int size = 0;
    try {
      size = await f.length();
    } catch (_) {}
    if (size > 30 * 1024 * 1024) {
      _toast('文件不能超过 30MB');
      return;
    }
    await widget.app.sendMedia(
      widget.chat.id,
      f,
      kind: 'file',
      original: true,
      displayName: picked.name,
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  Future<bool> _saveImageToGallery(String path) async {
    try {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      await Gal.putImage(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _saveVideoToGallery(String path) async {
    try {
      if (!await Gal.hasPermission()) await Gal.requestPermission();
      await Gal.putVideo(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 返回 true 表示原图，false 表示压缩，null 表示取消
  String _sizeText(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  void _startVoiceCall(Chat chat) {
    final peer = chat.peer;
    if (peer == null) {
      _toast('群聊通话还没做，先在单聊里用');
      return;
    }
    if (!widget.app.realtimeConnected) {
      _toast('还没连上服务器，稍等一下再打');
      return;
    }
    if (widget.app.call.inCall) {
      _toast('你已经在一通电话里了');
      return;
    }
    widget.app.call.start(peer.id, chat.title);
  }

  void _showChatInfo(Chat chat) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        decoration: BoxDecoration(
          color: Yx.card(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(
              name: chat.title,
              id: chat.peer?.id ?? 0,
              size: 72,
              avatar: chat.peer?.avatar ?? '',
            ),
            const SizedBox(height: 12),
            Text(
              chat.title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '@${chat.peer?.username ?? ''}',
              style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
            ),
            const SizedBox(height: 8),
            Text(
              lastSeenText(
                chat.peer?.lastSeen ?? 0,
                chat.peer?.online ?? false,
              ),
              style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
            ),
            const SizedBox(height: 20),
            const Text(
              '支持文字与图片，语音通话已可用',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Color(0xFFB0B7C3)),
            ),
          ],
        ),
      ),
    );
  }
}
