import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/build_info.dart';
import '../core/update_service.dart';
import '../core/theme.dart';
import '../utils/time_text.dart';
import '../widgets/update_dialog.dart';
import '../widgets/user_avatar.dart';
import 'permission_page.dart';
import 'password_page.dart';
import 'profile_edit_page.dart';

class SettingsPage extends StatefulWidget {
  final AppState app;
  const SettingsPage({super.key, required this.app});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppState get app => widget.app;

  int _tapCount = 0;
  DateTime _lastTap = DateTime(1970);

  /// 连点七次版本号才出现，平时用户看不到地址入口
  void _tapVersion() {
    final now = DateTime.now();
    if (now.difference(_lastTap).inSeconds > 2) _tapCount = 0;
    _lastTap = now;
    _tapCount++;
    if (_tapCount < 7) return;
    _tapCount = 0;
    _showServerDialog();
  }

  bool _checkingUpdate = false;

  Future<void> _checkUpdate({bool manual = false}) async {
    setState(() => _checkingUpdate = true);
    UpdateInfo? info;
    var failed = false;
    try {
      info = await UpdateService.check();
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    setState(() => _checkingUpdate = false);
    if (failed) {
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('检查更新失败，服务器可能没升级')),
        );
      }
      return;
    }
    if (info == null) {
      if (manual) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已是最新版本')),
        );
      }
      return;
    }
    if (!mounted) return;
    showUpdateDialog(context, info, manual: manual);
  }

  void _showServerDialog() {
    final c = TextEditingController(text: app.serverUrl);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('服务器地址'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('内部设置，改完退出登录重新进入生效', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 10),
            TextField(controller: c, keyboardType: TextInputType.url),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              await app.setCustomServerEnabled(true);
              await app.setServer(c.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  String get _themeLabel {
    switch (app.themeMode) {
      case ThemeMode.light:
        return '浅色';
      case ThemeMode.dark:
        return '深色';
      default:
        return '跟随系统';
    }
  }

  Future<void> _pickTheme() async {
    final v = await showModalBottomSheet<ThemeMode>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Yx.card(ctx),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
        ),
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 20),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final m in [ThemeMode.system, ThemeMode.light, ThemeMode.dark])
                ListTile(
                  title: Text(
                    m == ThemeMode.system ? '跟随系统' : (m == ThemeMode.light ? '浅色' : '深色'),
                    style: const TextStyle(fontSize: 15),
                  ),
                  trailing: app.themeMode == m
                      ? Icon(Icons.check_rounded, color: Yx.accent(context), size: 20)
                      : null,
                  onTap: () => Navigator.pop(ctx, m),
                ),
            ],
          ),
        ),
      ),
    );
    if (v != null) await app.setThemeMode(v);
  }

  @override
  Widget build(BuildContext context) {
    final me = app.me;
    return Scaffold(
      appBar: AppBar(title: const Text('我')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          const SizedBox(height: 18),
          Center(
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
              ),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [kBrand, kBrand.withValues(alpha: 0.15)],
                  ),
                ),
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Yx.dark(context) ? kNight : Colors.white,
                  ),
                  child: UserAvatar(
                    name: me?.nickname ?? '',
                    id: me?.id ?? 0,
                    size: 86,
                    avatar: me?.avatar ?? '',
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Center(
            child: Text(
              me?.nickname ?? '',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Yx.fg(context),
                letterSpacing: 0.2,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              '@${me?.username ?? ''}',
              style: TextStyle(fontSize: 13, color: Yx.dim(context)),
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Yx.accent(context).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: app.realtimeConnected ? Yx.accent(context) : const Color(0xFFFFA726),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    app.realtimeConnected ? '自托管 · 已连接' : '自托管 · 连接中',
                    style: TextStyle(fontSize: 11.5, color: Yx.accent(context)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 22),
          _group(context, [
            _tile(context,
                icon: Icons.edit_outlined,
                title: '编辑资料',
                subtitle: '头像、昵称、用户名',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.lock_outline_rounded,
                title: '修改密码',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => PasswordPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.access_time_rounded,
                title: '上次在线',
                subtitle: lastSeenText(me?.lastSeen ?? 0, app.realtimeConnected),
                showChevron: false),
          ]),
          const SizedBox(height: 14),
          _group(context, [
            _tile(context,
                icon: Yx.dark(context) ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                title: '外观',
                subtitle: _themeLabel,
                onTap: _pickTheme),
            _tile(context,
                icon: Icons.notifications_active_outlined,
                title: '后台消息与通知',
                subtitle: '锁屏、切后台后仍能收到',
                onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => PermissionPage(app: app)),
                    )),
            _tile(context,
                icon: Icons.system_update_alt_rounded,
                title: '检查更新',
                subtitle: buildVersionText,
                trailing: _checkingUpdate
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
                onTap: _checkingUpdate ? null : () => _checkUpdate(manual: true)),
          ]),
          const SizedBox(height: 14),
          _group(context, [
            _tile(context,
                icon: Icons.logout_rounded,
                title: '退出登录',
                danger: true,
                showChevron: false,
                onTap: () => _confirmLogout(context)),
          ]),
          const SizedBox(height: 20),
          GestureDetector(
            onTap: _tapVersion,
            child: Center(
              child: Text(
                '萤讯 $buildVersionText · 自托管版',
                style: TextStyle(fontSize: 11.5, color: Yx.dim(context).withValues(alpha: 0.8)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _group(BuildContext c, List<Widget> rows) {
    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) {
        children.add(Divider(height: 0.7, thickness: 0.7, indent: 60, color: Yx.line(c)));
      }
      children.add(rows[i]);
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Yx.card(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Yx.line(c), width: 0.7),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  Widget _tile(
    BuildContext c, {
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
    bool danger = false,
    bool showChevron = true,
  }) {
    final accent = danger ? const Color(0xFFE5544B) : Yx.accent(c);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: danger ? 0.12 : 0.14),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 18, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: danger ? accent : Yx.fg(c),
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Yx.dim(c)),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else if (showChevron && onTap != null)
              Icon(Icons.chevron_right_rounded, size: 20, color: Yx.dim(c).withValues(alpha: 0.55)),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  void _confirmLogout(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('确定要退出当前账号吗？本地消息缓存会一并清除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFE53935)),
            onPressed: () {
              Navigator.pop(ctx);
              app.logout();
            },
            child: const Text('退出'),
          ),
        ],
      ),
    );
  }
}