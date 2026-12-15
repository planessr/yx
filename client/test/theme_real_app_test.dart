import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/main.dart';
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

  testWidgets('真机上一样的外观切换', (tester) async {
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
    SharedPreferences.setMockInitialValues({});
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    tester.view.physicalSize = const Size(780, 1960);
    tester.view.devicePixelRatio = 2.0;

    // 整个 App 按线上那样装起来
    await tester.pumpWidget(const YunxinApp());
    await tester.pump(const Duration(milliseconds: 200));

    final app = YunxinApp.instance;
    app.api.token = 'test-token';
    app.booting = false;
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
    app.notifyListeners();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('我').last);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    debugPrint('页面文字：' +
        tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? '')
            .where((t) => t.isNotEmpty)
            .join('|'));

    Brightness brightnessNow() =>
        Theme.of(tester.element(find.byType(SettingsPage))).brightness;

    debugPrint('初始：themeMode=${app.themeMode} 亮度=${brightnessNow()}');

    await tester.tap(find.text('外观'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.tap(find.text('深色').last);
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));

    debugPrint('选深色后：themeMode=${app.themeMode} 亮度=${brightnessNow()}');
    expect(app.themeMode, ThemeMode.dark);
    expect(brightnessNow(), Brightness.dark, reason: '选了深色，整站必须变深');
  });
}