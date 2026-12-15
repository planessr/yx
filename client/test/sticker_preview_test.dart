import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/stickers.dart';
import 'package:yunxin_client/core/theme.dart';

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

Widget _bubble(String id, {required bool mine, required String time}) {
  final sticker = stickerImage(id, size: 132);
  return Row(
    mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      if (!mine) ...[
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0xFF2A3B55),
          ),
          child: const Text(
            '溜',
            style: TextStyle(fontSize: 12, color: Colors.white),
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
          sticker,
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 4, left: 4),
            child: Text(
              time,
              style: const TextStyle(
                fontSize: 10.5,
                color: Color(0xFF9AA3AF),
                fontFamily: 'CJK',
              ),
              textScaler: TextScaler.noScaling,
            ),
          ),
        ],
      ),
      if (mine) ...[
        const SizedBox(width: 6),
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Color(0xFF3C5A3A),
          ),
          child: const Text(
            '我',
            style: TextStyle(fontSize: 12, color: Colors.white),
            textScaler: TextScaler.noScaling,
          ),
        ),
      ],
    ],
  );
}

Widget _page(BuildContext c) {
  return Container(
    color: Yx.dark(c) ? kNight : const Color(0xFFF3F5F7),
    child: Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
            children: const [
              _BubbleHolder(id: 's07', mine: true, time: '14:02'),
              SizedBox(height: 14),
              _BubbleHolder(id: 's02', mine: false, time: '14:03'),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          decoration: BoxDecoration(
            color: Yx.dark(c) ? const Color(0xFF131A24) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text(
                      '表情',
                      style: TextStyle(fontSize: 12.5, color: Yx.dim(c)),
                      textScaler: TextScaler.noScaling,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: kBrand.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Text(
                      '贴纸',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: kBrand,
                      ),
                      textScaler: TextScaler.noScaling,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 252,
                child: GridView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                  ),
                  itemCount: 8,
                  itemBuilder: (context, i) =>
                      stickerImage(kStickers[i].id, size: 76),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _BubbleHolder extends StatelessWidget {
  const _BubbleHolder({
    required this.id,
    required this.mine,
    required this.time,
  });

  final String id;
  final bool mine;
  final String time;

  @override
  Widget build(BuildContext context) => _bubble(id, mine: mine, time: time);
}

void main() {
  setUpAll(_loadFonts);

  Future<void> shoot(
    WidgetTester tester, {
    required Brightness b,
    required Widget Function(BuildContext) page,
    required String file,
  }) async {
    tester.view.physicalSize = const Size(780, 2200);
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
            child: Builder(builder: page),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      final ctx = tester.element(find.byKey(const Key('preview')));
      for (final st in kStickers) {
        await precacheImage(AssetImage(st.asset), ctx);
      }
    });
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile(file),
    );
  }

  testWidgets('sticker dark', (tester) async {
    await shoot(tester,
        b: Brightness.dark, page: _page, file: 'sticker_dark.png');
  });

  testWidgets('sticker light', (tester) async {
    await shoot(tester,
        b: Brightness.light, page: _page, file: 'sticker_light.png');
  });
}