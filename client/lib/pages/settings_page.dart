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
                      ? const Icon(Icons.check_rounded, color: kBrand, size: 20)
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
        children: [
          const SizedBox(height: 12),
          Center(
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
              ),
              child: UserAvatar(name: me?.nickname ?? '', id: me?.id ?? 0, size: 88, avatar: me?.avatar ?? ''),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              me?.nickname ?? '',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              '@${me?.username ?? ''}',
              style: const TextStyle(fontSize: 14, color: Color(0xFF8A939F)),
            ),
          ),
          const SizedBox(height: 24),
          const Divider(height: 1),
          ListTile(
            leading: Icon(Yx.dark(context) ? Icons.dark_mode_rounded : Icons.light_mode_rounded, color: Yx.dim(context)),
            title: const Text('外观', style: TextStyle(fontSize: 15)),
            subtitle: Text(_themeLabel, style: const TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: _pickTheme,
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.edit_outlined, color: Yx.dim(context)),
            title: const Text('编辑资料', style: TextStyle(fontSize: 15)),
            subtitle: const Text('头像、昵称、用户名', style: TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => ProfileEditPage(app: app)),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.lock_outline_rounded, color: Yx.dim(context)),
            title: const Text('修改密码', style: TextStyle(fontSize: 15)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => PasswordPage(app: app)),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.notifications_active_outlined, color: Yx.dim(context)),
            title: const Text('后台消息与通知', style: TextStyle(fontSize: 15)),
            subtitle: const Text('锁屏、切后台后仍能收到新消息', style: TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => PermissionPage(app: app)),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.system_update_alt_rounded, color: Yx.dim(context)),
            title: const Text('检查更新', style: TextStyle(fontSize: 15)),
            subtitle: Text(buildVersionText, style: const TextStyle(fontSize: 13)),
            trailing: _checkingUpdate
                ? const SizedBox(
                    width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: _checkingUpdate ? null : () => _checkUpdate(manual: true),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(Icons.access_time_rounded, color: Yx.dim(context)),
            title: const Text('上次登录', style: TextStyle(fontSize: 15)),
            subtitle: Text(lastSeenText(me?.lastSeen ?? 0, app.realtimeConnected)),
          ),
          const Divider(height: 1),
          const SizedBox(height: 24),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              onPressed: () => _confirmLogout(context),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFE53935),
                side: const BorderSide(color: Color(0xFFE53935)),
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('退出登录'),
            ),
          ),
          const SizedBox(height: 16),
          // 连点七次版本号才会出现地址入口，平时看不见
          GestureDetector(
            onTap: _tapVersion,
            child: Center(
              child: Text(
                '萤讯 $buildVersionText · 自托管版',
                style: const TextStyle(fontSize: 12, color: Color(0xFFB0B7C3)),
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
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