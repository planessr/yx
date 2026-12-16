import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../core/call_record.dart';
import '../core/stickers.dart';
import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/call_manager.dart' show CallState;
import '../core/theme.dart';
import '../core/yx_emoji.dart';
import '../models/models.dart';
import '../utils/time_text.dart';
import '../widgets/team_avatar.dart';
import '../widgets/user_avatar.dart';
import 'chat_history_page.dart';
import 'image_viewer_page.dart';
import 'video_player_page.dart';
import 'forward_sheet.dart';
import 'pet_page.dart';
import 'games_hub_page.dart';
import '../widgets/yx_toast.dart';
import '../widgets/frosted_action_menu.dart';
import '../widgets/quoted_bubble.dart';
import '../widgets/poke_line.dart';
import '../widgets/location_card.dart';
import '../widgets/pet_floating.dart';
import '../widgets/reaction_chips.dart';

class ChatPage extends StatefulWidget {
  final AppState app;
  final Chat chat;
  const ChatPage({super.key, required this.app, required this.chat});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

/// 临时诊断：把长按各个阶段的状态用 toast 显示出来，定位完就关
const bool _kPressDiag = false;

class _ChatPageState extends State<ChatPage> {
  final _input = YxEmojiController();

  /// 正在引用的那条消息，null 表示没引用
  Message? _quoted;

  /// 长按弹出的小菜单（浮层），同一时刻只允许一个
  OverlayEntry? _menuEntry;

  /// 每个气泡的位置登记，长按判定统一在列表层做，气泡里放什么控件都挡不住
  final Map<String, BuildContext> _bubbleAnchors = {};
  final Map<String, Message> _bubbleMsgs = {};

  /// 长按自己计时：不跟内层的手势竞技场抢，列表重建也不会把长按弄丢
  Timer? _pressTimer;
  Offset? _pressAt;
  DateTime? _pressClock;
  int _pressPointer = -1;
  bool _pressFired = false;
  bool _pointerDown = false;
  DateTime? _suppressTap;
  final _scroll = ScrollController();
  Timer? _typingTimer;
  bool _typingSent = false;
  int _lastCount = 0;

  /// 是否贴着底部。用户往上翻就先别拽他
  bool _pinned = true;

  /// 正在等缓存、准备打开的消息，避免连点两次开两个页面
  final Set<int> _opening = {};

  @override
  void initState() {
    super.initState();
    _lastCount = (widget.app.messages[widget.chat.id] ?? []).length;
    widget.app.openChat(widget.chat.id);
    _wakePet();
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

  /// 语音模式（键盘 ↔ 按住说话）
  bool _voiceMode = false;

  /// emoji 面板展开
  bool _emojiOpen = false;
  int _panelTab = 0;

  /// 按住说话的整个过程（含中途切成转文字）
  bool _holding = false;
  // 右上角那张资料卡是否展开
  bool _showInfo = false;

  /// 我有没有拉黑对方（决定按钮显示「拉黑对方」还是「解除拉黑」）
  bool _blockedByMe = false;

  /// 上滑选中的动作：'' 发送 / 'cancel' 取消 / 'text' 转文字
  String _recAction = '';
  double _recStartY = 0;
  bool _recognizing = false;
  String _spokenText = '';
  final SpeechToText _speech = SpeechToText();
  final FocusNode _focusNode = FocusNode();
  Timer? _recTimer;
  int? _playingId;
  final Set<int> _downloadingAudio = {};

  @override
  void dispose() {
    _focusNode.dispose();
    try {
      _speech.cancel();
    } catch (_) {}

    widget.app.removeListener(_onApp);
    widget.app.closeChat();
    _typingTimer?.cancel();
    _recTimer?.cancel();
    _recorder?.dispose();
    _player.dispose();
    _input.dispose();
    _scroll.dispose();
    _menuEntry?.remove();
    _menuEntry = null;
    _bubbleAnchors.clear();
    _bubbleMsgs.clear();
    super.dispose();
  }

  void _onApp() {
    if (!mounted) return;
    // 这条对话被删了（自己删或对方删），不留在一个空壳页面上
    if (widget.app.removedChatIds.contains(widget.chat.id)) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).maybePop();
      }
      return;
    }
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
    if (!_canSpeak) {
      yxToast(context, '只有管理员能发言', lift: 120);
      return;
    }
    final text = _input.text;
    if (text.trim().isEmpty) return;
    final quotedId = _quoted?.id ?? 0;
    _input.clear();
    setState(() => _quoted = null);
    _typingSent = false;
    widget.app
        .sendText(widget.chat.id, text, replyTo: quotedId)
        .then((_) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _scrollToBottom(),
          );
        })
        .catchError((e) {
          if (!mounted) return;
          // 发不出去（被拉黑、已经不是好友）：内容还回去，顺便说清原因
          _input.text = text;
          _input.selection = TextSelection.collapsed(offset: text.length);
          _toast(widget.app.errText(e));
        });
  }

  /// 「萤讯团队」公告频道：谁都能看，只有管理员能说话
  bool get _isTeam => widget.chat.type == 'broadcast';
  bool get _canSpeak => !_isTeam || (widget.app.me?.isAdmin ?? false);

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
        final pet = _isTeam ? null : app.pets[chat.id];

        return Scaffold(
          backgroundColor: Yx.dark(context) ? const Color(0xFF0B1119) : kChatBg,
          appBar: AppBar(
            titleSpacing: 0,
            title: Row(
              children: [
                if (_isTeam)
                  const TeamAvatar(size: 36)
                else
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
                        _isTeam
                            ? '公告频道'
                            : typing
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
              if (!_isTeam)
                IconButton(
                  icon: Icon(
                    _showInfo ? Icons.close_rounded : Icons.more_vert_rounded,
                  ),
                  onPressed: () {
                    final open = !_showInfo;
                    setState(() => _showInfo = open);
                    if (open) _loadRelation();
                  },
                ),
            ],
          ),
          body: Stack(
            children: [
              Column(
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
                  _petClaimBanner(chat),
                  Expanded(
                    child: Stack(
                      children: [
                        // 手指一动就取消长按计时，正常滑动翻记录不受影响
                        Listener(
                          // 手指一按下就在列表层判定按住了哪条消息
                          onPointerDown: (e) {
                            _pointerDown = true;
                            _pressDownAt(e.position);
                          },
                          onPointerMove: _pressMove,
                          onPointerUp: (_) {
                            _pointerDown = false;
                            _pressCancel();
                          },
                          onPointerCancel: (_) {
                            _pointerDown = false;
                            _pressCancel();
                          },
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
                                      // 顶部这一块顺便算「认识第 N 天」：拿会话里最早一条消息算
                                      if (list.isNotEmpty) {
                                        widget.app.noteFirstMessage(
                                          chat.id,
                                          list.first.createdAt,
                                        );
                                      }
                                      return Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 12,
                                        ),
                                        child: Column(
                                          children: [
                                            Text(
                                              chat.peer == null
                                                  ? ''
                                                  : '与 ${chat.title} 的对话',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: Color(0xFF9AA3AF),
                                              ),
                                            ),
                                            if (widget.app.chatFirstAt[chat
                                                    .id] !=
                                                0)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  top: 4,
                                                ),
                                                child: _anniversary(
                                                  widget.app.chatFirstAt[chat
                                                      .id]!,
                                                ),
                                              ),
                                          ],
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
                        // 两个人养的那只就在这儿飘着，点它进养成页
                        // 没领养的不飘，只在上面出一次领养卡
                        if (pet != null && pet.claimed)
                          Positioned.fill(
                            child: PetFloating(
                              pet: pet,
                              chatId: chat.id,
                              onTap: _openPet,
                            ),
                          ),
                      ],
                    ),
                  ),
                  _composer(),
                ],
              ),
              if (_holding) _recOverlay(),
              // 点外面收回资料卡
              if (_showInfo)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _showInfo = false),
                    child: Container(
                      color: Colors.black.withValues(alpha: 0.06),
                    ),
                  ),
                ),
              // 资料卡就从右上角三个点的位置展开、收起
              Positioned(
                top: 6,
                right: 8,
                child: IgnorePointer(
                  ignoring: !_showInfo,
                  child: AnimatedScale(
                    scale: _showInfo ? 1 : 0.15,
                    alignment: Alignment.topRight,
                    duration: const Duration(milliseconds: 190),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: _showInfo ? 1 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: _infoCard(chat),
                    ),
                  ),
                ),
              ),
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
          if (_isTeam)
            const TeamAvatar(size: 80)
          else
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
            '总有属于自己的光在等你',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              letterSpacing: 0.6,
              color: Color(0xFF8A939F),
            ),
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

  Widget _callTile(Message m) {
    final meId = widget.app.me?.id ?? 0;
    final rec = CallRecord.parse(m.text);
    final label = rec?.line(meId: meId, callerId: m.senderId) ?? '语音通话';
    final video = rec?.isVideo ?? false;
    final dim = Yx.dim(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(
                alpha: Theme.of(context).brightness == Brightness.dark
                    ? 0.28
                    : 0.055,
              ),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  video
                      ? Icons.videocam_outlined
                      : Icons.phone_in_talk_outlined,
                  size: 13,
                  color: dim,
                ),
                const SizedBox(width: 5),
                Text(label, style: TextStyle(fontSize: 11.5, color: dim)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(Message m, Chat chat) {
    if (m.type == 'call') return _callTile(m);
    if (m.type == 'sticker') return _stickerBubble(m);
    if (m.type == 'poke') return _pokeTile(m, chat);
    final mine = m.senderId == widget.app.me?.id;
    final peerRead = widget.app.peerLastRead[chat.id] ?? 0;
    final read = mine && m.id != 0 && m.id <= peerRead;
    final isMedia = m.type == 'image' || m.type == 'video' || m.type == 'file';
    final isVoice = m.type == 'audio';

    final peer = chat.peer;
    final avatarSize = 30.0;
    final peerAvatar = UserAvatar(
      name: peer?.nickname ?? chat.title,
      id: peer?.id ?? chat.id,
      size: avatarSize,
      avatar: peer?.avatar ?? '',
    );
    final avatar = mine
        ? UserAvatar(
            name: widget.app.me?.nickname ?? '我',
            id: widget.app.me?.id ?? 0,
            size: avatarSize,
            avatar: widget.app.me?.avatar ?? '',
          )
        : _isTeam
        ? TeamAvatar(size: avatarSize + 4)
        // 双击对方头像就是拍一拍
        : GestureDetector(
            onDoubleTap: () => _poke(chat),
            behavior: HitTestBehavior.opaque,
            child: peerAvatar,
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
            child: Builder(
              builder: (bubbleCtx) => _tagBubble(
                m,
                bubbleCtx,
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: mine
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: [
                    Container(
                      key: ValueKey('bubble-${m.id}-${m.clientMsgId}'),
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
                          if (m.replyTo > 0) _quoteBlock(m, mine),
                          if (isMedia)
                            _mediaContent(m, mine, bubbleCtx)
                          else if (isVoice)
                            _voiceContent(m, mine, bubbleCtx)
                          else if (m.type == 'location')
                            _locationContent(m, mine)
                          else
                            YxEmojiText(
                              m.text,
                              growWhenOnlyEmoji: true,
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
                    if (m.reactions.isNotEmpty) _reactionChips(m, mine),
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

  Widget _voiceContent(Message m, bool mine, BuildContext bubbleCtx) {
    final secs = (m.media?.duration ?? 0).clamp(1, 60);
    final playing = _playingId == m.media?.id;
    final loading = _downloadingAudio.contains(m.media?.id);
    final sending = m.status == MsgStatus.sending;
    final width = 70.0 + secs * 2.4;
    final fg = mine ? Yx.fg(context) : kBrandInk;

    return GestureDetector(
      // 点击在真机上是通的，就借它的「按下」来计时长按，绕开手势竞技场
      onTapDown: (d) => _startPress(m, bubbleCtx, d.globalPosition),
      onTapCancel: _pressCancel,
      onTap: sending
          ? null
          : () {
              if (_tapBlocked()) return;
              _playAudio(m);
            },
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

  Widget _mediaContent(Message m, bool mine, BuildContext bubbleCtx) {
    final sending = m.status == MsgStatus.sending;
    final progress = widget.app.uploadProgress[m.clientMsgId];
    final local = widget.app.mediaPathOf(m.media);
    final gone = widget.app.mediaGone(m.media);
    // 下载（缓存）中的进度：图片、视频、文件都用它画圈，看得见就不慌了
    final dlId = m.media?.id ?? 0;
    final downloading =
        !sending && local == null && dlId > 0 && widget.app.isDownloading(dlId);
    final dlProg = dlId > 0 ? widget.app.downloadProgress[dlId] : null;

    // 聊天列表里只用缩略图，原图等用户点开再下，省流量也省服务器
    final thumb = widget.app.thumbPathOf(m.media);
    final hasThumb = (m.media?.thumbId ?? 0) > 0;
    if (!sending && local == null && hasThumb && thumb == null) {
      widget.app.ensureThumb(m);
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
      } else if (thumb != null) {
        img = Image.file(
          File(thumb),
          width: 200,
          height: 200,
          fit: BoxFit.cover,
          errorBuilder: (c, e, s) => _mediaPlaceholder(),
        );
      } else if (gone && !hasThumb) {
        img = _mediaGoneBox();
      } else {
        img = _mediaLoadingBox(
          (m.media != null && widget.app.isDownloading(m.media!.id))
              ? widget.app.downloadProgress[m.media!.id]
              : null,
        );
      }

      // 只留点击放大；长按统一交给气泡外层那一个手势，避免内外两个长按在真机上抢事件
      return GestureDetector(
        onTapDown: (d) => _startPress(m, bubbleCtx, d.globalPosition),
        onTapCancel: _pressCancel,
        onTap: () {
          if (_tapBlocked()) return;
          _openFullImage(m, local);
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            alignment: Alignment.center,
            children: [
              img,
              if (downloading) _downloadOverlay(dlProg),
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

    // 文件：一张纸 + 名字 + 类型 + 大小，能看清是什么、叫什么
    if (m.type == 'file') {
      final media = m.media;
      final meta = media == null ? null : widget.app.mediaMetaOf(media.id);
      var name = media?.name ?? '';
      if (name.isEmpty) name = (meta?['name'] as String?) ?? '';
      // 名字取不到就问服务端要一次元信息，顺便拿到扩展名
      if (name.isEmpty && media != null && media.id > 0) {
        widget.app.ensureMediaMeta(media);
      }
      var ext = _fileExtOf(name);
      if (ext.isEmpty) {
        final raw = (meta?['ext'] as String?) ?? '';
        ext = raw.replaceAll('.', '').toUpperCase();
      }
      final size = (media?.size ?? 0) > 0
          ? media!.size
          : ((meta?['size'] as num?)?.toInt() ?? 0);
      final title = name.isNotEmpty ? name : _fileTitleOf(ext);
      final downloading = media != null && widget.app.isDownloading(media.id);
      final ready = local != null;
      final hasFile = media != null && media.id > 0;

      String hint = '';
      if (sending) {
        hint = '上传中';
      } else if (downloading) {
        hint = '';
      } else if (ready) {
        hint = '点开预览';
      } else if (hasFile) {
        hint = '点一下下载';
      }

      Future<void> openIt() async {
        if (sending || !hasFile) return;
        var p = widget.app.mediaPathOf(media);
        if (p == null) {
          _toast('正在下载…');
          // 直接等下载结果，不靠轮询猜状态，失败时也能说清原因
          p = await widget.app.ensureMedia(m, retry: true);
          if (!mounted) return;
          if (p == null) {
            final why = widget.app.lastError;
            // 「文件已过期」本身就够清楚了，别在前面再挂一句「下载失败：」
            final expired = why != null && why.startsWith('文件已过期');
            _toast(
              why == null || why.isEmpty
                  ? '下载失败，稍后再试'
                  : (expired ? why : '下载失败：$why'),
            );
            return;
          }
        }
        final ok = await NativeBridge.openFile(p, _mimeOf(ext));
        if (!mounted) return;
        if (!ok) _toast('手机上打不开这种文件，长按可以保存');
      }

      // 长按统一交给气泡外层
      return GestureDetector(
        onTapDown: (d) => _startPress(m, bubbleCtx, d.globalPosition),
        onTapCancel: _pressCancel,
        onTap: () {
          if (_tapBlocked()) return;
          openIt();
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 250),
            padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _filePaper(ext),
                const SizedBox(width: 11),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.3,
                          fontWeight: FontWeight.w500,
                          color: mine ? Yx.fg(context) : kBrandInk,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          _typeLabelOf(ext),
                          if (size > 0) _sizeText(size),
                          if (hint.isNotEmpty) hint,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: mine
                              ? const Color(0xFF8A939F)
                              : kBrandInk.withValues(alpha: 0.6),
                        ),
                      ),
                    ],
                  ),
                ),
                if (downloading) ...[
                  const SizedBox(width: 10),
                  _ring(
                    widget.app.downloadProgress[media.id],
                    34,
                    onLight: _ringOnLight(mine),
                  ),
                ] else if (sending) ...[
                  const SizedBox(width: 10),
                  _ring(
                    widget.app.uploadProgress[m.clientMsgId],
                    34,
                    onLight: _ringOnLight(mine),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    // 视频
    final dur = m.media?.duration ?? 0;
    // 长按统一交给气泡外层
    return GestureDetector(
      onTapDown: (d) => _startPress(m, bubbleCtx, d.globalPosition),
      onTapCancel: _pressCancel,
      onTap: () {
        if (_tapBlocked()) return;
        _openVideo(m, local);
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 200,
          height: 150,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (thumb != null)
                Positioned.fill(
                  child: Image.file(
                    File(thumb),
                    fit: BoxFit.cover,
                    errorBuilder: (c, e, st) => Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF243447), Color(0xFF101A26)],
                        ),
                      ),
                    ),
                  ),
                )
              else
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF243447), Color(0xFF101A26)],
                    ),
                  ),
                ),
              if (thumb != null)
                Container(color: Colors.black.withValues(alpha: 0.18)),
              // 同一个位置既当播放键，也当缓存进度：正在拉原视频就画环，
              // 拉完自动变回播放键，不用点了之后干等
              if (!sending && !gone)
                _playBadge(progress: downloading ? (dlProg ?? 0) : null),
              if (gone && thumb == null)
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

  /// 点开图片：原图还没下就现取一次，气泡上画进度环，取到自动打开
  Future<void> _openFullImage(Message m, String? local) async {
    var path = local;
    if (path == null) {
      if (_opening.contains(m.id)) return;
      if (widget.app.mediaGone(m.media)) {
        _toast('原图已过期，只能看缩略图了');
        return;
      }
      _opening.add(m.id);
      path = await widget.app.ensureMedia(m, retry: true);
      _opening.remove(m.id);
      if (!mounted) return;
      if (path == null) {
        final why = widget.app.lastError;
        _toast(why == null || why.isEmpty ? '原图没取下来，稍后再点' : '原图没取下来：$why');
        return;
      }
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            ImageViewerPage(filePath: path!, heroTag: 'img_${m.id}'),
      ),
    );
  }

  /// 点开视频：原视频还没缓存就现取，播放键位置变成进度环，
  /// 取到之后自己开播，用户不用再点第二次。
  Future<void> _openVideo(Message m, String? local) async {
    var path = local;
    if (path == null) {
      if (_opening.contains(m.id)) return;
      if (widget.app.mediaGone(m.media)) {
        _toast('视频已过期，只能看封面了');
        return;
      }
      _opening.add(m.id);
      // 已经在缓存的话这里直接等同一份结果，不会重复请求
      path = await widget.app.ensureMedia(m, retry: true);
      _opening.remove(m.id);
      if (!mounted) return;
      if (path == null) {
        final why = widget.app.lastError;
        _toast(why == null || why.isEmpty ? '视频没取下来，稍后再点' : '视频没取下来：$why');
        return;
      }
    }
    if (!mounted) return;
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => VideoPlayerPage(filePath: path!)));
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

  Widget _mediaLoadingBox([double? progress]) {
    return Container(
      width: 200,
      height: 200,
      color: const Color(0xFFE5E9F0),
      child: Center(
        child: progress == null
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : _ringPill(progress),
      ),
    );
  }

  /// 浅色底上的进度环（灰底、深色数字）
  Widget _ringPill(double p) {
    final target = p >= 1 ? 0.99 : p.clamp(0.0, 1.0);
    return SizedBox(
      width: 46,
      height: 46,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: target),
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
        builder: (context, v, _) {
          return Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: 46,
                height: 46,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: kBrandDeep,
                  backgroundColor: const Color(0xFFB9C3CF),
                  value: v > 0.001 ? v : null,
                ),
              ),
              if (v > 0.01)
                Text(
                  '${(v * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF4A5563),
                    height: 1,
                  ),
                )
              else
                const Icon(
                  Icons.download_rounded,
                  color: Color(0xFF4A5563),
                  size: 18,
                ),
            ],
          );
        },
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

  /// 一圈进度 + 中间百分比
  ///
  /// 两个细节都是为了让百分比「看得出在动」：
  /// 一是底层回调可能很稀（几十毫秒才来一次，甚至一下冲到满），这里用
  /// TweenAnimationBuilder 把显示值平滑追上去，不会一格一格跳；
  /// 二是真正传完之前最多只显示 99%，100% 留给「传完了」那一瞬间，
  /// 免得出现一直挂着 100% 干等的错觉。
  Widget _ring(double? progress, double size, {bool onLight = false}) {
    final raw = (progress ?? 0).clamp(0.0, 1.0);
    final target = raw >= 1 ? 0.99 : raw;
    final fg = onLight ? kBrandInk : Colors.white;
    final track = fg.withValues(alpha: 0.18);
    final stroke = size < 46 ? 2.6 : 3.4;
    return SizedBox(
      width: size,
      height: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: target),
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
        builder: (context, v, _) {
          return Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  strokeWidth: stroke,
                  color: fg,
                  backgroundColor: track,
                  value: v > 0.001 ? v : null,
                ),
              ),
              if (v > 0.01)
                Text(
                  '${(v * 100).round()}%',
                  style: TextStyle(
                    color: fg,
                    fontSize: size < 46 ? 9.5 : 13,
                    fontWeight: FontWeight.w700,
                    height: 1,
                  ),
                )
              else
                // 还没收到第一块数据，只有圈在转，别急着显示 0%
                Icon(Icons.download_rounded, color: fg, size: size * 0.42),
            ],
          );
        },
      ),
    );
  }

  /// 上传时的遮罩：把图和视频压暗，中间放进度环
  Widget _uploadOverlay(double? progress, {bool dense = false}) {
    return Container(
      color: Colors.black.withValues(alpha: 0.52),
      alignment: Alignment.center,
      child: _ring(progress, dense ? 44 : 52),
    );
  }

  /// 下载（缓存）遮挡：图片、视频在拉原文件时压暗并转圈
  Widget _downloadOverlay(double? progress, {double size = 46}) {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.38),
        alignment: Alignment.center,
        child: _ring(progress, size),
      ),
    );
  }

  /// 视频中间的圆钮：静止时是播放键，缓存中同一位置变成进度环
  Widget _playBadge({double? progress}) {
    final busy = progress != null;
    final size = busy ? 52.0 : 48.0;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: busy
          ? _ring(progress, 42, onLight: true)
          : const Icon(
              Icons.play_arrow_rounded,
              size: 30,
              color: Color(0xFF14181F),
            ),
    );
  }

  /// 一张纸：右上角折角 + 扩展名，纯容器绘制，不依赖图标字体
  Widget _filePaper(String ext0) {
    final ext = ext0.isEmpty ? 'FILE' : ext0;
    final dark = Yx.dark(context);
    final paper = dark ? const Color(0xFFE7EDF5) : const Color(0xFFFBFCFE);
    final fold = dark ? const Color(0xFFB9C6D6) : const Color(0xFFD7E0EA);
    final edge = dark ? const Color(0x22FFFFFF) : const Color(0xFFCBD6E2);
    return SizedBox(
      width: 44,
      height: 54,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _PaperPainter(paper: paper, fold: fold, edge: edge),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 9,
            child: Center(
              child: Text(
                ext,
                maxLines: 1,
                style: TextStyle(
                  fontSize: ext.length >= 4 ? 8.5 : 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.2,
                  color: const Color(0xFF5B6B7C),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _fileExtOf(String name) {
    final i = name.lastIndexOf('.');
    if (i < 0 || i == name.length - 1) return '';
    final e = name.substring(i + 1).toUpperCase();
    return e.length > 5 ? e.substring(0, 5) : e;
  }

  /// 不知道名字的时候，至少让用户看清这是什么东西
  String _fileTitleOf(String ext) {
    switch (ext) {
      case 'APK':
        return '安卓安装包';
      case 'PDF':
        return 'PDF 文档';
      case 'DOC':
      case 'DOCX':
        return 'Word 文档';
      case 'XLS':
      case 'XLSX':
        return 'Excel 表格';
      case 'PPT':
      case 'PPTX':
        return 'PPT 演示文稿';
      case 'TXT':
      case 'MD':
        return '文本文件';
      case 'CSV':
        return 'CSV 表格';
      case 'ZIP':
      case 'RAR':
      case '7Z':
        return '压缩包';
      case 'JSON':
        return 'JSON 文件';
      default:
        return ext.isEmpty ? '文件' : '$ext 文件';
    }
  }

  String _typeLabelOf(String ext) {
    switch (ext) {
      case 'APK':
        return '安装包';
      case 'PDF':
        return 'PDF';
      case 'DOC':
      case 'DOCX':
        return 'Word';
      case 'XLS':
      case 'XLSX':
        return 'Excel';
      case 'PPT':
      case 'PPTX':
        return 'PPT';
      case 'TXT':
      case 'MD':
        return '文本';
      case 'CSV':
        return 'CSV';
      case 'ZIP':
      case 'RAR':
      case '7Z':
        return '压缩包';
      case 'JSON':
        return 'JSON';
      default:
        return ext.isEmpty ? '文件' : ext;
    }
  }

  String _mimeOf(String ext) {
    switch (ext) {
      case 'APK':
        return 'application/vnd.android.package-archive';
      case 'PDF':
        return 'application/pdf';
      case 'DOC':
        return 'application/msword';
      case 'DOCX':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'XLS':
        return 'application/vnd.ms-excel';
      case 'XLSX':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'PPT':
        return 'application/vnd.ms-powerpoint';
      case 'PPTX':
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case 'TXT':
      case 'MD':
      case 'CSV':
      case 'JSON':
        return 'text/plain';
      case 'ZIP':
        return 'application/zip';
      case 'RAR':
        return 'application/vnd.rar';
      case '7Z':
        return 'application/x-7z-compressed';
      default:
        return 'application/octet-stream';
    }
  }

  String _fileExt(String name) {
    final i = name.lastIndexOf('.');
    if (i < 0 || i == name.length - 1) return 'FILE';
    final e = name.substring(i + 1).toUpperCase();
    return e.length > 4 ? e.substring(0, 4) : e;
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
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_quoted != null) _quoteStrip(),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // 左边：键盘 / 语音 切换
                _roundIcon(
                  icon: _voiceMode
                      ? Icons.keyboard_alt_outlined
                      : Icons.graphic_eq_rounded,
                  onTap: () {
                    FocusScope.of(context).unfocus();
                    setState(() {
                      _voiceMode = !_voiceMode;
                      _emojiOpen = false;
                    });
                  },
                ),
                const SizedBox(width: 8),
                Expanded(child: _voiceMode ? _holdToTalk() : _inputBox()),
                const SizedBox(width: 8),
                _roundIcon(
                  icon: _emojiOpen
                      ? Icons.keyboard_alt_outlined
                      : Icons.emoji_emotions_outlined,
                  active: _emojiOpen,
                  onTap: () {
                    if (_voiceMode) return;
                    setState(() {
                      _emojiOpen = !_emojiOpen;
                      if (_emojiOpen) {
                        FocusScope.of(context).unfocus();
                      } else {
                        FocusScope.of(context).requestFocus(_focusNode);
                      }
                    });
                  },
                ),
                const SizedBox(width: 8),
                _sendOrPlus(),
              ],
            ),
            if (_emojiOpen) _emojiPanel(),
          ],
        ),
      ),
    );
  }

  Widget _roundIcon({
    required IconData icon,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final dark = Yx.dark(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: active
                ? Yx.accent(context)
                : (dark ? const Color(0xFF3A4A5C) : const Color(0xFFD3DAE3)),
            width: 1.4,
          ),
          color: active
              ? Yx.accent(context).withValues(alpha: 0.12)
              : Colors.transparent,
        ),
        child: Icon(
          icon,
          size: 21,
          color: active ? Yx.accent(context) : Yx.dim(context),
        ),
      ),
    );
  }

  Widget _inputBox() {
    return Container(
      constraints: const BoxConstraints(minHeight: 40),
      decoration: BoxDecoration(
        color: Yx.chip(context),
        borderRadius: BorderRadius.circular(20),
      ),
      child: TextField(
        controller: _input,
        focusNode: _focusNode,
        minLines: 1,
        maxLines: 5,
        textAlignVertical: TextAlignVertical.center,
        textInputAction: TextInputAction.send,
        onChanged: _onInputChanged,
        onTap: () {
          if (_emojiOpen) setState(() => _emojiOpen = false);
        },
        onSubmitted: (_) => _send(),
        style: const TextStyle(fontSize: 15),
        decoration: const InputDecoration(
          hintText: '发消息…',
          hintStyle: TextStyle(color: Color(0xFF9AA3AF), fontSize: 15),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
      ),
    );
  }

  /// 按住说话：松手发送；上滑到左边取消、右边转文字
  Widget _holdToTalk() {
    return GestureDetector(
      onLongPressStart: (d) {
        _recStartY = d.globalPosition.dy;
        setState(() {
          _holding = true;
          _recAction = '';
        });
        _startRecord();
      },
      onLongPressMoveUpdate: (d) => _onSlide(d.globalPosition),
      onLongPressEnd: (_) => _finishHold(),
      onLongPressCancel: () {
        if (_holding) _finishHold();
      },
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Yx.chip(context),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          _holding
              ? (_recAction == 'cancel'
                    ? '松开 取消'
                    : _recAction == 'text'
                    ? '松开 转文字'
                    : '松开发送')
              : '按住 说话',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: _recAction == 'cancel'
                ? const Color(0xFFE5533D)
                : Yx.fg(context),
          ),
        ),
      ),
    );
  }

  /// 手指在屏幕上滑动时，决定当前是取消还是转文字
  void _onSlide(Offset pos) {
    if (!_holding) return;
    final up = _recStartY - pos.dy;
    String next = '';
    if (up > 60) {
      next = pos.dx < MediaQuery.sizeOf(context).width / 2 ? 'cancel' : 'text';
    }
    if (next == _recAction) return;

    // 从「录音」滑到「转文字」：录音交给识别，不能同时占麦克风
    if (next == 'text' && _recording) {
      _stopRecord(send: false);
      _startRecognize();
    }
    // 转文字又滑回来：把识别停掉，重新录音
    if (next != 'text' && _recognizing) {
      _stopRecognize();
      _startRecord();
    }
    setState(() => _recAction = next);
  }

  /// 松手：按当前选中的动作收尾
  Future<void> _finishHold() async {
    final action = _recAction;
    setState(() {
      _holding = false;
      _recAction = '';
    });

    if (action == 'cancel') {
      if (_recognizing) await _stopRecognize();
      if (_recording) await _stopRecord(send: false);
      _toast('已取消');
      return;
    }

    if (action == 'text') {
      final text = await _stopRecognize();
      if (!mounted) return;
      if (text.trim().isEmpty) {
        _toast('没听清，再说一次试试');
        return;
      }
      final old = _input.text;
      _input.text = old.isEmpty ? text.trim() : '$old${text.trim()}';
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      setState(() {});
      _send();
      return;
    }

    if (_recording) await _stopRecord(send: true);
  }

  /// 系统语音识别
  Future<void> _startRecognize() async {
    _spokenText = '';
    try {
      final ok = await _speech.initialize();
      if (!ok) {
        _toast('这台手机的语音识别用不了，直接发语音吧');
        return;
      }
      setState(() => _recognizing = true);
      await _speech.listen(
        localeId: 'zh_CN',
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
        ),
        onResult: (r) {
          _spokenText = r.recognizedWords;
        },
      );
    } catch (_) {
      _toast('语音识别用不了，直接发语音吧');
    }
  }

  Future<String> _stopRecognize() async {
    try {
      await _speech.stop();
    } catch (_) {}
    if (mounted) setState(() => _recognizing = false);
    return _spokenText;
  }

  /// 录音浮层：中间是麦克风和秒数，上滑后左右两块高亮
  Widget _recOverlay() {
    final width = MediaQuery.sizeOf(context).width;
    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: Colors.black.withValues(alpha: 0.28),
          child: Column(
            children: [
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _recTarget(
                    label: '取消',
                    icon: Icons.close_rounded,
                    on: _recAction == 'cancel',
                    danger: true,
                  ),
                  const SizedBox(width: 26),
                  _recTarget(
                    label: '转文字',
                    icon: Icons.text_fields_rounded,
                    on: _recAction == 'text',
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Container(
                width: width * 0.62,
                padding: const EdgeInsets.symmetric(vertical: 18),
                decoration: BoxDecoration(
                  color: const Color(0xF2222A33),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _recognizing
                          ? Icons.graphic_eq_rounded
                          : Icons.mic_rounded,
                      color: kBrand,
                      size: 34,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _recognizing ? '正在听，说完松手' : '${_recSecs}s / 60s',
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _recAction == 'cancel'
                          ? '松手取消这条语音'
                          : _recAction == 'text'
                          ? '松手转成文字'
                          : '上滑可取消或转文字',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 60),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recTarget({
    required String label,
    required IconData icon,
    required bool on,
    bool danger = false,
  }) {
    final color = danger ? const Color(0xFFE5533D) : kBrand;
    return Container(
      width: 84,
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: on
            ? color.withValues(alpha: 0.22)
            : Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: on ? color : Colors.white.withValues(alpha: 0.18),
          width: 1.4,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: on ? color : Colors.white70, size: 22),
          const SizedBox(height: 6),
          Text(
            label,
            style: TextStyle(
              color: on ? color : Colors.white70,
              fontSize: 13,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  /// 「认识第 N 天」那行小字；整百天会亮一点
  Widget _anniversary(int firstAt) {
    final start = DateTime.fromMillisecondsSinceEpoch(firstAt);
    final now = DateTime.now();
    final days =
        DateTime(
          now.year,
          now.month,
          now.day,
        ).difference(DateTime(start.year, start.month, start.day)).inDays +
        1;
    if (days <= 0) return const SizedBox.shrink();
    final milestone = days % 100 == 0;
    final accent = Yx.accent(context);
    return Text(
      milestone
          ? '今天正好第 $days 天 ✨'
          : '认识第 $days 天 · ${start.year} 年 ${start.month} 月 ${start.day} 日',
      style: TextStyle(
        fontSize: milestone ? 11.8 : 10.8,
        color: milestone ? accent : const Color(0xFF9AA3AF),
        fontWeight: milestone ? FontWeight.w600 : FontWeight.w400,
      ),
    );
  }

  /// 双击对方头像：拍一拍
  Future<void> _poke(Chat chat) async {
    HapticFeedback.mediumImpact();
    try {
      await widget.app.sendPoke(chat.id);
    } catch (e) {
      if (!mounted) return;
      _toast(widget.app.errText(e));
    }
  }

  /// 拍一拍：居中一行灰字，不做气泡
  Widget _pokeTile(Message m, Chat chat) {
    final mine = m.senderId == widget.app.me?.id;
    final peer = chat.peer;
    final myName = widget.app.me?.nickname ?? '我';
    final peerName = peer?.nickname ?? chat.title;
    final peerSuffix = _isTeam ? '' : (peer?.pokeSuffix ?? '');
    final mySuffix = widget.app.me?.pokeSuffix ?? '';
    String suffixOf(String s) => s.trim().isEmpty ? '' : '的${s.trim()}';

    // 被拍的人是谁，后缀就用谁的
    final text = mine
        ? '我 拍了拍 $peerName${suffixOf(peerSuffix)}'
        : '$peerName 拍了拍 我${suffixOf(mySuffix)}';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 24),
      child: Center(
        child: PokeLine(
          key: ValueKey('poke-${m.id}-${m.clientMsgId}'),
          text: text,
        ),
      ),
    );
  }

  /// 消息上的表情回应
  Widget _reactionChips(Message m, bool mine) {
    return ReactionChips(
      reactions: m.reactions,
      myId: widget.app.me?.id ?? 0,
      alignEnd: mine,
      onTap: (emoji) => widget.app.react(m, emoji),
    );
  }

  /// 双击消息：直接给个 ❤️
  void _quickReact(Message m) {
    if (m.id == 0) return;
    HapticFeedback.selectionClick();
    widget.app.react(m, '❤️');
  }

  /// 长按菜单里的「回应」：弹一排表情挑一个
  void _pickReaction(Message m) {
    const choices = ['❤️', '😂', '😭', '😱', '👍', '🔥', '🤗', '⭐'];
    final myId = widget.app.me?.id ?? 0;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Yx.card(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '给这条消息点个表情',
                style: TextStyle(
                  fontSize: 13.5,
                  color: Yx.dim(context),
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final e in choices)
                    GestureDetector(
                      onTap: () {
                        Navigator.pop(ctx);
                        widget.app.react(m, e);
                      },
                      child: Container(
                        width: 46,
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color:
                              (m.reactions[e] ?? const <int>[]).contains(myId)
                              ? kBrand.withValues(alpha: 0.2)
                              : Yx.chip(context),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: YxEmojiText(
                          e,
                          style: const TextStyle(fontSize: 22),
                        ),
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

  /// 位置消息：一张卡片，写清在哪、离对方上次发的位置多远
  Widget _locationContent(Message m, bool mine) {
    double lat = 0, lng = 0;
    String label = '';
    try {
      final d = jsonDecode(m.text) as Map<String, dynamic>;
      lat = (d['lat'] as num?)?.toDouble() ?? 0;
      lng = (d['lng'] as num?)?.toDouble() ?? 0;
      label = d['label'] as String? ?? '';
    } catch (_) {}

    // 对方最近一次发的位置，用来算直线距离
    final list = widget.app.messages[widget.chat.id] ?? const <Message>[];
    double? distKm;
    for (final x in list.reversed) {
      if (x.type != 'location' || x.id == m.id) continue;
      if (x.senderId == m.senderId) continue;
      try {
        final d = jsonDecode(x.text) as Map<String, dynamic>;
        final la = (d['lat'] as num).toDouble();
        final ln = (d['lng'] as num).toDouble();
        distKm = _distanceKm(lat, lng, la, ln);
      } catch (_) {}
      break;
    }

    return LocationCard(
      lat: lat,
      lng: lng,
      label: label,
      mine: mine,
      distKm: distKm,
      onOpen: () => NativeBridge.openMap(lat, lng, label.trim()),
      onCopy: () {
        Clipboard.setData(
          ClipboardData(
            text: '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}',
          ),
        );
        _toast('坐标已复制');
      },
    );
  }

  /// 两个坐标之间的直线距离（公里）
  double _distanceKm(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    double rad(double d) => d * 3.1415926535897932 / 180.0;
    final dLat = rad(lat2 - lat1);
    final dLng = rad(lng2 - lng1);
    final a =
        (1 - cos(dLat)) / 2 +
        cos(rad(lat1)) * cos(rad(lat2)) * (1 - cos(dLng)) / 2;
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return r * c;
  }

  /// 贴纸气泡：没有底色、没有气泡边，就是一张贴纸加时间
  Widget _stickerBubble(Message m) {
    final mine = m.senderId == widget.app.me?.id;
    final peer = widget.chat.peer;
    const avatarSize = 30.0;
    final avatar = mine
        ? UserAvatar(
            name: widget.app.me?.nickname ?? '我',
            id: widget.app.me?.id ?? 0,
            size: avatarSize,
            avatar: widget.app.me?.avatar ?? '',
          )
        : _isTeam
        ? TeamAvatar(size: avatarSize + 4)
        : UserAvatar(
            name: peer?.nickname ?? widget.chat.title,
            id: peer?.id ?? widget.chat.id,
            size: avatarSize,
            avatar: peer?.avatar ?? '',
          );

    return Row(
      mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (!mine) ...[avatar, const SizedBox(width: 6)],
        Flexible(
          child: Builder(
            builder: (bubbleCtx) => _tagBubble(
              m,
              bubbleCtx,
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: mine
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    stickerImage(m.text),
                    Padding(
                      padding: const EdgeInsets.only(top: 1, right: 4, left: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            bubbleTime(m.createdAt),
                            style: TextStyle(
                              fontSize: 10.5,
                              color: const Color(0xFF9AA3AF),
                            ),
                          ),
                          if (mine) ...[
                            const SizedBox(width: 4),
                            _statusIcon(m, false),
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

  Future<void> _sendSticker(String id) async {
    HapticFeedback.selectionClick();
    try {
      await widget.app.sendSticker(widget.chat.id, id);
    } catch (e) {
      if (!mounted) return;
      _toast(widget.app.errText(e));
    }
  }

  Widget _emojiPanel() {
    return Container(
      height: 252,
      margin: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          Row(
            children: [
              _panelTabBtn('表情', 0),
              const SizedBox(width: 6),
              _panelTabBtn('贴纸', 1),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(child: _panelTab == 0 ? _emojiGrid() : _stickerGrid()),
        ],
      ),
    );
  }

  Widget _panelTabBtn(String label, int index) {
    final on = _panelTab == index;
    return GestureDetector(
      onTap: () => setState(() => _panelTab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: on ? Yx.accent(context).withValues(alpha: 0.14) : null,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            color: on ? Yx.accent(context) : Yx.dim(context),
          ),
        ),
      ),
    );
  }

  Widget _emojiGrid() {
    return GridView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 8,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: kYxEmojis.length,
      itemBuilder: (context, i) {
        final e = kYxEmojis[i];
        return GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            final t = _input.text;
            final start = _input.selection.start;
            final end = _input.selection.end;
            // 有光标就插在光标处，不是无脑贴到末尾
            final at = start < 0 ? t.length : start;
            final tail = end > at ? _input.text.substring(end) : '';
            final head = t.substring(0, at);
            _input.text = head + e.char + tail;
            _input.selection = TextSelection.collapsed(
              offset: (head + e.char).length,
            );
            setState(() {});
          },
          child: Center(child: YxEmojiImage(e, size: 28)),
        );
      },
    );
  }

  Widget _stickerGrid() {
    return GridView.builder(
      padding: const EdgeInsets.symmetric(vertical: 2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: kStickers.length,
      itemBuilder: (context, i) {
        final st = kStickers[i];
        return GestureDetector(
          onTap: () => _sendSticker(st.id),
          child: Tooltip(
            message: st.name,
            child: Image.asset(
              st.asset,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
            ),
          ),
        );
      },
    );
  }

  /// 有字就发消息，没字就是加号
  Widget _sendOrPlus() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (context, value, _) {
        final has = value.text.trim().isNotEmpty;
        if (!has) {
          return GestureDetector(
            onTap: _showAttachSheet,
            child: Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: Yx.dark(context)
                      ? const Color(0xFF3A4A5C)
                      : const Color(0xFFD3DAE3),
                  width: 1.4,
                ),
              ),
              child: Icon(Icons.add_rounded, color: Yx.dim(context), size: 23),
            ),
          );
        }
        return GestureDetector(
          onTap: _send,
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: kBrand,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.arrow_upward_rounded,
              color: kBrandInk,
              size: 21,
            ),
          ),
        );
      },
    );
  }

  // ---------------- 语音 ----------------

  Future<void> _startRecord() async {
    if (_recording) return;
    if (!_canSpeak) {
      _toast('只有管理员能发言');
      if (mounted) setState(() => _holding = false);
      return;
    }
    final rec = AudioRecorder();
    try {
      if (!await rec.hasPermission()) {
        _toast('要发语音得先允许麦克风');
        await rec.dispose();
        if (mounted) setState(() => _holding = false);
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
      if (mounted) setState(() => _holding = false);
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
    try {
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
    } catch (e) {
      if (mounted) _toast(widget.app.errText(e));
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
      // 等真实结果，别用轮询猜：猜早了就变成「明明还在下，却说下不来」
      path = await widget.app.ensureMedia(m, retry: true);
      if (mounted) setState(() => _downloadingAudio.remove(media.id));
      if (!mounted) return;
      if (path == null) {
        final why = widget.app.lastError;
        _toast(why == null || why.isEmpty ? '这条语音下不下来，检查下网络' : '这条语音没取下来：$why');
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

  /// 长按消息：在气泡旁边弹出一个小菜单（毛玻璃、横向、圆角）
  /// 每次重建都把这条消息的位置记下来，长按在列表层按坐标找它
  Widget _tagBubble(Message m, BuildContext ctx, Widget child) {
    final bk = '${m.id}-${m.clientMsgId}';
    _bubbleAnchors[bk] = ctx;
    _bubbleMsgs[bk] = m;
    // 借点击器的「按下」计时长按：真机上点击是通的，这条路最稳
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (d) => _startPress(m, ctx, d.globalPosition),
      onTapCancel: _pressCancel,
      // 双击消息就是给个 ❤️，长按照旧弹菜单
      onDoubleTap: () => _quickReact(m),
      child: child,
    );
  }

  /// 长按判定：手指在哪条消息的方块里，就是按住了哪条。
  /// 统一在列表层算，气泡里放什么控件（图片、播放器、文件卡）都挡不住
  void _pressDownAt(Offset global) {
    var hit = false;
    for (final entry in _bubbleAnchors.entries) {
      final box = entry.value.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (!rect.contains(global)) continue;
      final m = _bubbleMsgs[entry.key];
      if (m == null) continue;
      hit = true;
      _startPress(m, entry.value, global);
      return;
    }
  }

  /// 手指按下：380ms 内没移动、没抬起，就弹菜单
  void _pressDown(Message m, BuildContext anchorCtx, PointerDownEvent e) {
    _startPress(m, anchorCtx, e.position);
  }

  void _startPress(Message m, BuildContext anchorCtx, Offset at) {
    // 手指已经抬起来了（点一下也会触发 onTapDown），这种不算长按
    if (!_pointerDown) return;
    _pressTimer?.cancel();
    _pressClock = DateTime.now();
    _pressAt = at;
    _pressPointer = -1;
    _pressFired = false;
    _pressTimer = Timer(const Duration(milliseconds: 380), () {
      if (!mounted || _pressFired) return;
      _pressFired = true;
      _suppressTap = DateTime.now();
      if (_kPressDiag) _toast('长按 ✓ ${m.type}#${m.id}');
      _showMessageMenu(m, anchorCtx);
    });
  }

  void _pressCancel() {
    _pressClock = null;
    _pressTimer?.cancel();
    _pressTimer = null;
    _pressAt = null;
    _pressPointer = -1;
  }

  void _pressMove(PointerMoveEvent e) {
    if (_pressAt == null) return;
    if ((e.position - _pressAt!).distance > 20) _pressCancel();
  }

  /// 长按刚弹完菜单，紧接着的手指抬起不算点击；
  /// 菜单开着的时候点一下，就是关掉菜单
  bool _tapBlocked() {
    if (_pressFired) {
      // 这次抬起是长按那只手的，只吞掉，不动刚弹出来的菜单
      _pressFired = false;
      return true;
    }
    final s = _suppressTap;
    if (s != null && DateTime.now().difference(s).inMilliseconds < 400) {
      return true;
    }
    if (_menuEntry != null) {
      _closeMenu();
      return true;
    }
    return false;
  }

  void _showMessageMenu(Message m, BuildContext anchorCtx) {
    // 真机上任何异常都会让菜单静默消失，这里兜住并把原因显示出来
    try {
      _showMessageMenuInner(m, anchorCtx);
    } catch (e, st) {
      debugPrint('[菜单] 出错：$e\n$st');
      _toast('菜单异常：$e');
    }
  }

  void _showMessageMenuInner(Message m, BuildContext anchorCtx) {
    if (m.id == 0) {
      _toast('还在发送中');
      return;
    }
    _closeMenu();

    final mine = m.senderId == widget.app.me?.id;
    final isMedia =
        m.type == 'image' ||
        m.type == 'video' ||
        m.type == 'file' ||
        m.type == 'audio';
    final toGallery = m.type == 'image' || m.type == 'video';

    final actions = <MenuAction>[
      MenuAction(
        icon: Icons.add_reaction_outlined,
        label: '回应',
        onTap: () {
          _closeMenu();
          _pickReaction(m);
        },
      ),
      MenuAction(
        icon: Icons.reply_rounded,
        label: '引用',
        onTap: () {
          _closeMenu();
          setState(() => _quoted = m);
          _focusNode.requestFocus();
        },
      ),
      if (m.type == 'text')
        MenuAction(
          icon: Icons.copy_rounded,
          label: '复制',
          onTap: () {
            _closeMenu();
            Clipboard.setData(ClipboardData(text: m.text));
            _toast('已复制');
          },
        ),
      if (mine && m.type == 'text')
        MenuAction(
          icon: Icons.edit_outlined,
          label: '编辑',
          onTap: () {
            _closeMenu();
            _editMessage(m);
          },
        ),
      if (isMedia && mine)
        MenuAction(
          icon: Icons.swap_horiz_rounded,
          label: '更换',
          onTap: () {
            _closeMenu();
            _replaceMedia(m);
          },
        ),
      if (isMedia)
        MenuAction(
          icon: Icons.download_rounded,
          label: toGallery ? '存相册' : '保存',
          onTap: () {
            _closeMenu();
            _saveMedia(m);
          },
        ),
      if (m.type == 'image' || m.type == 'video' || m.type == 'file')
        MenuAction(
          icon: Icons.ios_share_rounded,
          label: '分享',
          onTap: () {
            _closeMenu();
            _shareMediaLink(m);
          },
        ),
      MenuAction(
        icon: Icons.forward_rounded,
        label: '转发',
        onTap: () {
          _closeMenu();
          showForwardSheet(context, widget.app, m);
        },
      ),
      if (mine)
        MenuAction(
          icon: Icons.delete_outline_rounded,
          label: '删除',
          danger: true,
          onTap: () {
            _closeMenu();
            _deleteMessage(m);
          },
        ),
    ];

    final screen = MediaQuery.of(context).size;
    final pad = MediaQuery.of(context).padding;
    final box = anchorCtx.findRenderObject() as RenderBox?;
    final rect = (box != null && box.hasSize)
        ? box.localToGlobal(Offset.zero) & box.size
        : null;

    // 手机窄的时候（6 项菜单比屏幕还宽）要压窄，不能直接 clamp 到负数
    final wantW = FrostedActionMenu.widthFor(actions.length);
    final menuW = wantW < screen.width - 16 ? wantW : screen.width - 16;
    const menuH = FrostedActionMenu.height;

    // 优先弹在消息上方，上方放不开就翻到下方
    var above = true;
    var top = screen.height / 2;
    if (rect != null) {
      final t = rect.top - menuH - 10;
      if (t >= pad.top + 8) {
        top = t;
      } else {
        above = false;
        top = rect.bottom + 10;
        if (top + menuH > screen.height - pad.bottom - 8) {
          top = screen.height - pad.bottom - menuH - 8;
        }
      }
    }
    var left = rect == null
        ? (screen.width - menuW) / 2
        : (mine ? rect.right - menuW : rect.left);
    final maxLeft = screen.width - menuW - 8;
    left = left.clamp(8.0, maxLeft < 8.0 ? 8.0 : maxLeft);

    // 小三角：指向气泡被长按的位置
    var arrowX = rect == null
        ? menuW / 2
        : (mine ? rect.right - left - 26.0 : rect.left - left + 26.0);
    final aMin = menuW < 36 ? menuW / 2 : 18.0;
    arrowX = arrowX.clamp(aMin, menuW - aMin);

    final dark = Yx.dark(context);
    if (_kPressDiag) {
      _toast(
        '菜单① 定位 ${rect?.top.toStringAsFixed(0)} 宽 ${menuW.toStringAsFixed(0)}',
      );
    }

    _menuEntry = OverlayEntry(
      builder: (ctx) => Stack(
        children: [
          // 点空白关掉，不加遮罩颜色，聊天背景保持原样
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeMenu,
              onLongPress: _closeMenu,
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: menuW,
            child: FrostedActionMenu(
              actions: actions,
              arrowX: arrowX,
              above: above,
              dark: dark,
            ),
          ),
        ],
      ),
    );
    try {
      // 用根 overlay：toast 就是插在这里的，能显示 toast 就能显示菜单
      Overlay.of(context, rootOverlay: true).insert(_menuEntry!);
      if (_kPressDiag) _toast('菜单② 已插入');
    } catch (e) {
      _menuEntry = null;
      _toast('菜单插入失败：$e');
    }
  }

  void _closeMenu() {
    _menuEntry?.remove();
    _menuEntry = null;
  }

  /// 引用预览用的一句话摘要
  String _snip(Message m) {
    switch (m.type) {
      case 'image':
        return '[图片]';
      case 'video':
        return '[视频]';
      case 'audio':
        return '[语音]';
      case 'file':
        return '[文件] ${m.media?.name ?? ''}'.trim();
      case 'call':
        return '[通话]';
      case 'sticker':
        return '[贴纸]';
      default:
        return m.text.replaceAll('\n', ' ');
    }
  }

  Message? _findMessage(int id) {
    for (final x
        in (widget.app.messages[widget.chat.id] ?? const <Message>[])) {
      if (x.id == id) return x;
    }
    return null;
  }

  String _senderNameOf(Message m) {
    if (m.senderId == widget.app.me?.id) return '我';
    return widget.chat.peer?.nickname ?? widget.chat.title;
  }

  /// 气泡顶部的引用块（微信那种一条竖线的引文）
  Widget _quoteBlock(Message m, bool mine) {
    final src = _findMessage(m.replyTo);
    return QuotedBubble(
      mine: mine,
      name: src == null ? '原消息' : _senderNameOf(src),
      text: src == null ? '这条消息已经不在了' : _snip(src),
    );
  }

  /// 输入框上方的「正在引用」条
  Widget _quoteStrip() {
    final m = _quoted!;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: Yx.chip(context),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.reply_rounded, size: 16, color: Yx.accent(context)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '回复 ${_senderNameOf(m)}：${_snip(m)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
            ),
          ),
          GestureDetector(
            onTap: () => setState(() => _quoted = null),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: Yx.dim(context),
              ),
            ),
          ),
        ],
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

  /// 长按附件 → 分享直链：把链接和一句招呼一起复制好，直接粘贴就能发
  Future<void> _shareMediaLink(Message m) async {
    final id = m.media?.id ?? 0;
    if (id == 0) {
      _toast('这个文件还没传完，等一下再分享');
      return;
    }
    try {
      final url = await widget.app.api.shareMedia(id);
      if (url.isEmpty) {
        _toast('生成链接失败，稍后再试');
        return;
      }
      const head = '「萤讯 App」「总有属于自己的光，在等你！」复制下方链接浏览器打开！';
      final text = '$head\n分享链接：$url';
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      _toast('链接已复制，粘贴发给对方就能下载');
    } catch (e) {
      if (!mounted) return;
      _toast('生成链接失败：${widget.app.errText(e)}');
    }
  }

  Future<void> _saveMedia(Message m) async {
    var local = widget.app.mediaPathOf(m.media);
    if (local == null) {
      // 还没缓存就当场取，取完直接存，不用让用户「等一会儿再长按一次」
      local = await widget.app.ensureMedia(m, retry: true);
      if (!mounted) return;
      if (local == null) {
        final why = widget.app.lastError;
        _toast(why == null || why.isEmpty ? '存不下来，稍后再试' : '存不下来：$why');
        return;
      }
    }
    if (m.type == 'image') {
      final ok = await _saveImageToGallery(local);
      _toast(ok ? '已保存到相册' : '保存失败，检查相册权限');
    } else if (m.type == 'video') {
      final ok = await _saveVideoToGallery(local);
      _toast(ok ? '已保存到相册' : '保存失败，检查相册权限');
    } else if (m.type == 'audio') {
      final secs = m.media?.duration ?? 0;
      final where = await NativeBridge.saveToDownloads(
        local,
        '语音_${DateTime.now().millisecondsSinceEpoch}_${secs}s.m4a',
      );
      _toast(where == null ? '保存失败' : '已保存到 $where');
    } else {
      final name = _displayNameOf(m);
      final where = await NativeBridge.saveToDownloads(local, name);
      _toast(where == null ? '保存失败' : '已保存到 $where');
    }
  }

  /// 进度环在浅底上要用深色：自己的气泡在浅色主题下是白的，对方气泡一直是品牌绿
  bool _ringOnLight(bool mine) => !Yx.dark(context) || !mine;

  /// 保存时用什么文件名：原名优先，没有就按类型拼一个
  String _displayNameOf(Message m) {
    final n = m.media?.name ?? '';
    if (n.isNotEmpty) return n;
    final meta = m.media == null ? null : widget.app.mediaMetaOf(m.media!.id);
    final mn = (meta?['name'] as String?) ?? '';
    if (mn.isNotEmpty) return mn;
    final raw = ((meta?['ext'] as String?) ?? '')
        .replaceAll('.', '')
        .toLowerCase();
    final ext = raw.isEmpty ? 'bin' : raw;
    final stamp = DateTime.now();
    final tag =
        '${stamp.year}${stamp.month.toString().padLeft(2, '0')}${stamp.day.toString().padLeft(2, '0')}'
        '-${stamp.hour.toString().padLeft(2, '0')}${stamp.minute.toString().padLeft(2, '0')}';
    return '萤讯文件-$tag.$ext';
  }

  void _toast(String msg) {
    if (!mounted) return;
    // lift 把提示抬到输入栏上方，别再压住输入框
    yxToast(context, msg, lift: 120);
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
    if (!_canSpeak) {
      _toast('只有管理员能发言');
      return;
    }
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
              GridView.count(
                crossAxisCount: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 16,
                crossAxisSpacing: 4,
                childAspectRatio: 0.9,
                children: [
                  _attachItem(
                    Icons.call_rounded,
                    '语音通话',
                    const Color(0xFF30C48D),
                    () {
                      Navigator.pop(ctx);
                      _startVoiceCall(widget.chat);
                    },
                  ),
                  _attachItem(
                    Icons.videocam_rounded,
                    '视频通话',
                    const Color(0xFF3FA9C9),
                    () {
                      Navigator.pop(ctx);
                      _startVideoCall(widget.chat);
                    },
                  ),
                  _attachItem(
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
                  _attachItem(
                    Icons.videocam_rounded,
                    '录像',
                    const Color(0xFFE5533D),
                    () {
                      Navigator.pop(ctx);
                      _shootVideo();
                    },
                  ),
                  _attachItem(
                    Icons.photo_library_rounded,
                    '图片',
                    const Color(0xFF4C8DFF),
                    () {
                      Navigator.pop(ctx);
                      _pickImage();
                    },
                  ),
                  _attachItem(
                    Icons.video_library_rounded,
                    '视频',
                    const Color(0xFFFF8A4C),
                    () {
                      Navigator.pop(ctx);
                      _pickVideo();
                    },
                  ),
                  _attachItem(
                    Icons.insert_drive_file_rounded,
                    '文件',
                    const Color(0xFF7C5CFF),
                    () {
                      Navigator.pop(ctx);
                      _pickFile();
                    },
                  ),
                  _attachItem(
                    Icons.location_on_rounded,
                    '位置',
                    const Color(0xFF2FA36B),
                    () {
                      Navigator.pop(ctx);
                      _sendMyLocation();
                    },
                  ),
                  _attachItem(
                    Icons.sports_esports_rounded,
                    '游戏',
                    const Color(0xFF3FA9C9),
                    () {
                      Navigator.pop(ctx);
                      _openGames();
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 领养卡：连续聊满 3 天后出现一次，双方都同意才真正养上
  Widget _petClaimBanner(Chat chat) {
    if (_isTeam) return const SizedBox.shrink();
    final p = widget.app.pets[chat.id];
    if (p == null || p.claimed) return const SizedBox.shrink();
    final meId = widget.app.me?.id ?? 0;

    // 对方申请了，等我点头
    final invited = p.claimState == 1 && p.claimBy != meId && p.claimBy != 0;
    // 我申请的，等对方
    final waiting = p.claimState == 1 && p.claimBy == meId;
    // 够天数、还没申请过、也没被"先不要"过
    final offer = p.claimState == 0 && p.streakDays >= 3 && p.claimHint == 0;
    if (!invited && !waiting && !offer) return const SizedBox.shrink();

    final title = invited
        ? '${chat.title} 想和你养一只萤火虫'
        : waiting
        ? '已经发出邀请，等对方点头'
        : '你们已经连续聊了 ${p.streakDays} 天';
    final sub = invited
        ? '答应了，它就会住进这个聊天里，两个人一起喂它'
        : waiting
        ? '对方同意后，它就会出现在聊天里'
        : '领一只萤火虫，两个人一起喂它、摸摸它';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: Yx.dark(context)
              ? [const Color(0xFF1B2A1C), const Color(0xFF101A16)]
              : [const Color(0xFFF0FAD6), const Color(0xFFFAFDF3)],
        ),
        border: Border.all(color: kBrand.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: kBrand.withValues(alpha: 0.16),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 17,
              color: Yx.accent(context),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Yx.fg(context),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  sub,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: Yx.dim(context),
                  ),
                ),
                if (invited || offer)
                  Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: Row(
                      children: [
                        _petBtn(
                          invited ? '同意' : '一起养',
                          primary: true,
                          onTap: invited
                              ? () => _answerPet(chat, true)
                              : () => _claimPet(chat),
                        ),
                        const SizedBox(width: 8),
                        _petBtn(
                          invited ? '不要' : '先不要',
                          primary: false,
                          onTap: invited
                              ? () => _answerPet(chat, false)
                              : () => _dismissPet(chat),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _petBtn(
    String text, {
    required bool primary,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: primary ? kBrand : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: primary ? kBrand : kBrand.withValues(alpha: 0.45),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: primary ? const Color(0xFF10210C) : Yx.accent(context),
          ),
        ),
      ),
    );
  }

  Future<void> _claimPet(Chat chat) async {
    try {
      await widget.app.claimPet(chat.id);
      _toast('已发出邀请，等对方同意');
    } catch (e) {
      _toast(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _answerPet(Chat chat, bool agree) async {
    try {
      await widget.app.answerPetClaim(chat.id, agree);
      _toast(agree ? '领养成功，它已经在聊天里了' : '已拒绝，之后想养可以找管理员');
    } catch (e) {
      _toast(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _dismissPet(Chat chat) async {
    try {
      await widget.app.dismissPetClaim(chat.id);
    } catch (_) {}
  }

  /// 把这只萤火虫叫醒：拿一次最新状态，页面里才飘得出来
  Future<void> _wakePet() async {
    if (_isTeam) return;
    try {
      await widget.app.loadPet(widget.chat.id);
    } catch (_) {
      // 拿不到就先不飘，不影响聊天
    }
  }

  /// 点它进养成页，回来顺手刷新一次
  Future<void> _openPet() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PetPage(
          app: widget.app,
          chatId: widget.chat.id,
          peerName: widget.chat.title,
        ),
      ),
    );
    await _wakePet();
  }

  /// 游戏中心：跳绳、一起养萤火虫都在里面
  void _openGames() {
    if (_isTeam) {
      _toast('公告频道玩不了这个');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GamesHubPage(
          app: widget.app,
          chat: widget.chat,
          peerName: widget.chat.peer?.nickname ?? widget.chat.title,
        ),
      ),
    );
  }

  /// 发「我在哪」：取一次定位，确认一下再发
  Future<void> _sendMyLocation() async {
    _showBusy('正在定位…');
    double lat = 0, lng = 0, acc = 0;
    try {
      final p = await NativeBridge.locate();
      lat = p.lat;
      lng = p.lng;
      acc = p.acc;
    } catch (e) {
      _hideBusy();
      if (!mounted) return;
      _toast(e.toString().replaceFirst('Exception: ', ''));
      return;
    }
    _hideBusy();
    if (!mounted) return;

    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发我的位置'),
        content: Text(
          '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}'
          '${acc > 0 ? '（误差约 ${acc.round()} 米）' : ''}\n'
          '对方点卡片就能用地图打开。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('发送'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    try {
      await widget.app.sendLocation(widget.chat.id, lat, lng, accuracy: acc);
    } catch (e) {
      if (!mounted) return;
      _toast(widget.app.errText(e));
    }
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
    final imgMax = widget.app.limImage * 1024 * 1024;
    if (size > imgMax) {
      _toast('图片不能超过 ${widget.app.limImage}MB');
      return;
    }

    _showBusy('正在压缩图片…');
    final packed = await widget.app.prepareImage(f);
    _hideBusy();
    if (!mounted) return;

    try {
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
    } catch (e) {
      if (mounted) _toast(widget.app.errText(e));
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
    if (size > widget.app.limVideo * 1024 * 1024) {
      if (packed != null) {
        try {
          await packed.delete();
        } catch (_) {}
      }
      _toast('视频压缩后还是超过 ${widget.app.limVideo}MB，拍短一点吧');
      return;
    }
    try {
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
    } catch (e) {
      if (mounted) _toast(widget.app.errText(e));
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
    if (size > widget.app.limFile * 1024 * 1024) {
      _toast('文件不能超过 ${widget.app.limFile}MB');
      return;
    }
    try {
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
    } catch (e) {
      if (mounted) _toast(widget.app.errText(e));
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

  /// 视频通话：和语音那套完全独立，走 app.vcall
  Future<void> _startVideoCall(Chat chat) async {
    final peer = chat.peer;
    if (peer == null) {
      _toast('群聊通话还没做，先在单聊里用');
      return;
    }
    if (!widget.app.realtimeConnected) {
      _toast('还没连上服务器，稍等一下再打');
      return;
    }
    if (widget.app.call.inCall || widget.app.vcall.inCall) {
      _toast('你已经在通话里了');
      return;
    }
    await widget.app.vcall.start(peer.id, chat.title);
    final why = widget.app.vcall.endReason;
    if (why.isNotEmpty && widget.app.vcall.state == CallState.idle) {
      _toast(why);
    }
  }

  String _genderText(String g) {
    switch (g) {
      case 'male':
        return '男';
      case 'female':
        return '女';
      case 'secret':
        return '保密';
      default:
        return '';
    }
  }

  /// 右上角那张资料卡：左上角头像，往下是性别年龄地区、昵称，最下面是 ID
  Widget _infoCard(Chat chat) {
    final peer = chat.peer;
    final gender = _genderText(peer?.gender ?? '');
    final tags = <Widget>[
      if ((peer?.age ?? 0) > 0) _infoTag('${peer!.age} 岁'),
      if ((peer?.region ?? '').isNotEmpty) _infoTag(peer!.region),
      if (gender.isNotEmpty) _infoTag(gender),
    ];
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 248,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        decoration: BoxDecoration(
          color: Yx.card(context),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Yx.dark(context)
                ? const Color(0xFF28323E)
                : const Color(0xFFE6E9EF),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.16),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(
              name: chat.title,
              id: peer?.id ?? 0,
              size: 56,
              online: peer?.online ?? false,
              showOnlineDot: true,
              avatar: peer?.avatar ?? '',
            ),
            if (tags.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: tags),
            ],
            const SizedBox(height: 12),
            Text(
              chat.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '@${peer?.username ?? ''}',
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF8A939F)),
            ),
            const SizedBox(height: 12),
            Divider(
              height: 1,
              color: Yx.dark(context)
                  ? const Color(0xFF28323E)
                  : const Color(0xFFEDF0F4),
            ),
            const SizedBox(height: 4),
            _infoAction(
              icon: Icons.history_rounded,
              text: '聊天记录',
              color: Yx.accent(context),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        ChatHistoryPage(app: widget.app, chat: chat),
                  ),
                );
              },
            ),
            _infoAction(
              icon: Icons.delete_outline,
              text: '删除该对话',
              color: Yx.dim(context),
              onTap: () => _confirmClear(chat),
            ),
            _infoAction(
              icon: Icons.person_remove_outlined,
              text: '删除好友',
              color: const Color(0xFFE08A00),
              onTap: () => _confirmRemoveFriend(chat),
            ),
            _infoAction(
              icon: _blockedByMe ? Icons.lock_open_rounded : Icons.block,
              text: _blockedByMe ? '解除拉黑' : '拉黑对方',
              color: _blockedByMe
                  ? Yx.accent(context)
                  : const Color(0xFFE5484D),
              onTap: () =>
                  _blockedByMe ? _confirmUnblock(chat) : _confirmBlock(chat),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoAction({
    required IconData icon,
    required String text,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        child: Row(
          children: [
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 8),
            Text(
              text,
              style: TextStyle(
                fontSize: 13.5,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 统一确认框：危险动作都过这一道
  Future<bool> _confirm({
    required String title,
    required String content,
    required String okText,
    bool danger = false,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: content.isEmpty
            ? null
            : Text(content, style: const TextStyle(height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: danger ? const Color(0xFFE5484D) : kBrand,
              foregroundColor: danger ? Colors.white : const Color(0xFF0E1621),
            ),
            onPressed: () => Navigator.pop(c, true),
            child: Text(okText),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 删除对话：普通会话是真的删（含对象存储），公告频道只是从列表里收起
  Future<void> _confirmClear(Chat chat) async {
    final team = chat.type == 'broadcast';
    final ok = await _confirm(
      title: team ? '把这个频道从列表里收起来？' : '确认删除该对话吗？',
      content: team
          ? '频道里的记录不会删。下次登录，或者管理员发新消息，它会自己回来。'
          : '对话和里面的文字、图片、视频、文件都会彻底删除，对方那边也会消失，删了找不回来。',
      okText: team ? '收起来' : '彻底删除',
      danger: true,
    );
    if (!ok) return;
    try {
      await widget.app.deleteChat(chat.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      _toast('删除失败，稍后再试');
    }
  }

  Future<void> _confirmRemoveFriend(Chat chat) async {
    final peer = chat.peer;
    if (peer == null) return;
    final ok = await _confirm(
      title: '删除好友',
      content: '删除后你们互相发不了消息、打不通电话，这段对话在两个人那边都会一起删掉。可以重新加回来。',
      okText: '删除',
      danger: true,
    );
    if (!ok) return;
    try {
      await widget.app.removeFriend(peer.id);
      if (!mounted) return;
      setState(() => _showInfo = false);
      _toast('好友已删除');
    } catch (e) {
      _toast('删除失败，稍后再试');
    }
  }

  /// 问一次关系：我到底有没有拉黑对方，按钮得按真实状态显示
  Future<void> _loadRelation() async {
    final peer = _chat.peer;
    if (peer == null) return;
    try {
      final d = await widget.app.api.friendRelation(peer.id);
      if (!mounted) return;
      setState(() => _blockedByMe = d['blocked_by_me'] == true);
    } catch (_) {}
  }

  Future<void> _confirmUnblock(Chat chat) async {
    final peer = chat.peer;
    if (peer == null) return;
    final ok = await _confirm(
      title: '解除拉黑',
      content: '解除后你们恢复好友关系，可以正常聊天、通话。',
      okText: '解除',
    );
    if (!ok) return;
    try {
      await widget.app.unblockUser(peer.id);
      if (!mounted) return;
      setState(() {
        _blockedByMe = false;
        _showInfo = false;
      });
      _toast('已解除拉黑');
    } catch (e) {
      _toast('操作失败，稍后再试');
    }
  }

  Future<void> _confirmBlock(Chat chat) async {
    final peer = chat.peer;
    if (peer == null) return;
    final ok = await _confirm(
      title: '拉黑对方',
      content: '拉黑后对方再也发不了消息、打不进电话，好友关系也会解除。',
      okText: '拉黑',
      danger: true,
    );
    if (!ok) return;
    try {
      await widget.app.blockUser(peer.id);
      if (!mounted) return;
      setState(() {
        _blockedByMe = true;
        _showInfo = false;
      });
      _toast('已拉黑，对方发不出消息了');
    } catch (e) {
      _toast('操作失败，稍后再试');
    }
  }

  Widget _infoTag(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Yx.dark(context)
            ? kBrand.withValues(alpha: 0.14)
            : const Color(0xFFEFF7D9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          color: Yx.accent(context),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 一张白纸：圆角矩形 + 右上角折角
class _PaperPainter extends CustomPainter {
  final Color paper;
  final Color fold;
  final Color edge;
  const _PaperPainter({
    required this.paper,
    required this.fold,
    required this.edge,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const r = 5.0;
    final corner = size.width * 0.30;
    final body = Path()
      ..moveTo(r, 0)
      ..lineTo(size.width - corner, 0)
      ..lineTo(size.width, corner)
      ..lineTo(size.width, size.height - r)
      ..quadraticBezierTo(size.width, size.height, size.width - r, size.height)
      ..lineTo(r, size.height)
      ..quadraticBezierTo(0, size.height, 0, size.height - r)
      ..lineTo(0, r)
      ..quadraticBezierTo(0, 0, r, 0)
      ..close();
    canvas.drawPath(body, Paint()..color = paper);
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = edge,
    );

    // 折角
    final tri = Path()
      ..moveTo(size.width - corner, 0)
      ..lineTo(size.width - corner, corner)
      ..lineTo(size.width, corner)
      ..close();
    canvas.drawPath(tri, Paint()..color = fold);

    // 两条淡淡的横线，像纸上的字
    final line = Paint()
      ..color = const Color(0xFFB7C2CE).withValues(alpha: 0.55)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(9, size.height * 0.30),
      Offset(size.width - 9, size.height * 0.30),
      line,
    );
    canvas.drawLine(
      Offset(9, size.height * 0.42),
      Offset(size.width - 15, size.height * 0.42),
      line,
    );
  }

  @override
  bool shouldRepaint(covariant _PaperPainter old) =>
      old.paper != paper || old.fold != fold || old.edge != edge;
}
