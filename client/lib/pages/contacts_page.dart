import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/user_avatar.dart';
import 'chat_page.dart';

class ContactsPage extends StatefulWidget {
  final AppState app;
  final bool focusSearch;
  const ContactsPage({super.key, required this.app, this.focusSearch = false});

  @override
  State<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends State<ContactsPage> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  List<User> _results = [];
  bool _loading = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    if (widget.focusSearch) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
    }
    _doSearch('');
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _doSearch(String q) async {
    setState(() {
      _loading = true;
      _hint = null;
    });
    try {
      final list = await widget.app.searchUsers(q);
      setState(() {
        _results = list;
        if (list.isEmpty) _hint = q.isEmpty ? '还没有其他人注册' : '没有找到这个用户';
      });
    } catch (e) {
      setState(() {
        _results = [];
        _hint = e.toString();
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 正在打开，挡住连点，否则会一口气压进去好几个一样的页面
  bool _opening = false;

  Future<void> _open(User u) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final chat = await widget.app.startDirectChat(u);
      if (!mounted) return;
      setState(() => _opening = false);
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ChatPage(app: widget.app, chat: chat)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _opening = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('通讯录'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _doSearch(_search.text.trim()),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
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
                      onSubmitted: (v) => _doSearch(v.trim()),
                      onChanged: (v) {
                        setState(() {});
                        if (v.trim().isEmpty) _doSearch('');
                      },
                      decoration: const InputDecoration(
                        hintText: '搜索用户名或昵称',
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
          if (_loading || _opening)
            const LinearProgressIndicator(minHeight: 2, color: kBrand),
          Expanded(
            child: _hint != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _hint!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 14, color: Color(0xFF9AA3AF)),
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, __) => const Divider(indent: 72),
                    itemBuilder: (context, i) {
                      final u = _results[i];
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                        leading: UserAvatar(name: u.nickname, id: u.id, size: 46),
                        title: Text(
                          u.nickname,
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500),
                        ),
                        subtitle: Text(
                          '@${u.username}',
                          style: const TextStyle(fontSize: 13, color: Color(0xFF8A939F)),
                        ),
                        trailing: const Icon(Icons.chat_bubble_outline_rounded, size: 20, color: kBrand),
                        onTap: () => _open(u),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}