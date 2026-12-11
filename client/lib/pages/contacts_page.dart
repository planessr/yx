import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/user_avatar.dart';
import 'add_friend_page.dart';
import 'chat_page.dart';

/// 通讯录：只显示好友，加人走右上角加号
class ContactsPage extends StatefulWidget {
  final AppState app;
  const ContactsPage({super.key, required this.app});

  @override
  State<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends State<ContactsPage> {
  bool _loading = false;

  /// 正在打开，挡住连点，否则会一口气压进去好几个一样的页面
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_onApp);
    _refresh();
  }

  @override
  void dispose() {
    widget.app.removeListener(_onApp);
    super.dispose();
  }

  void _onApp() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    await widget.app.loadFriends();
    await widget.app.loadFriendRequests();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(User u) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final chat = await widget.app.startDirectChat(u);
      if (!mounted) return;
      setState(() => _opening = false);
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatPage(app: widget.app, chat: chat),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _opening = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  Future<void> _goAddFriend() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => AddFriendPage(app: widget.app)));
    _refresh();
  }

  Future<void> _respond(FriendRequest r, bool accept) async {
    try {
      await widget.app.respondFriend(r.id, accept);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final friends = widget.app.friends;
    final reqs = widget.app.friendRequests;

    return Scaffold(
      appBar: AppBar(
        title: const Text('通讯录'),
        actions: [
          IconButton(
            tooltip: '添加朋友',
            icon: const Icon(Icons.person_add_alt_1_rounded),
            onPressed: _goAddFriend,
          ),
        ],
      ),
      body: RefreshIndicator(
        color: kBrand,
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            // 新的朋友
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
              child: Material(
                color: Yx.card(context),
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Yx.line(context), width: 0.7),
                  ),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 2,
                    ),
                    leading: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: Yx.accent(context).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(
                        Icons.person_add_alt_1_rounded,
                        color: Yx.accent(context),
                        size: 23,
                      ),
                    ),
                    title: const Text(
                      '新的朋友',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    trailing: reqs.isEmpty
                        ? const Icon(
                            Icons.chevron_right_rounded,
                            color: Color(0xFFC4CBD4),
                          )
                        : Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF04438),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${reqs.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                    onTap: () async {
                      await showModalBottomSheet(
                        context: context,
                        backgroundColor: Colors.transparent,
                        builder: (_) => _RequestSheet(
                          app: widget.app,
                          requests: reqs,
                          onAccept: (r) => _respond(r, true),
                          onReject: (r) => _respond(r, false),
                        ),
                      );
                      _refresh();
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (_loading)
              const LinearProgressIndicator(minHeight: 2, color: kBrand),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(
                friends.isEmpty ? '还没有好友' : '好友 · ${friends.length}',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF9AA3AF),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (friends.isEmpty && !_loading)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 40),
                child: Column(
                  children: [
                    const Text(
                      '点右上角的加号，搜索对方的用户名就能添加',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: Color(0xFF9AA3AF)),
                    ),
                    const SizedBox(height: 18),
                    OutlinedButton.icon(
                      onPressed: _goAddFriend,
                      icon: const Icon(
                        Icons.person_add_alt_1_rounded,
                        size: 18,
                      ),
                      label: const Text('添加朋友'),
                    ),
                  ],
                ),
              ),
            ...friends.map(
              (u) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 3,
                ),
                child: Material(
                  color: Yx.card(context),
                  borderRadius: BorderRadius.circular(16),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: _opening ? null : () => _open(u),
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Yx.line(context), width: 0.7),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          UserAvatar(
                            name: u.nickname,
                            id: u.id,
                            size: 46,
                            avatar: u.avatar,
                            online: u.online,
                            showOnlineDot: true,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  u.nickname,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: Yx.fg(context),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '@${u.username}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: Yx.dim(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_opening)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 20,
                              color: Yx.accent(context),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RequestSheet extends StatelessWidget {
  final AppState app;
  final List<FriendRequest> requests;
  final void Function(FriendRequest) onAccept;
  final void Function(FriendRequest) onReject;

  const _RequestSheet({
    required this.app,
    required this.requests,
    required this.onAccept,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Yx.card(context),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFE3E7ED),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            '新的朋友',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          if (requests.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Text(
                '没有待处理的申请',
                style: TextStyle(fontSize: 14, color: Color(0xFF9AA3AF)),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: requests.length,
                separatorBuilder: (_, __) => const Divider(height: 16),
                itemBuilder: (context, i) {
                  final r = requests[i];
                  final p = r.peer;
                  return Row(
                    children: [
                      UserAvatar(
                        name: p?.nickname ?? '?',
                        id: p?.id ?? 0,
                        size: 44,
                        avatar: p?.avatar ?? '',
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p?.nickname ?? '未知用户',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            if (r.message.isNotEmpty)
                              Text(
                                r.message,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF8A939F),
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          onAccept(r);
                          Navigator.of(context).pop();
                        },
                        child: const Text('同意'),
                      ),
                      IconButton(
                        onPressed: () {
                          onReject(r);
                          Navigator.of(context).pop();
                        },
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: Color(0xFF9AA3AF),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
