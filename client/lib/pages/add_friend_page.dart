import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/user_avatar.dart';

/// 添加朋友：输入用户名搜人，发申请等对方同意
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

  List<User> _results = [];
  bool _loading = false;
  String? _hint;
  final Set<int> _sent = {};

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
      setState(() {
        _results = [];
        _hint = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _hint = null;
    });
    try {
      final list = await widget.app.searchUsers(kw);
      setState(() {
        _results = list.where((u) => u.id != widget.app.me?.id).toList();
        if (_results.isEmpty) _hint = '没找到这个用户名';
      });
    } catch (e) {
      setState(() {
        _results = [];
        _hint = '搜索失败，稍后再试';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _doSearch(v));
  }

  Future<void> _add(User u) async {
    if (_sent.contains(u.id)) return;
    final msg = await showDialog<String>(
      context: context,
      builder: (_) => _MsgDialog(name: u.nickname),
    );
    if (msg == null) return;
    setState(() => _sent.add(u.id));
    try {
      final auto = await widget.app.addFriend(u.id, msg);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(auto ? '已经是好友了，直接聊吧' : '申请已发送，等对方同意')),
      );
      if (auto) await widget.app.loadFriends();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sent.remove(u.id));
      final s = e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(s.contains('好友') ? s : '发送失败，稍后再试')),
      );
    }
  }

  bool _isFriend(int id) => widget.app.friends.any((f) => f.id == id);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('添加朋友')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Container(
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xFFF2F4F7),
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  const Icon(Icons.search_rounded, size: 20, color: Color(0xFF9AA3AF)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _search,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      onChanged: _onChanged,
                      onSubmitted: _doSearch,
                      decoration: const InputDecoration(
                        hintText: '输入对方的用户名',
                        hintStyle: TextStyle(fontSize: 14, color: Color(0xFF9AA3AF)),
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
                      child: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF9AA3AF)),
                    ),
                ],
              ),
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2, color: kBrand),
          Expanded(
            child: _hint != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_hint!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 14, color: Color(0xFF9AA3AF))),
                    ),
                  )
                : _results.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('输入完整用户名，搜到人就能加',
                              style: TextStyle(fontSize: 14, color: Color(0xFF9AA3AF))),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _results.length,
                        separatorBuilder: (_, __) => const Divider(indent: 72),
                        itemBuilder: (context, i) {
                          final u = _results[i];
                          final friend = _isFriend(u.id);
                          final sent = _sent.contains(u.id);
                          return ListTile(
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                            leading: UserAvatar(name: u.nickname, id: u.id, size: 46, avatar: u.avatar),
                            title: Text(u.nickname,
                                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500)),
                            subtitle: Text('@${u.username}',
                                style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F))),
                            trailing: friend
                                ? const Text('已是好友',
                                    style: TextStyle(fontSize: 13, color: Color(0xFF9AA3AF)))
                                : sent
                                    ? const Text('已申请',
                                        style: TextStyle(fontSize: 13, color: Color(0xFF9AA3AF)))
                                    : FilledButton(
                                        onPressed: () => _add(u),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: kBrand,
                                          foregroundColor: const Color(0xFF0E1621),
                                          minimumSize: const Size(0, 34),
                                          padding: const EdgeInsets.symmetric(horizontal: 16),
                                        ),
                                        child: const Text('添加', style: TextStyle(fontSize: 13.5)),
                                      ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class _MsgDialog extends StatefulWidget {
  final String name;
  const _MsgDialog({required this.name});

  @override
  State<_MsgDialog> createState() => _MsgDialogState();
}

class _MsgDialogState extends State<_MsgDialog> {
  final _c = TextEditingController(text: '我是');

  @override
  void initState() {
    super.initState();
    _c.selection = TextSelection.collapsed(offset: _c.text.length);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('加 ${widget.name} 为好友', style: const TextStyle(fontSize: 17)),
      content: TextField(
        controller: _c,
        autofocus: true,
        maxLength: 40,
        maxLines: 2,
        minLines: 1,
        decoration: const InputDecoration(hintText: '说一句，让对方知道你是谁'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_c.text.trim()),
          style: FilledButton.styleFrom(backgroundColor: kBrand, foregroundColor: const Color(0xFF0E1621)),
          child: const Text('发送'),
        ),
      ],
    );
  }
}