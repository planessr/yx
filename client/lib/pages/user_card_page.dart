import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../utils/time_text.dart';
import '../widgets/add_friend_dialog.dart';
import '../widgets/user_avatar.dart';
import '../widgets/yx_toast.dart';
import 'chat_history_page.dart';
import 'chat_page.dart';

/// 资料卡顶部的头像 + 名字 + 标签，单独拎出来给「添加朋友」页复用
class UserProfileHeader extends StatelessWidget {
  final User user;
  final bool showOnline;
  final List<String> extraTags;

  const UserProfileHeader({
    super.key,
    required this.user,
    this.showOnline = true,
    this.extraTags = const [],
  });

  static String genderText(String g) {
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

  List<String> _tags() {
    final out = <String>[];
    if (user.age > 0) out.add('${user.age} 岁');
    if (user.region.isNotEmpty) out.add(user.region);
    final g = genderText(user.gender);
    if (g.isNotEmpty) out.add(g);
    out.addAll(extraTags);
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final tags = _tags();
    final hasRemark = user.remark.isNotEmpty;
    return Column(
      children: [
        UserAvatar(
          name: user.nickname,
          id: user.id,
          size: 96,
          avatar: user.avatar,
          online: user.online,
          showOnlineDot: showOnline,
        ),
        const SizedBox(height: 14),
        Text(
          user.displayName,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w700,
            color: Yx.fg(context),
          ),
        ),
        if (hasRemark && user.remark != user.nickname) ...[
          const SizedBox(height: 4),
          Text(
            '昵称：${user.nickname}',
            style: TextStyle(fontSize: 13, color: Yx.dim(context)),
          ),
        ],
        const SizedBox(height: 4),
        Text(
          '@${user.username}',
          style: TextStyle(fontSize: 13.5, color: Yx.dim(context)),
        ),
        if (tags.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: tags.map((t) => _tag(context, t)).toList(),
          ),
        ],
        if (showOnline) ...[
          const SizedBox(height: 12),
          Text(
            lastSeenText(user.lastSeen, user.online),
            style: TextStyle(fontSize: 12, color: Yx.dim(context)),
          ),
        ],
      ],
    );
  }

  Widget _tag(BuildContext context, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Yx.dark(context)
            ? kBrand.withValues(alpha: 0.14)
            : const Color(0xFFEFF7D9),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: Yx.accent(context),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 用户资料卡：点聊天头像、点通讯录好友、搜到的人，都弹这一页。
/// 好友：底部三个卡片（发送消息 / 语音通话 / 视频通话），右上角三点做管理操作。
/// 非好友：只展示资料 + 底部一个「发起好友申请」（从添加朋友来叫「添加好友」）。
class UserCardPage extends StatefulWidget {
  final AppState app;
  final User user;

  /// 从「添加朋友」页搜到的人进来：未成为好友时按钮叫「添加好友」，并标一个「可添加」
  final bool addFlow;

  const UserCardPage({
    super.key,
    required this.app,
    required this.user,
    this.addFlow = false,
  });

  @override
  State<UserCardPage> createState() => _UserCardPageState();
}

class _UserCardPageState extends State<UserCardPage> {
  late User _u;
  bool _isFriend = false;
  bool _blockedByMe = false;
  bool _blockedMe = false;
  bool _sent = false;
  bool _busy = false;
  bool _relationLoaded = false;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _u = widget.user;
    // 先用本地好友列表兜底，随后再用服务端关系校准
    final local = app.friends.where((f) => f.id == _u.id);
    if (local.isNotEmpty) {
      _isFriend = true;
      if (local.first.remark.isNotEmpty || _u.remark.isEmpty) {
        _u = _u.copyWith(remark: local.first.remark);
      }
    }
    _loadRelation();
  }

  Future<void> _loadRelation() async {
    try {
      final d = await app.api.friendRelation(_u.id);
      if (!mounted) return;
      setState(() {
        _isFriend = d['friend'] == true;
        _blockedByMe = d['blocked_by_me'] == true;
        _blockedMe = d['blocked_me'] == true;
        final rk = (d['remark'] ?? '').toString();
        if (rk.isNotEmpty) _u = _u.copyWith(remark: rk);
        _relationLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _relationLoaded = true);
    }
  }

  void _toast(String s) => yxToast(context, s);

  // ---------- 好友：三个卡片 ----------

  Future<void> _openChat() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final chat = await app.startDirectChat(_u);
      if (!mounted) return;
      setState(() => _busy = false);
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatPage(app: app, chat: chat),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('打开对话失败，稍后再试');
    }
  }

  void _voiceCall() {
    if (!app.realtimeConnected) {
      _toast('还没连上服务器，稍等一下再打');
      return;
    }
    if (app.call.inCall || app.vcall.inCall) {
      _toast('你已经在一通电话里了');
      return;
    }
    app.call.start(_u.id, _u.displayName);
  }

  Future<void> _videoCall() async {
    if (!app.realtimeConnected) {
      _toast('还没连上服务器，稍等一下再打');
      return;
    }
    if (app.call.inCall || app.vcall.inCall) {
      _toast('你已经在一通电话里了');
      return;
    }
    await app.vcall.start(_u.id, _u.displayName);
    final why = app.vcall.endReason;
    if (why.isNotEmpty && mounted) _toast(why);
  }

  // ---------- 三点菜单里的操作 ----------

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

  Future<void> _openHistory() async {
    Chat? chat;
    for (final c in app.chats) {
      if (c.peer?.id == _u.id) {
        chat = c;
        break;
      }
    }
    try {
      chat ??= await app.startDirectChat(_u);
    } catch (_) {
      if (mounted) _toast('暂时打不开聊天记录');
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatHistoryPage(app: app, chat: chat!),
      ),
    );
  }

  Future<void> _editRemark() async {
    final ctl = TextEditingController(text: _u.remark);
    final res = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('添加备注', style: TextStyle(fontSize: 17)),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLength: 20,
          decoration: InputDecoration(hintText: '给 ${_u.nickname} 起个备注名'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: kBrand,
              foregroundColor: const Color(0xFF0E1621),
            ),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (res == null) return;
    try {
      await app.setFriendRemark(_u.id, res);
      if (!mounted) return;
      setState(() => _u = _u.copyWith(remark: res));
      _toast(res.isEmpty ? '备注已清除' : '备注已保存');
    } catch (e) {
      if (!mounted) return;
      _toast('保存失败，稍后再试');
    }
  }

  Future<void> _removeFriend() async {
    final ok = await _confirm(
      title: '删除好友',
      content: '删除后你们互相发不了消息、打不通电话，这段对话在两个人那边都会一起删掉。可以重新加回来。',
      okText: '删除',
      danger: true,
    );
    if (!ok) return;
    try {
      await app.removeFriend(_u.id);
      if (!mounted) return;
      _toast('好友已删除');
      Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) _toast('删除失败，稍后再试');
    }
  }

  Future<void> _block() async {
    final ok = await _confirm(
      title: '拉黑对方',
      content: '拉黑后对方再也发不了消息、打不进电话，好友关系也会解除。',
      okText: '拉黑',
      danger: true,
    );
    if (!ok) return;
    try {
      await app.blockUser(_u.id);
      if (!mounted) return;
      setState(() {
        _blockedByMe = true;
        _isFriend = false;
      });
      _toast('已拉黑，对方发不出消息了');
    } catch (e) {
      if (mounted) _toast('操作失败，稍后再试');
    }
  }

  Future<void> _unblock() async {
    final ok = await _confirm(
      title: '解除拉黑',
      content: '解除后你们恢复好友关系，可以正常聊天、通话。',
      okText: '解除',
    );
    if (!ok) return;
    try {
      await app.unblockUser(_u.id);
      if (!mounted) return;
      setState(() {
        _blockedByMe = false;
        _isFriend = true;
      });
      await app.loadFriends();
      if (!mounted) return;
      _toast('已解除拉黑');
    } catch (e) {
      if (mounted) _toast('操作失败，稍后再试');
    }
  }

  void _openMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        Widget item({
          required IconData icon,
          required String text,
          required Color color,
          required VoidCallback onTap,
        }) {
          return Material(
            color: Yx.card(ctx),
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                Navigator.pop(ctx);
                // 等菜单收完再执行
                Future.delayed(const Duration(milliseconds: 120), onTap);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 15,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Yx.line(ctx), width: 0.7),
                ),
                child: Row(
                  children: [
                    Icon(icon, size: 20, color: color),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        text,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return SafeArea(
          top: false,
          child: Container(
            decoration: BoxDecoration(
              color: Yx.bubbleIn(ctx),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Yx.line(ctx),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 14),
                if (_isFriend) ...[
                  item(
                    icon: Icons.history_rounded,
                    text: '聊天记录',
                    color: Yx.accent(ctx),
                    onTap: _openHistory,
                  ),
                  const SizedBox(height: 8),
                  item(
                    icon: Icons.edit_rounded,
                    text: '添加备注',
                    color: Yx.fg(ctx),
                    onTap: _editRemark,
                  ),
                  const SizedBox(height: 8),
                  item(
                    icon: Icons.person_remove_alt_1_rounded,
                    text: '删除好友',
                    color: const Color(0xFFE8A33D),
                    onTap: _removeFriend,
                  ),
                  const SizedBox(height: 8),
                ],
                // 拉黑 / 解除拉黑 二合一：同一个按钮，状态不同字和动作不同
                item(
                  icon: _blockedByMe
                      ? Icons.lock_open_rounded
                      : Icons.block_rounded,
                  text: _blockedByMe ? '解除拉黑' : '拉黑对方',
                  color: _blockedByMe
                      ? const Color(0xFF30C48D)
                      : const Color(0xFFE5484D),
                  onTap: _blockedByMe ? _unblock : _block,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ---------- 非好友：发起好友申请 ----------

  Future<void> _apply() async {
    if (_sent || _busy) return;
    final msg = await showAddFriendDialog(context, _u.nickname);
    if (msg == null) return;
    setState(() => _busy = true);
    try {
      final auto = await app.addFriend(_u.id, msg);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (auto) {
          _isFriend = true;
        } else {
          _sent = true;
        }
      });
      _toast(auto ? '已经是好友了，直接聊吧' : '申请已发送，等对方同意');
      if (auto) await app.loadFriends();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final s = e.toString();
      _toast(s.contains('好友') || s.contains('申请') ? s : '发送失败，稍后再试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFriend = _isFriend;
    return Scaffold(
      appBar: AppBar(
        title: const Text('资料卡'),
        actions: [
          if (isFriend || _blockedByMe)
            IconButton(
              tooltip: '更多',
              icon: const Icon(Icons.more_horiz_rounded),
              onPressed: _openMenu,
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 26, 18, 28),
          children: [
            Container(
              decoration: BoxDecoration(
                color: Yx.card(context),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Yx.line(context), width: 0.7),
              ),
              padding: const EdgeInsets.fromLTRB(16, 26, 16, 24),
              child: UserProfileHeader(
                user: _u,
                extraTags: [
                  if (!isFriend && !_sent && !_blockedMe) '可添加',
                  if (!isFriend && _sent) '已申请',
                  if (_blockedMe) '已拉黑你',
                ],
              ),
            ),
            const SizedBox(height: 18),
            if (isFriend) ...[
              Row(
                children: [
                  Expanded(
                    child: _actionCard(
                      context,
                      icon: Icons.chat_bubble_rounded,
                      label: '发送消息',
                      color: Yx.accent(context),
                      onTap: _openChat,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _actionCard(
                      context,
                      icon: Icons.call_rounded,
                      label: '语音通话',
                      color: const Color(0xFF30C48D),
                      onTap: _voiceCall,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _actionCard(
                      context,
                      icon: Icons.videocam_rounded,
                      label: '视频通话',
                      color: const Color(0xFF3FA9C9),
                      onTap: _videoCall,
                    ),
                  ),
                ],
              ),
            ] else if (_blockedByMe) ...[
              FilledButton.icon(
                onPressed: _unblock,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF30C48D),
                  foregroundColor: Colors.white,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.lock_open_rounded, size: 19),
                label: const Text(
                  '解除拉黑',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 10),
              Center(
                child: Text(
                  '你已把对方拉黑，解除后才能重新加好友',
                  style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
                ),
              ),
            ] else ...[
              FilledButton.icon(
                onPressed: (_sent || _busy || _blockedMe) ? null : _apply,
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: const Color(0xFF0E1621),
                  disabledBackgroundColor: Yx.chip(context),
                  disabledForegroundColor: Yx.dim(context),
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: Icon(
                  _sent
                      ? Icons.hourglass_top_rounded
                      : Icons.person_add_alt_1_rounded,
                  size: 19,
                ),
                label: Text(
                  _sent ? '已申请' : (widget.addFlow ? '添加好友' : '发起好友申请'),
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_relationLoaded && _blockedMe) ...[
                const SizedBox(height: 10),
                Center(
                  child: Text(
                    '对方把你拉黑了，暂时加不了',
                    style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _actionCard(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Yx.card(context),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Yx.line(context), width: 0.7),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 25, color: color),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Yx.fg(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
