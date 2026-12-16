import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../utils/time_text.dart';
import '../widgets/user_avatar.dart';
import '../widgets/yx_toast.dart';
import 'add_friend_page.dart';
import 'user_card_page.dart';

/// 新的朋友：好友申请 + 全部历史记录（别人申请我的、我申请别人的）
class FriendRequestsPage extends StatefulWidget {
  final AppState app;
  const FriendRequestsPage({super.key, required this.app});

  @override
  State<FriendRequestsPage> createState() => _FriendRequestsPageState();
}

class _FriendRequestsPageState extends State<FriendRequestsPage> {
  bool _loading = false;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.addListener(_onApp);
    _refresh();
  }

  @override
  void dispose() {
    app.removeListener(_onApp);
    super.dispose();
  }

  void _onApp() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    await app.loadFriendHistory();
    await app.loadFriendRequests();
    await app.loadFriends();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _respond(FriendRequest r, bool accept) async {
    try {
      await app.respondFriend(r.id, accept);
      if (!mounted) return;
      yxToast(context, accept ? '已同意，现在可以聊天了' : '已拒绝');
    } catch (e) {
      if (!mounted) return;
      yxToast(context, '操作失败，稍后再试');
    }
  }

  void _openCard(User u) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserCardPage(app: app, user: u),
      ),
    );
  }

  Future<void> _goAdd() async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => AddFriendPage(app: app)));
    _refresh();
  }

  String _timeText(FriendRequest r) {
    final ts = r.updatedAt > 0 ? r.updatedAt : r.createdAt;
    return chatListTime(ts);
  }

  String? _statusText(FriendRequest r, bool outgoing) {
    switch (r.status) {
      case 'accepted':
        return '已同意';
      case 'rejected':
        return outgoing ? '对方已拒绝' : '已拒绝';
      case 'pending':
        return outgoing ? '等待对方同意' : null;
      default:
        return r.status;
    }
  }

  @override
  Widget build(BuildContext context) {
    final meId = app.me?.id ?? 0;
    final list = app.friendHistory;
    final pendingCount = app.friendRequests.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('新的朋友'),
        actions: [
          IconButton(
            tooltip: '添加朋友',
            icon: const Icon(Icons.person_add_alt_1_rounded),
            onPressed: _goAdd,
          ),
        ],
      ),
      body: RefreshIndicator(
        color: kBrand,
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            if (_loading)
              const LinearProgressIndicator(minHeight: 2, color: kBrand),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
              child: Text(
                pendingCount > 0
                    ? '新的朋友 · 待处理 $pendingCount'
                    : '新的朋友 · 共 ${list.length} 条记录',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF9AA3AF),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (list.isEmpty && !_loading)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 60, 24, 40),
                child: Column(
                  children: [
                    const Icon(
                      Icons.people_outline_rounded,
                      size: 44,
                      color: Color(0xFF9AA3AF),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '还没有好友申请记录',
                      style: TextStyle(fontSize: 14, color: Color(0xFF9AA3AF)),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _goAdd,
                      icon: const Icon(
                        Icons.person_add_alt_1_rounded,
                        size: 18,
                      ),
                      label: const Text('添加朋友'),
                    ),
                  ],
                ),
              )
            else
              ...list.map((r) => _item(context, r, meId)),
          ],
        ),
      ),
    );
  }

  Widget _item(BuildContext context, FriendRequest r, int meId) {
    final p = r.peer;
    final outgoing = r.outgoingFrom(meId);
    final pendingIncoming = !outgoing && r.status == 'pending';
    final status = _statusText(r, outgoing);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: p == null ? null : () => _openCard(p),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Yx.line(context), width: 0.7),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                UserAvatar(
                  name: p?.nickname ?? '?',
                  id: p?.id ?? 0,
                  size: 46,
                  avatar: p?.avatar ?? '',
                  online: p?.online ?? false,
                  showOnlineDot: p != null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              p?.displayName ?? '未知用户',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w600,
                                color: Yx.fg(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _timeText(r),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Yx.dim(context),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        (outgoing ? '我发出的申请' : '申请添加你为好友') +
                            (r.message.isEmpty ? '' : '：${r.message}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Yx.dim(context),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (pendingIncoming) ...[
                  FilledButton(
                    onPressed: () => _respond(r, true),
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      foregroundColor: const Color(0xFF0E1621),
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text(
                      '同意',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '拒绝',
                    onPressed: () => _respond(r, false),
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: Color(0xFF9AA3AF),
                    ),
                  ),
                ] else if (status != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Yx.chip(context),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: r.status == 'accepted'
                            ? Yx.accent(context)
                            : Yx.dim(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
