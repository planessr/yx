import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../core/update_service.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../utils/time_text.dart';
import '../widgets/update_dialog.dart';
import '../widgets/link_status.dart';
import '../widgets/user_avatar.dart';
import 'chat_page.dart';
import 'contacts_page.dart';
import 'permission_page.dart';
import 'settings_page.dart';
import '../widgets/yx_toast.dart';
import '../widgets/team_avatar.dart';

class HomePage extends StatefulWidget {
  final AppState app;
  const HomePage({super.key, required this.app});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _index = 0;
  static bool _guideShown = false;

  @override
  void initState() {
    super.initState();
    widget.app.loadChats();
    WidgetsBinding.instance.addPostFrameCallback((_) => _guidePermissions());
    // 进首页喘口气再静默看有没有新版本，不打断启动
    Future.delayed(const Duration(seconds: 2), _autoCheckUpdate);
  }

  bool _updateChecked = false;

  Future<void> _autoCheckUpdate() async {
    if (_updateChecked || !mounted) return;
    _updateChecked = true;
    UpdateInfo? info;
    try {
      info = await UpdateService.check();
    } catch (_) {
      return; // 网络不行就不打扰
    }
    if (info == null || !mounted) return;
    if (await UpdateService.isSkipped(info.version)) return;
    if (!mounted) return;
    showUpdateDialog(context, info);
  }

  /// 安卓上进来时检查后台相关权限，缺了就直接把设置页推出来。
  /// 以前只检查通知权限，全屏通知和悬浮窗没开时后台来电不弹，也不会有人提醒。
  Future<void> _guidePermissions() async {
    if (!NativeBridge.supported || _guideShown) return;
    final notify = await NativeBridge.hasNotificationPermission();
    final fullScreen = await NativeBridge.canUseFullScreenIntent();
    final overlay = await NativeBridge.canDrawOverlays();
    if (notify && fullScreen && overlay) return;
    // 一天最多提醒一次，别每次打开都糊一脸
    try {
      final p = await SharedPreferences.getInstance();
      final today = DateTime.now().toIso8601String().substring(0, 10);
      if (p.getString('perm_guide_day') == today) return;
      await p.setString('perm_guide_day', today);
    } catch (_) {}
    if (!mounted) return;
    _guideShown = true;
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => PermissionPage(app: widget.app)));
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return AnimatedBuilder(
      animation: app,
      builder: (context, _) {
        final pages = [
          _ChatsTab(app: app),
          ContactsPage(app: app),
          SettingsPage(app: app),
        ];
        return Scaffold(
          body: IndexedStack(index: _index, children: pages),
          bottomNavigationBar: BottomNavigationBar(
            currentIndex: _index,
            onTap: (i) => setState(() => _index = i),
            items: [
              BottomNavigationBarItem(
                icon: _badge(
                  app.totalUnread,
                  const Icon(Icons.chat_bubble_outline_rounded),
                ),
                activeIcon: _badge(
                  app.totalUnread,
                  const Icon(Icons.chat_bubble_rounded),
                ),
                label: '对话',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.people_outline_rounded),
                activeIcon: Icon(Icons.people_rounded),
                label: '通讯录',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.person_outline_rounded),
                activeIcon: Icon(Icons.person_rounded),
                label: '我',
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _badge(int count, Widget icon) {
    if (count <= 0) return icon;
    return Badge(
      label: Text(count > 99 ? '99+' : '$count'),
      backgroundColor: kBrand,
      textColor: kBrandInk,
      child: icon,
    );
  }
}

class _ChatsTab extends StatelessWidget {
  final AppState app;
  const _ChatsTab({required this.app});

  @override
  Widget build(BuildContext context) {
    // 置顶的永远在最前，其余按最后一条消息时间倒序
    final chats = List.of(app.chats)
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset(
                'assets/logo.png',
                width: 34,
                height: 34,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 12),
            LinkStatus.dotOnly(context, app.linkState, size: 10),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => ContactsPage(app: app))),
          ),
        ],
        // 断线时像电报那样在标题下压一条细提示，连上就自动消失
        bottom: app.linkHint == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(22),
                child: InkWell(
                  onTap: app.reconnect,
                  child: SizedBox(
                    height: 22,
                    child: Center(
                      child: Text(
                        app.linkHint!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF8A939F),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
      body: RefreshIndicator(
        color: kBrand,
        onRefresh: () => app.loadChats(),
        child: chats.isEmpty
            ? ListView(
                children: [
                  const SizedBox(height: 120),
                  Icon(
                    Icons.forum_outlined,
                    size: 64,
                    color: Colors.black.withValues(alpha: 0.12),
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: Text(
                      '还没有对话',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Yx.fg(context),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Center(
                    child: Text(
                      '去通讯录搜索用户名，开始第一条消息',
                      style: TextStyle(fontSize: 13, color: Color(0xFF9AA3AF)),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Center(
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ContactsPage(app: app),
                        ),
                      ),
                      icon: const Icon(
                        Icons.person_add_alt_1_rounded,
                        size: 18,
                      ),
                      label: const Text('找人聊天'),
                    ),
                  ),
                ],
              )
            : ListView.builder(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 6, bottom: 10),
                itemCount: chats.length,
                itemBuilder: (context, i) {
                  final chat = chats[i];
                  return _SwipeRow(
                    key: ValueKey('chat_${chat.id}'),
                    pinned: chat.pinned,
                    onPin: () => _togglePin(context, app, chat),
                    onDelete: () => _askDeleteChat(context, app, chat),
                    builder: (close, open) => _ChatTile(
                      app: app,
                      chat: chat,
                      onTapOverride: open ? close : null,
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// 左滑露出「置顶」和「删除」两个按钮。滑到头刚好是两个按钮的宽度，
/// 不会一路滑到底，松手要么停在这个位置，要么弹回去。
class _SwipeRow extends StatefulWidget {
  final Widget Function(VoidCallback close, bool open) builder;
  final bool pinned;
  final VoidCallback onPin;
  final VoidCallback onDelete;

  const _SwipeRow({
    super.key,
    required this.builder,
    required this.pinned,
    required this.onPin,
    required this.onDelete,
  });

  @override
  State<_SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<_SwipeRow>
    with SingleTickerProviderStateMixin {
  static const double _btnW = 72;
  static const double _gap = 8;
  static const double _edge = 12;
  static const double _rowVPad = 3;

  late final double _max = _edge + _btnW * 2 + _gap;
  double _offset = 0;
  late final AnimationController _ctl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
  );
  Animation<double>? _anim;

  bool get _open => _offset < -0.5;

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() {
      final a = _anim;
      if (a == null) return;
      setState(() => _offset = a.value);
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _animateTo(double target) {
    if ((_offset - target).abs() < 0.5) return;
    _anim = Tween<double>(begin: _offset, end: target).animate(
      CurvedAnimation(parent: _ctl, curve: Curves.easeOutCubic),
    );
    _ctl.forward(from: 0);
  }

  void close() => _animateTo(0);

  void _onDragUpdate(DragUpdateDetails d) {
    _ctl.stop();
    setState(() {
      // 只滑到两个按钮刚好露出来，再往里拖有阻尼，滑不没
      final next = _offset + d.delta.dx;
      _offset = next > 0 ? 0 : next.clamp(-_max, 0).toDouble();
    });
  }

  void _onDragEnd(DragEndDetails d) {
    final v = d.velocity.pixelsPerSecond.dx;
    final wantOpen = v < -220 || (v <= 220 && -_offset > _max * 0.4);
    _animateTo(wantOpen ? -_max : 0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      child: Stack(
        children: [
          // 两个按钮：删除是实心红，置顶是描边中性块，主次分明
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.only(right: _edge),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _ActionButton(
                    width: _btnW,
                    icon: widget.pinned
                        ? Icons.push_pin
                        : Icons.push_pin_outlined,
                    label: widget.pinned ? '取消置顶' : '置顶',
                    filled: false,
                    accent: true,
                    onTap: () {
                      close();
                      widget.onPin();
                    },
                  ),
                  const SizedBox(width: _gap),
                  _ActionButton(
                    width: _btnW,
                    icon: Icons.delete_outline_rounded,
                    label: '删除',
                    filled: true,
                    accent: false,
                    onTap: () {
                      close();
                      widget.onDelete();
                    },
                  ),
                ],
              ),
            ),
          ),
          Transform.translate(
            offset: Offset(_offset, 0),
            child: widget.builder(close, _open),
          ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final double width;
  final IconData icon;
  final String label;
  final bool filled;
  final bool accent;
  final VoidCallback onTap;

  const _ActionButton({
    required this.width,
    required this.icon,
    required this.label,
    required this.filled,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final bg = filled
        ? const Color(0xFFE5484D)
        : (dark ? const Color(0xFF18242F) : Colors.white);
    // 填充的删除块全白；置顶块用图标上品牌绿、文字用正文色，浅色底上也看得清
    final fg = filled ? Colors.white : Yx.fg(context);
    final iconColor = filled
        ? Colors.white
        : (accent ? Yx.accent(context) : Yx.fg(context));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: _SwipeRowState._rowVPad),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: width,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
            border: filled
                ? null
                : Border.all(color: Yx.line(context), width: 0.8),
            boxShadow: filled
                ? null
                : [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? 0.25 : 0.05),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: iconColor, size: 20),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _togglePin(
  BuildContext context,
  AppState app,
  dynamic chat,
) async {
  final want = !(chat.pinned as bool);
  try {
    await app.togglePin(chat.id as int, want);
    if (context.mounted) {
      yxToast(context, want ? '已置顶' : '已取消置顶');
    }
  } catch (e) {
    if (context.mounted) {
      yxToast(context, want ? '置顶失败，稍后再试' : '取消置顶失败，稍后再试');
    }
  }
}

/// 左滑删除：先问一句，确认后只从本机列表移走
Future<void> _askDeleteChat(
  BuildContext context,
  AppState app,
  dynamic chat,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('确认删除该对话吗？'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFE5484D),
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await app.deleteChat(chat.id as int);
  } catch (e) {
    if (context.mounted) {
      yxToast(context, '删除失败，稍后再试');
    }
  }
}

class _ChatTile extends StatelessWidget {
  final AppState app;
  final dynamic chat;
  final VoidCallback? onTapOverride;
  const _ChatTile({required this.app, required this.chat, this.onTapOverride});

  @override
  Widget build(BuildContext context) {
    final last = chat.lastMessage;
    final unread = chat.unreadCount as int;
    final hasUnread = unread > 0;
    final typing = app.isPeerTyping(chat.id as int);

    String preview = '暂无消息';
    if (last != null) {
      final pv = (last.preview as String).replaceAll('\n', ' ');
      preview = pv.isEmpty ? '[消息]' : pv;
      if (last.senderId == app.me?.id) preview = '你：$preview';
    }
    if (typing) preview = '正在输入…';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTapOverride ??
              () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ChatPage(app: app, chat: chat),
                  ),
                );
              },
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Yx.line(context), width: 0.7),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                if (chat.type == 'broadcast')
                  const TeamAvatar(size: 54)
                else
                  UserAvatar(
                    name: chat.title as String,
                    id: (chat.peer?.id as int?) ?? (chat.id as int),
                    size: 54,
                    online: (chat.peer?.online as bool?) ?? false,
                    showOnlineDot: true,
                    avatar: (chat.peer?.avatar as String?) ?? '',
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (chat.pinned == true) ...[
                            Icon(
                              Icons.push_pin,
                              size: 13,
                              color: kBrand.withValues(alpha: 0.85),
                            ),
                            const SizedBox(width: 4),
                          ],
                          Expanded(
                            child: Text(
                              chat.title as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                letterSpacing: 0.1,
                                fontWeight: hasUnread
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: Yx.fg(context),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            chatListTime((chat.updatedAt as int?) ?? 0),
                            style: TextStyle(
                              fontSize: 12,
                              color: hasUnread
                                  ? Yx.accent(context)
                                  : const Color(0xFF9AA3AF),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                color: typing
                                    ? Yx.accent(context)
                                    : (hasUnread
                                          ? const Color(0xFF4B5563)
                                          : const Color(0xFF8A939F)),
                              ),
                            ),
                          ),
                          if (hasUnread) ...[
                            const SizedBox(width: 8),
                            Container(
                              constraints: const BoxConstraints(
                                minWidth: 20,
                                minHeight: 20,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              decoration: BoxDecoration(
                                color: kBrand,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                unread > 99 ? '99+' : '$unread',
                                style: const TextStyle(
                                  color: kBrandInk,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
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
