import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/widgets/location_card.dart';
import 'package:yunxin_client/widgets/poke_line.dart';
import 'package:yunxin_client/widgets/reaction_chips.dart';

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

Widget _bubble(
  BuildContext c, {
  required bool mine,
  required Widget child,
  Map<String, List<int>> reactions = const {},
}) {
  return Row(
    mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      if (!mine) ...[
        CircleAvatar(
          radius: 15,
          backgroundColor: const Color(0xFF2A3B55),
          child: const Text(
            '溜',
            style: TextStyle(fontSize: 11, color: Colors.white),
            textScaler: TextScaler.noScaling,
          ),
        ),
        const SizedBox(width: 6),
      ],
      Column(
        crossAxisAlignment:
            mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
            decoration: BoxDecoration(
              color: mine ? Yx.bubbleIn(c) : kBrand,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(mine ? 18 : 5),
                bottomRight: Radius.circular(mine ? 5 : 18),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                child,
                const SizedBox(height: 2),
                Text(
                  '14:02',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: mine
                        ? const Color(0xFF9AA3AF)
                        : kBrandInk.withValues(alpha: 0.62),
                  ),
                  textScaler: TextScaler.noScaling,
                ),
              ],
            ),
          ),
          if (reactions.isNotEmpty)
            ReactionChips(
              reactions: reactions,
              myId: 1,
              alignEnd: mine,
              onTap: (_) {},
            ),
        ],
      ),
      if (mine) ...[
        const SizedBox(width: 6),
        CircleAvatar(
          radius: 15,
          backgroundColor: const Color(0xFF3C5A3A),
          child: const Text(
            '我',
            style: TextStyle(fontSize: 11, color: Colors.white),
            textScaler: TextScaler.noScaling,
          ),
        ),
      ],
    ],
  );
}

Widget _page(BuildContext c) {
  TextStyle t(BuildContext c, bool mine) => TextStyle(
    fontSize: 15.5,
    height: 1.35,
    color: mine ? Yx.fg(c) : kBrandInk,
  );

  return Container(
    color: Yx.dark(c) ? const Color(0xFF0B1119) : kChatBg,
    child: ListView(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 20),
      children: [
        // 顶部：对话名 + 认识第 N 天
        Text(
          '与 溜溜 的对话',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: const Color(0xFF9AA3AF)),
          textScaler: TextScaler.noScaling,
        ),
        const SizedBox(height: 4),
        Text(
          '认识第 128 天 · 2026 年 8 月 10 日',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 10.8, color: Color(0xFF9AA3AF)),
          textScaler: TextScaler.noScaling,
        ),
        const SizedBox(height: 6),
        Text(
          '今天正好第 200 天 ✨',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 11.8,
            color: Yx.accent(c),
            fontWeight: FontWeight.w600,
          ),
          textScaler: TextScaler.noScaling,
        ),
        const SizedBox(height: 18),

        // 带表情回应的对方消息
        _bubble(
          c,
          mine: false,
          reactions: {
            '❤️': [1, 2],
            '😂': [2],
          },
          child: Text('今天下班早，要不要一起走走', style: t(c, false)),
        ),
        const SizedBox(height: 10),

        // 拍一拍
        Center(child: PokeLine(text: '溜溜 拍了拍 我的萤火虫翅膀')),
        const SizedBox(height: 10),
        Center(child: const PokeLine(text: '我 拍了拍 溜溜')),
        const SizedBox(height: 16),

        // 对方的位置
        _bubble(
          c,
          mine: false,
          child: LocationCard(
            lat: 30.6598,
            lng: 104.0633,
            label: '我在春熙路',
            mine: false,
            onOpen: () {},
            onCopy: () {},
          ),
        ),
        const SizedBox(height: 10),

        // 我的位置（带距离）
        _bubble(
          c,
          mine: true,
          child: LocationCard(
            lat: 30.6712,
            lng: 104.0725,
            label: '我在太古里',
            mine: true,
            distKm: 2.1,
            onOpen: () {},
            onCopy: () {},
          ),
        ),
      ],
    ),
  );
}

void main() {
  setUpAll(_loadFonts);

  Future<void> shoot(
    WidgetTester tester, {
    required Brightness b,
    required String file,
  }) async {
    tester.view.physicalSize = const Size(780, 1800);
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
          body: RepaintBoundary(
            key: const Key('preview'),
            child: Builder(builder: _page),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile(file),
    );
  }

  testWidgets('interactions dark', (tester) async {
    await shoot(tester, b: Brightness.dark, file: 'interactions_dark.png');
  });

  testWidgets('interactions light', (tester) async {
    await shoot(tester, b: Brightness.light, file: 'interactions_light.png');
  });
}