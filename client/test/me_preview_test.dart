import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart' show LinkState;
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/widgets/link_status.dart';
import 'package:yunxin_client/widgets/settings_tiles.dart';

/// 只出效果图：新的「我」页分组 + 「通知」子页
Future<void> _loadFonts() async {
  const cjk = 'test/_font.ttf';
  const icons =
      '/home/user/sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  for (final f in const [cjk, icons]) {
    if (!File(f).existsSync()) return;
  }
  final c = await File(cjk).readAsBytes();
  await (FontLoader('CJK')..addFont(Future.value(ByteData.view(c.buffer))))
      .load();
  final i = await File(icons).readAsBytes();
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(i.buffer))))
      .load();
}

Widget _avatarHeader(BuildContext c) {
  return Column(
    children: [
      const SizedBox(height: 18),
      Container(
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
          width: 86,
          height: 86,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Yx.dark(c) ? kNight : Colors.white,
          ),
          child: Icon(Icons.person_rounded, size: 44, color: Yx.dim(c)),
        ),
      ),
      const SizedBox(height: 14),
      Text(
        'Ms. Zhang',
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: Yx.fg(c),
          letterSpacing: 0.2,
        ),
      ),
      const SizedBox(height: 4),
      Text('@1314520', style: TextStyle(fontSize: 13, color: Yx.dim(c))),
      const SizedBox(height: 6),
    ],
  );
}

Widget _footer(BuildContext c) {
  return Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 12),
    child: Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinkStatus.dotOnly(c, LinkState.connected, size: 5.5),
          const SizedBox(width: 6),
          Text(
            '萤讯 ced5320',
            style: TextStyle(
              fontSize: 11.5,
              color: Yx.dim(c).withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _switch() => Switch(
      value: true,
      activeThumbColor: kBrandInk,
      activeTrackColor: kBrand,
      onChanged: (_) {},
    );

Widget _mePage(BuildContext c) {
  return ListView(
    padding: const EdgeInsets.only(bottom: 20),
    children: [
      _avatarHeader(c),
      const SettingsSection('账号'),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: Icons.edit_outlined,
            title: '编辑资料',
            subtitle: '头像、昵称、用户名',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.lock_outline_rounded,
            title: '修改密码',
            onTap: () {},
          ),
        ],
      ),
      const SettingsSection('通用'),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: Yx.dark(c) ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
            title: '外观',
            subtitle: '跟随系统',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.notifications_none_rounded,
            title: '通知',
            subtitle: '提示音 · 震动已开 · 后台通知已开',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.cleaning_services_outlined,
            title: '清理图片视频缓存',
            subtitle: '本机只缓存这些，聊天文字都在云端',
            onTap: () {},
          ),
        ],
      ),
      const SettingsSection('关于'),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: Icons.system_update_alt_rounded,
            title: '检查更新',
            subtitle: '已是最新版本 · ced5320',
            onTap: () {},
          ),
        ],
      ),
      const SizedBox(height: 14),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: Icons.switch_account_rounded,
            title: '切换账号',
            subtitle: '保留这台手机上的登录状态，换个账号用',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.logout_rounded,
            title: '退出登录',
            danger: true,
            showChevron: false,
            onTap: () {},
          ),
        ],
      ),
      _footer(c),
    ],
  );
}

Widget _noticePage(BuildContext c) {
  return ListView(
    padding: const EdgeInsets.only(bottom: 20),
    children: [
      const SizedBox(height: 8),
      SettingsGroup(
        children: [
          SettingsTile(
            icon: Icons.volume_up_outlined,
            title: '发送提示音',
            subtitle: '气泡 · 点一下换音色',
            trailing: _switch(),
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.vibration_rounded,
            title: '新消息震动',
            subtitle: '来消息时震两下',
            trailing: _switch(),
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.notifications_none_rounded,
            title: '新消息提示音',
            subtitle: '新消息 · 别人发来消息时的铃声',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.phone_in_talk_outlined,
            title: '来电铃声',
            subtitle: '电子木琴 · 有人打语音电话时的铃声',
            onTap: () {},
          ),
          SettingsTile(
            icon: Icons.notifications_active_outlined,
            title: '后台消息与通知',
            subtitle: '锁屏、切后台后仍能收到',
            onTap: () {},
          ),
        ],
      ),
    ],
  );
}

void main() {
  setUpAll(_loadFonts);

  Future<void> shoot(
    WidgetTester tester, {
    required Brightness b,
    required Widget Function(BuildContext) page,
    required String title,
    required String file,
  }) async {
    tester.view.physicalSize = const Size(780, 1960);
    tester.view.devicePixelRatio = 2.0;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: (b == Brightness.dark ? AppTheme.dark() : AppTheme.light())
            .copyWith(
          textTheme: (b == Brightness.dark
                  ? AppTheme.dark().textTheme
                  : AppTheme.light().textTheme)
              .apply(fontFamily: 'CJK'),
        ),
        home: Scaffold(
          appBar: AppBar(title: Text(title)),
          body: RepaintBoundary(
            key: const Key('preview'),
            child: Builder(builder: page),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(find.byKey(const Key('preview')), matchesGoldenFile(file));
  }

  testWidgets('me page dark', (tester) async {
    await shoot(tester,
        b: Brightness.dark,
        page: _mePage,
        title: '我',
        file: 'me_dark.png');
  });

  testWidgets('me page light', (tester) async {
    await shoot(tester,
        b: Brightness.light,
        page: _mePage,
        title: '我',
        file: 'me_light.png');
  });

  testWidgets('notice page dark', (tester) async {
    await shoot(tester,
        b: Brightness.dark,
        page: _noticePage,
        title: '通知',
        file: 'notice_dark.png');
  });
}