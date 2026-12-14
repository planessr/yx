import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/models/models.dart';
import 'package:yunxin_client/pages/notification_page.dart';
import 'package:yunxin_client/pages/settings_page.dart';

/// 用真实页面（不是仿的）出图，确认分组、间距、入口都接上了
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
  await (FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.view(i.buffer))))
      .load();
}

void main() {
  setUpAll(_loadFonts);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 原生桥：震动开关、通知权限一律当「开着」
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.yingxun.im/service'),
      (call) async => true,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );

  });

  testWidgets('settings page dark', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    final app = AppState();
    app.me = const User(
      id: 1,
      username: '1314520',
      nickname: 'Ms. Zhang',
      avatar: '',
      online: true,
      lastSeen: 0,
      age: 0,
      region: '',
      gender: '',
      isAdmin: false,
    );
    tester.view.physicalSize = const Size(780, 1960);
    tester.view.devicePixelRatio = 2.0;

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark().copyWith(
          textTheme: AppTheme.dark().textTheme.apply(fontFamily: 'CJK'),
        ),
        home: RepaintBoundary(
          key: const Key('preview'),
          child: SettingsPage(app: app),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile('real_me_dark.png'),
    );
  });

  testWidgets('notification page dark', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    final app = AppState();
    tester.view.physicalSize = const Size(780, 1100);
    tester.view.devicePixelRatio = 2.0;

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark().copyWith(
          textTheme: AppTheme.dark().textTheme.apply(fontFamily: 'CJK'),
        ),
        home: RepaintBoundary(
          key: const Key('preview'),
          child: NotificationPage(app: app),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile('real_notice_dark.png'),
    );
  });
}