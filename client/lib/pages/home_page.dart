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
    final chats = List.of(app.chats)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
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
                  return Dismissible(
                    key: ValueKey('chat_${chat.id}'),
                    direction: DismissDirection.endToStart,
                    background: const SizedBox.shrink(),
                    secondaryBackground: Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 3,
                      ),
                      padding: const EdgeInsets.only(right: 22),
                      alignment: Alignment.centerRight,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE5484D),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.delete_outline,
                              color: Colors.white, size: 22),
                          SizedBox(height: 3),
                          Text(
                            '删除',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // 只借滑动手势触发确认框，真正的移除交给状态刷新，避免列表错位
                    confirmDismiss: (_) async {
                      await _askDeleteChat(context, app, chat);
                      return false;
                    },
                    child: _ChatTile(app: app, chat: chat),
                  );
                },
              ),
      ),
    );
  }
}

/// 首页左滑删除：先问一句，确认后双方一起删
Future<void> _askDeleteChat(
  BuildContext context,
  AppState app,
  dynamic chat,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('删除该对话'),
      content: Text(
        chat.type == 'broadcast'
            ? '「${chat.title}」会从你的对话列表里消失，云端消息一条都不动。管理员下次发公告它会自己回来，历史也都在。'
            : '「${chat.title}」这条对话会彻底删掉，对方手机上的聊天记录也会一起清空，两边都找不回来。',
        style: const TextStyle(height: 1.5),
      ),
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
  const _ChatTile({required this.app, required this.chat});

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
          onTap: () {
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
