import 'package:flutter/material.dart';
import 'package:lpinyin/lpinyin.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/user_avatar.dart';
import '../widgets/yx_toast.dart';
import 'add_friend_page.dart';
import 'chat_page.dart';
import 'friend_requests_page.dart';
import 'user_card_page.dart';

/// 通讯录：新的朋友 + 好友列表（按昵称首字母分组，右侧字母索引可拖动）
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

  /// 通讯录搜索
  bool _searching = false;
  final _searchCtl = TextEditingController();
  final _scroll = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = {};

  /// 拖着字母条时中间飘出来的那个字母
  String? _activeLetter;

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_onApp);
    _refresh();
  }

  @override
  void dispose() {
    widget.app.removeListener(_onApp);
    _searchCtl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onApp() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    if (mounted) setState(() => _loading = true);
    await widget.app.loadFriends();
    await widget.app.loadFriendRequests();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _openChat(User u) async {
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
      yxToast(context, '打开对话失败，稍后再试');
    }
  }

  /// 点好友 → 开他的资料卡
  void _openCard(User u) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserCardPage(app: widget.app, user: u),
      ),
    );
  }

  Future<void> _goAddFriend() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => AddFriendPage(app: widget.app)));
    _refresh();
  }

  Future<void> _goRequests() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => FriendRequestsPage(app: widget.app)),
    );
    _refresh();
  }

  static String _letterOf(String name) {
    final s = name.trim();
    if (s.isEmpty) return '#';
    try {
      final py = PinyinHelper.getShortPinyin(s);
      if (py.isNotEmpty) {
        final f = py[0].toUpperCase();
        if (f.codeUnitAt(0) >= 65 && f.codeUnitAt(0) <= 90) return f;
        if (f.codeUnitAt(0) >= 97 && f.codeUnitAt(0) <= 122) {
          return f.toUpperCase();
        }
      }
    } catch (_) {}
    final c = s[0].toUpperCase();
    if (c.codeUnitAt(0) >= 65 && c.codeUnitAt(0) <= 90) return c;
    return '#';
  }

  /// 分组：A-Z 升序，'#' 最后
  Map<String, List<User>> _grouped(List<User> friends) {
    final map = <String, List<User>>{};
    for (final u in friends) {
      final l = _letterOf(u.displayName);
      map.putIfAbsent(l, () => []).add(u);
    }
    for (final list in map.values) {
      list.sort((a, b) => a.displayName.compareTo(b.displayName));
    }
    return map;
  }

  List<String> _sortedLetters(Map<String, List<User>> g) {
    final ls = g.keys.toList()
      ..sort((a, b) {
        if (a == '#') return 1;
        if (b == '#') return -1;
        return a.compareTo(b);
      });
    return ls;
  }

  void _jumpTo(String letter) {
    final key = _sectionKeys[letter];
    final ctx = key?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.0,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  void _onIndexTouch(Offset local, double barHeight, List<String> letters) {
    if (letters.isEmpty || barHeight <= 0) return;
    final i = (local.dy / barHeight * letters.length).floor().clamp(
      0,
      letters.length - 1,
    );
    final letter = letters[i];
    if (_activeLetter != letter) {
      setState(() => _activeLetter = letter);
      _jumpTo(letter);
    }
  }

  @override
  Widget build(BuildContext context) {
    final friends = widget.app.friends;
    final reqs = widget.app.friendRequests;
    final q = _searchCtl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? friends
        : friends.where((u) {
            return u.nickname.toLowerCase().contains(q) ||
                u.remark.toLowerCase().contains(q) ||
                u.username.toLowerCase().contains(q);
          }).toList();
    final groups = _grouped(filtered);
    final letters = _sortedLetters(groups);

    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchCtl,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: '搜索通讯录好友',
                  hintStyle: TextStyle(fontSize: 15, color: Color(0xFF9AA3AF)),
                  border: InputBorder.none,
                  isDense: true,
                ),
                style: const TextStyle(fontSize: 15.5),
              )
            : const Text('通讯录'),
        actions: [
          IconButton(
            tooltip: _searching ? '关闭搜索' : '搜索好友',
            icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) _searchCtl.clear();
              });
            },
          ),
          IconButton(
            tooltip: '添加朋友',
            icon: const Icon(Icons.person_add_alt_1_rounded),
            onPressed: _goAddFriend,
          ),
        ],
      ),
      body: Stack(
        children: [
          RefreshIndicator(
            color: kBrand,
            onRefresh: _refresh,
            child: ListView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(
                bottom: 30,
                right: (!_searching && letters.isNotEmpty) ? 20 : 0,
              ),
              children: [
                // 新的朋友（点进去是单独的申请记录页）
                if (!_searching)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 3,
                    ),
                    child: Material(
                      color: Yx.card(context),
                      borderRadius: BorderRadius.circular(16),
                      clipBehavior: Clip.antiAlias,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Yx.line(context),
                            width: 0.7,
                          ),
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
                          onTap: _goRequests,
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
                    filtered.isEmpty
                        ? (q.isEmpty ? '还没有好友' : '没搜到')
                        : '好友 · ${filtered.length}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF9AA3AF),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (filtered.isEmpty && !_loading)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 40, 24, 40),
                    child: Column(
                      children: [
                        Text(
                          q.isEmpty
                              ? '点右上角的加号，输入对方的完整用户名就能添加'
                              : '通讯录里没有匹配「${_searchCtl.text.trim()}」的好友',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFF9AA3AF),
                          ),
                        ),
                        if (q.isEmpty) ...[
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
                      ],
                    ),
                  ),
                for (final l in letters) ...[
                  Padding(
                    key: _sectionKeys.putIfAbsent(l, () => GlobalKey()),
                    padding: const EdgeInsets.fromLTRB(20, 10, 16, 4),
                    child: Text(
                      l,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Yx.accent(context),
                      ),
                    ),
                  ),
                  ...groups[l]!.map((u) => _friendCard(context, u)),
                ],
              ],
            ),
          ),
          // 右侧字母索引条
          if (!_searching && letters.isNotEmpty)
            Positioned(
              right: 2,
              top: 0,
              bottom: 0,
              child: Center(
                child: LayoutBuilder(
                  builder: (context, cons) {
                    final rowH = letters.length > 20 ? 14.0 : 18.0;
                    final barH = letters.length * rowH;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragStart: (d) =>
                          _onIndexTouch(d.localPosition, barH, letters),
                      onVerticalDragUpdate: (d) =>
                          _onIndexTouch(d.localPosition, barH, letters),
                      onVerticalDragEnd: (_) =>
                          setState(() => _activeLetter = null),
                      onVerticalDragCancel: () =>
                          setState(() => _activeLetter = null),
                      onTapDown: (d) =>
                          _onIndexTouch(d.localPosition, barH, letters),
                      onTapUp: (_) => setState(() => _activeLetter = null),
                      onTapCancel: () => setState(() => _activeLetter = null),
                      child: Container(
                        width: 26,
                        height: barH,
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            for (final l in letters)
                              SizedBox(
                                height: rowH,
                                width: 26,
                                child: Center(
                                  child: Text(
                                    l,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: _activeLetter == l
                                          ? Yx.accent(context)
                                          : Yx.dim(context),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          // 拖动时中间的大字母
          if (_activeLetter != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Yx.dark(context)
                          ? kBrand.withValues(alpha: 0.9)
                          : const Color(0xFF0E1621).withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Text(
                      _activeLetter!,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        color: Yx.dark(context)
                            ? const Color(0xFF0E1621)
                            : kBrand,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _friendCard(BuildContext context, User u) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openCard(u),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Yx.line(context), width: 0.7),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                        u.displayName,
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
                        u.remark.isNotEmpty
                            ? '@${u.username} · ${u.nickname}'
                            : '@${u.username}',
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
                const SizedBox(width: 6),
                IconButton(
                  tooltip: '发消息',
                  onPressed: _opening ? null : () => _openChat(u),
                  icon: Icon(
                    Icons.chat_bubble_outline_rounded,
                    size: 20,
                    color: Yx.accent(context),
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
