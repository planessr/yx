import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/yx_toast.dart';
import 'bind_email_page.dart';
import 'devices_page.dart';
import 'password_page.dart';

/// 账号与安全：邮箱、改密码、新设备验证开关、登录设备
class AccountSecurityPage extends StatefulWidget {
  final AppState app;
  const AccountSecurityPage({super.key, required this.app});

  @override
  State<AccountSecurityPage> createState() => _AccountSecurityPageState();
}

class _AccountSecurityPageState extends State<AccountSecurityPage> {
  AppState get app => widget.app;
  bool _busy = false;

  Future<void> _toggleSecure(bool on) async {
    if (_busy) return;
    if (!on) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('关闭新设备验证？'),
          content: const Text('关掉之后，任何人只要知道你的密码，在新手机上就能直接登录，不会再收验证码。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('再想想'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确定关闭'),
            ),
          ],
        ),
      );
      if (sure != true) return;
    }
    setState(() => _busy = true);
    try {
      final v = await app.api.setSecureLogin(on);
      await app.refreshMe();
      if (!mounted) return;
      setState(() {});
      yxToast(context, v ? '已开启新设备验证' : '已关闭新设备验证');
    } catch (e) {
      if (mounted)
        yxToast(context, e.toString().replaceAll('ApiException: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = app.me;
    final bound = me?.emailBound == true;
    return Scaffold(
      appBar: AppBar(title: const Text('账号与安全')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 28, top: 8),
        children: [
          const SettingsSection('账号'),
          SettingsGroup(
            children: [
              SettingsTile(
                icon: Icons.alternate_email_rounded,
                title: '邮箱',
                subtitle: bound ? me!.email : '未绑定',
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => BindEmailPage(app: app)),
                  );
                  if (!mounted) return;
                  await app.refreshMe();
                  if (mounted) setState(() {});
                },
              ),
              SettingsTile(
                icon: Icons.lock_outline_rounded,
                title: '修改密码',
                subtitle: bound ? '用邮箱验证码确认' : '用当前密码确认',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => PasswordPage(app: app)),
                ),
              ),
            ],
          ),
          const SettingsSection('登录保护'),
          SettingsGroup(
            children: [
              SwitchListTile.adaptive(
                value: bound ? (me?.secureLogin ?? true) : false,
                onChanged: (!bound || _busy) ? null : _toggleSecure,
                secondary: Icon(
                  Icons.verified_user_outlined,
                  size: 21,
                  color: bound ? Yx.accent(context) : Yx.dim(context),
                ),
                title: const Text('新设备登录验证', style: TextStyle(fontSize: 15)),
                subtitle: Text(
                  bound ? '换新手机登录时，要收一次邮箱验证码' : '绑定邮箱后可开启',
                  style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              SettingsTile(
                icon: Icons.devices_other_rounded,
                title: '登录设备',
                subtitle: '看有哪些设备登录过，可以把它们踢下线',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => DevicesPage(app: app)),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 0),
            child: Text(
              bound
                  ? '邮箱是找回密码和验证身份的凭证，换了新邮箱记得来这里改。'
                  : '绑一个邮箱，忘记密码时能自己找回，新设备登录也能多一道验证。',
              style: TextStyle(
                fontSize: 12,
                height: 1.7,
                color: Yx.dim(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
