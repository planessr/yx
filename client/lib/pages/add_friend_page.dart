import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/add_friend_dialog.dart';
import '../widgets/yx_toast.dart';
import 'user_card_page.dart';

/// 添加朋友：必须输入完整用户名，完全匹配才弹出对方的名片
class AddFriendPage extends StatefulWidget {
  final AppState app;
  const AddFriendPage({super.key, required this.app});

  @override
  State<AddFriendPage> createState() => _AddFriendPageState();
}

class _AddFriendPageState extends State<AddFriendPage> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;

  User? _match;
  bool _loading = false;
  String? _hint;
  final Set<int> _sent = {};
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _doSearch(String q) async {
    final kw = q.trim();
    if (kw.isEmpty) {
      if (!mounted) return;
      setState(() {
        _match = null;
        _hint = null;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _hint = null;
    });
    try {
      final list = await widget.app.searchUsers(kw);
      if (!mounted) return;
      // 双保险：只认用户名完全一样的那一个
      User? hit;
      for (final u in list) {
        if (u.id != widget.app.me?.id && u.username == kw) {
          hit = u;
          break;
        }
      }
      setState(() {
        _match = hit;
        if (hit == null) _hint = '没找到这个用户名，要输入完整的用户名';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _match = null;
        _hint = '搜索失败，稍后再试';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _doSearch(v));
  }

  Future<void> _add(User u) async {
    if (_sent.contains(u.id) || _sending) return;
    final msg = await showAddFriendDialog(context, u.nickname);
    if (msg == null) return;
    setState(() => _sending = true);
    try {
      final auto = await widget.app.addFriend(u.id, msg);
      if (!mounted) return;
      if (!auto) setState(() => _sent.add(u.id));
      yxToast(context, auto ? '已经是好友了，直接聊吧' : '申请已发送，等对方同意');
      if (auto) await widget.app.loadFriends();
    } catch (e) {
      if (!mounted) return;
      final s = e.toString();
      if (!s.contains('申请')) setState(() => _sent.add(u.id));
      yxToast(context, s.contains('好友') || s.contains('申请') ? s : '发送失败，稍后再试');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  bool _isFriend(int id) => widget.app.friends.any((f) => f.id == id);

  void _openCard(User u) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserCardPage(app: widget.app, user: u, addFlow: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = _match;
    return Scaffold(
      appBar: AppBar(title: const Text('添加朋友')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Container(
              height: 42,
              decoration: BoxDecoration(
                color: Yx.chip(context),
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  const Icon(
                    Icons.search_rounded,
                    size: 20,
                    color: Color(0xFF9AA3AF),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _search,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      onChanged: (v) {
                        setState(() {});
                        _onChanged(v);
                      },
                      onSubmitted: _doSearch,
                      decoration: const InputDecoration(
                        hintText: '输入完整的用户名',
                        hintStyle: TextStyle(
                          fontSize: 14,
                          color: Color(0xFF9AA3AF),
                        ),
                        border: InputBorder.none,
                        isDense: true,
                      ),
                      style: const TextStyle(fontSize: 14),
                    ),
                  ),
                  if (_search.text.isNotEmpty)
                    GestureDetector(
                      onTap: () {
                        _search.clear();
                        _doSearch('');
                        setState(() {});
                      },
                      child: const Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: Color(0xFF9AA3AF),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_loading)
            const LinearProgressIndicator(minHeight: 2, color: kBrand),
          Expanded(
            child: m != null
                ? _resultCard(context, m)
                : Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _hint ?? '输入完整用户名，搜到人就能加',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFF9AA3AF),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _resultCard(BuildContext context, User u) {
    final friend = _isFriend(u.id);
    final sent = _sent.contains(u.id);
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 26, 18, 28),
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openCard(u),
          child: Container(
            decoration: BoxDecoration(
              color: Yx.card(context),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Yx.line(context), width: 0.7),
            ),
            padding: const EdgeInsets.fromLTRB(16, 26, 16, 24),
            child: Column(
              children: [
                UserProfileHeader(
                  user: u,
                  extraTags: [
                    if (!friend && !sent) '可添加',
                    if (!friend && sent) '已申请',
                    if (friend) '已是好友',
                  ],
                ),
                const SizedBox(height: 20),
                if (friend)
                  FilledButton.icon(
                    onPressed: () => _openCard(u),
                    style: FilledButton.styleFrom(
                      backgroundColor: Yx.chip(context),
                      foregroundColor: Yx.fg(context),
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.person_rounded, size: 19),
                    label: const Text(
                      '已是好友，查看资料卡',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                else if (sent)
                  FilledButton.icon(
                    onPressed: null,
                    style: FilledButton.styleFrom(
                      backgroundColor: Yx.chip(context),
                      foregroundColor: Yx.dim(context),
                      disabledBackgroundColor: Yx.chip(context),
                      disabledForegroundColor: Yx.dim(context),
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.hourglass_top_rounded, size: 19),
                    label: const Text(
                      '已申请，等对方同意',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: _sending ? null : () => _add(u),
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      foregroundColor: const Color(0xFF0E1621),
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 19),
                    label: const Text(
                      '添加好友',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  '点名片可以看完整资料',
                  style: TextStyle(fontSize: 12, color: Yx.dim(context)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
