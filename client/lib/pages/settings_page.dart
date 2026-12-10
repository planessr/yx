import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../utils/time_text.dart';
import '../widgets/user_avatar.dart';
import 'permission_page.dart';

class SettingsPage extends StatelessWidget {
  final AppState app;
  const SettingsPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final me = app.me;
    return Scaffold(
      appBar: AppBar(title: const Text('我')),
      body: ListView(
        children: [
          const SizedBox(height: 12),
          Center(child: UserAvatar(name: me?.nickname ?? '', id: me?.id ?? 0, size: 88)),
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
            leading: const Icon(Icons.dns_outlined, color: Color(0xFF6B7280)),
            title: const Text('服务器地址', style: TextStyle(fontSize: 15)),
            subtitle: Text(app.serverUrl, style: const TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: () => _editServer(context),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: Icon(
              Icons.wifi_rounded,
              color: app.realtimeConnected ? const Color(0xFF4CAF50) : const Color(0xFFFFA726),
            ),
            title: const Text('连接状态', style: TextStyle(fontSize: 15)),
            subtitle: Text(
              app.realtimeConnected ? '实时通道已连接' : '未连接，正在重试…',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined, color: Color(0xFF6B7280)),
            title: const Text('后台消息与通知', style: TextStyle(fontSize: 15)),
            subtitle: const Text('锁屏、切后台后仍能收到新消息', style: TextStyle(fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded, color: Color(0xFFB0B7C3)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => PermissionPage(app: app)),
            ),
          ),
          const Divider(height: 1, indent: 56),
          ListTile(
            leading: const Icon(Icons.access_time_rounded, color: Color(0xFF6B7280)),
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
          const Center(
            child: Text(
              '萤讯 0.1.0 · 自托管版',
              style: TextStyle(fontSize: 12, color: Color(0xFFB0B7C3)),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  void _editServer(BuildContext context) {
    final c = TextEditingController(text: app.serverUrl);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('服务器地址'),
        content: TextField(
          controller: c,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'http://192.168.1.10:8080',
            helperText: '修改后需重新登录',
            helperMaxLines: 2,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () async {
              await app.setServer(c.text);
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('保存'),
          ),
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