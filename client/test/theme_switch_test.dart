import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/models/models.dart';
import 'package:yunxin_client/pages/settings_page.dart';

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

  testWidgets('在外观里切浅色/深色，整站真的跟着变', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.yingxun.im/service'),
      (call) async => true,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;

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

    // 和 main.dart 一样：整个 MaterialApp 包在 AnimatedBuilder 里
    await tester.pumpWidget(
      AnimatedBuilder(
        animation: app,
        builder: (context, _) => MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: app.themeMode,
          home: SettingsPage(app: app),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    Brightness brightnessNow() {
      final ctx = tester.element(find.byType(SettingsPage));
      return Theme.of(ctx).brightness;
    }

    expect(brightnessNow(), Brightness.light, reason: '默认跟随系统，系统是浅色');

    // 点「外观」，选浅色
    await tester.tap(find.text('外观'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('浅色'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    debugPrint('切浅色后 app.themeMode=${app.themeMode} 亮度=${brightnessNow()}');
    expect(brightnessNow(), Brightness.light, reason: '选了浅色，页面必须变浅');

    // 再切回深色
    await tester.tap(find.text('外观'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('深色').last);
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    debugPrint('切深色后 app.themeMode=${app.themeMode} 亮度=${brightnessNow()}');
    expect(brightnessNow(), Brightness.dark, reason: '选了深色，页面必须变深');
  });
}