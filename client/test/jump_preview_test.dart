import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/pages/jump_game_page.dart';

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

  Future<void> shoot(
    WidgetTester tester, {
    required Brightness b,
    required String file,
    bool start = false,
  }) async {
    tester.view.physicalSize = const Size(780, 1680);
    tester.view.devicePixelRatio = 2.0;
    final app = AppState();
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
        home: RepaintBoundary(
          key: const Key('preview'),
          child: JumpGamePage(
            app: app,
            chatId: 1,
            myName: '我',
            peerName: '溜溜',
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    if (start) {
      await tester.runAsync(() async {
        for (final s in ['s01']) {
          await precacheImage(
            AssetImage('assets/stickers/$s.png'),
            tester.element(find.byKey(const Key('preview'))),
          );
        }
      });
      await tester.tap(find.text('开始对局'));
      await tester.pump(const Duration(milliseconds: 600));
    }
    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile(file),
    );
  }

  testWidgets('jump start dark', (tester) async {
    await shoot(tester, b: Brightness.dark, file: 'jump_start_dark.png');
  });

  testWidgets('jump playing dark', (tester) async {
    await shoot(
      tester,
      b: Brightness.dark,
      file: 'jump_play_dark.png',
      start: true,
    );
  });
}