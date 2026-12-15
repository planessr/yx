import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/models/models.dart';
import 'package:yunxin_client/pages/games_hub_page.dart';
import 'package:yunxin_client/pages/pet_page.dart';
import 'package:yunxin_client/pages/rope_game_page.dart';

Future<void> _loadFonts() async {
  const cjk = 'test/_font.ttf';
  const icons =
      '/home/user/sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  if (!File(cjk).existsSync() || !File(icons).existsSync()) return;
  final c = await File(cjk).readAsBytes();
  await (FontLoader(
    'CJK',
  )..addFont(Future.value(ByteData.view(c.buffer)))).load();
  final i = await File(icons).readAsBytes();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(Future.value(ByteData.view(i.buffer)))).load();
}

PetState _pet({
  int level = 3,
  int cur = 158,
  int need = 300,
  int vibe = 88,
  int days = 12,
  int streak = 5,
  int feedsLeft = 2,
  int playsLeft = 1,
  bool canTouch = true,
  String stage = '亮萤',
  String name = '小灯笼',
}) => PetState(
  chatId: 2,
  name: name,
  exp: 278,
  level: level,
  cur: cur,
  need: need,
  vibe: vibe,
  streak: streak,
  days: days,
  feedsLeft: feedsLeft,
  playsLeft: playsLeft,
  canTouch: canTouch,
  touchLeftMs: 0,
  gain: 0,
  stage: stage,
);

Widget _app(Widget child, {bool dark = true}) {
  final t = dark ? AppTheme.dark() : AppTheme.light();
  return MaterialApp(
    theme: t.copyWith(
      textTheme: t.textTheme.apply(fontFamily: 'CJK'),
      primaryTextTheme: t.primaryTextTheme.apply(fontFamily: 'CJK'),
      appBarTheme: t.appBarTheme.copyWith(
        titleTextStyle: (t.appBarTheme.titleTextStyle ?? t.textTheme.titleLarge)
            ?.apply(fontFamily: 'CJK'),
      ),
    ),
    debugShowCheckedModeBanner: false,
    home: child,
  );
}

/// golden 里 Image.asset 是异步解码的，要先预热一遍才能画出来
Future<void> _preloadPet(WidgetTester tester) async {
  final ctx = tester.element(find.byType(MaterialApp));
  await tester.runAsync(() async {
    for (var i = 1; i <= 5; i++) {
      await precacheImage(AssetImage('assets/pet/f$i.png'), ctx);
    }
  });
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUpAll(() async {
    await _loadFonts();
  });

  testWidgets('养萤火虫页面', (tester) async {
    tester.view.physicalSize = const Size(390 * 2.4, 844 * 2.4);
    tester.view.devicePixelRatio = 2.4;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: PetPreview(pet: _pet(), peerName: '溜溜', t: 1.35),
        ),
      ),
    );
    await _preloadPet(tester);
    await expectLater(
      find.byType(PetPreview),
      matchesGoldenFile('pet_page.png'),
    );
  });

  testWidgets('养萤火虫 喂食反馈', (tester) async {
    tester.view.physicalSize = const Size(390 * 2.4, 844 * 2.4);
    tester.view.devicePixelRatio = 2.4;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: PetPreview(
            pet: _pet(
              level: 6,
              cur: 402,
              need: 480,
              vibe: 46,
              days: 41,
              streak: 3,
              stage: '大萤',
              feedsLeft: 1,
              playsLeft: 0,
              canTouch: false,
            ),
            peerName: '溜溜',
            t: 2.6,
            hop: 0.55,
            burst: 0.42,
            burstGain: 9,
          ),
        ),
      ),
    );
    await _preloadPet(tester);
    await expectLater(
      find.byType(PetPreview),
      matchesGoldenFile('pet_feed.png'),
    );
  });

  testWidgets('五个形态', (tester) async {
    tester.view.physicalSize = const Size(980 * 2.0, 390 * 2.0);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: SizedBox(
            width: 980,
            child: DefaultTextStyle.merge(
              style: const TextStyle(fontFamily: 'CJK'),
              child: PetFormsPreview(),
            ),
          ),
        ),
      ),
    );
    await _preloadPet(tester);
    await expectLater(
      find.byType(PetFormsPreview),
      matchesGoldenFile('pet_forms.png'),
    );
  });

  testWidgets('游戏中心', (tester) async {
    tester.view.physicalSize = const Size(390 * 2.4, 844 * 2.4);
    tester.view.devicePixelRatio = 2.4;
    addTearDown(tester.view.reset);

    final app = AppState();
    final chat = Chat(
      id: 2,
      type: 'direct',
      title: '溜溜',
      unreadCount: 0,
      updatedAt: 0,
    );
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: GamesHubPage(app: app, chat: chat, peerName: '溜溜'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await expectLater(
      find.byType(GamesHubPage),
      matchesGoldenFile('games_hub.png'),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('一起跳绳', (tester) async {
    tester.view.physicalSize = const Size(390 * 2.4, 844 * 2.4);
    tester.view.devicePixelRatio = 2.4;
    addTearDown(tester.view.reset);

    final app = AppState();
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          child: RopeGamePage(app: app, chatId: 2, myName: '我', peerName: '溜溜'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    await expectLater(
      find.byType(RopeGamePage),
      matchesGoldenFile('rope_game.png'),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
