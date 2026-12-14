import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/widgets/bottom_bar.dart';
import 'package:yunxin_client/widgets/frosted_action_menu.dart';
import 'package:yunxin_client/widgets/quoted_bubble.dart';

/// 只用于出效果图，不参与业务逻辑
Future<void> _loadFonts() async {
  const cjk = 'test/_font.ttf';
  const latin = '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf';
  const icons =
      '/home/user/sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
  for (final f in const [cjk, icons]) {
    if (!File(f).existsSync()) return;
  }
  final cjkBytes = await File(cjk).readAsBytes();
  await (FontLoader('CJK')
        ..addFont(Future.value(ByteData.view(cjkBytes.buffer))))
      .load();
  const roboto =
      '/home/user/sdk/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf';
  if (File(roboto).existsSync()) {
    final rb = await File(roboto).readAsBytes();
    await (FontLoader('Roboto')
          ..addFont(Future.value(ByteData.view(rb.buffer))))
        .load();
  }
  if (File(latin).existsSync()) {
    final lb = await File(latin).readAsBytes();
    await (FontLoader('Latin')
          ..addFont(Future.value(ByteData.view(lb.buffer))))
        .load();
  }
  final iconBytes = await File(icons).readAsBytes();
  await (FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.view(iconBytes.buffer))))
      .load();
}

final _actions = <MenuAction>[
  MenuAction(icon: Icons.reply_rounded, label: '引用', onTap: () {}),
  MenuAction(icon: Icons.copy_rounded, label: '复制', onTap: () {}),
  MenuAction(icon: Icons.download_rounded, label: '保存', onTap: () {}),
  MenuAction(icon: Icons.ios_share_rounded, label: '分享', onTap: () {}),
  MenuAction(icon: Icons.forward_rounded, label: '转发', onTap: () {}),
  MenuAction(
    icon: Icons.delete_outline_rounded,
    label: '删除',
    danger: true,
    onTap: () {},
  ),
];

Widget _bubble({
  required bool mine,
  required String text,
  required String qName,
  required String qText,
}) {
  return Container(
    constraints: const BoxConstraints(maxWidth: 268),
    padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
    decoration: BoxDecoration(
      color: mine ? const Color(0xFF0E1621) : kBrand,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        QuotedBubble(name: qName, text: qText, mine: mine),
        Text(
          text,
          style: TextStyle(
            fontSize: 14,
            height: 1.35,
            color: mine ? Colors.white : kBrandInk,
          ),
        ),
      ],
    ),
  );
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('dark menu preview', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 2.0;

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          fontFamily: 'CJK',
          textTheme: const TextTheme()
              .apply(fontFamily: 'CJK'),
        ),
        home: Scaffold(
          backgroundColor: const Color(0xFF0B1220),
          body: RepaintBoundary(
            key: const Key('preview'),
            child: Stack(
            children: [
              Positioned.fill(child: CustomPaint(painter: _FakeChat(dark: true))),
              Positioned(
                right: 20,
                bottom: 60,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    FrostedActionMenu(
                      actions: _actions,
                      arrowX: FrostedActionMenu.widthFor(_actions.length) - 40,
                      above: true,
                      dark: true,
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: 250,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1D2836),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        '萤讯_0.1.0.apk\n17.1 MB · 点一下下载',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );

    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile('menu_preview.png'),
    );
  });

  testWidgets('light chat preview', (tester) async {
    tester.view.physicalSize = const Size(780, 1280);
    tester.view.devicePixelRatio = 2.0;

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.light,
          fontFamily: 'CJK',
          scaffoldBackgroundColor: const Color(0xFFF3F6EE),
          textTheme: const TextTheme().apply(fontFamily: 'CJK'),
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: const Key('preview'),
            child: Stack(
            children: [
              Positioned.fill(child: CustomPaint(painter: _FakeChat(dark: false))),
              Positioned(
                left: 14,
                top: 40,
                child: _bubble(
                  mine: false,
                  text: '安装包发你了，记得用 S3 那条直链',
                  qName: '萤讯团队',
                  qText: '[文件] 萤讯_0.1.0.apk',
                ),
              ),
              Positioned(
                right: 14,
                top: 150,
                child: _bubble(
                  mine: true,
                  text: '好，我这就装',
                  qName: '我',
                  qText: '安装包发你了，记得用 S3 那条直链',
                ),
              ),
              Positioned(
                left: 14,
                top: 340,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FrostedActionMenu(
                      actions: _actions,
                      arrowX: 40,
                      above: true,
                      dark: false,
                    ),
                    const SizedBox(height: 10),
                    _bubble(
                      mine: false,
                      text: '这个 apk 你点一下就能下，17.1 MB',
                      qName: '我',
                      qText: '好，我这就装',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );

    await expectLater(
      find.byKey(const Key('preview')),
      matchesGoldenFile('chat_preview.png'),
    );
  });

  testWidgets('bottom bar preview', (tester) async {
    tester.view.physicalSize = const Size(780, 200);
    tester.view.devicePixelRatio = 2.0;

    Future<void> shoot(Brightness b, int chat, int contact, String file) async {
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
              child: Center(
                child: YxBottomBar(
                  index: 0,
                  onTap: (_) {},
                  chatUnread: chat,
                  contactUnread: contact,
                ),
              ),
            ),
          ),
        ),
      );
      // 主题切换有 200ms 动画，等它走完再截图
      await tester.pump(const Duration(milliseconds: 400));
      await expectLater(
        find.byKey(const Key('preview')),
        matchesGoldenFile(file),
      );
    }

    await shoot(Brightness.light, 3, 12, 'tab_light.png');
    await shoot(Brightness.dark, 128, 0, 'tab_dark.png');
  });
}

/// 假聊天背景：色块 + 线条，用来看毛玻璃通透感
class _FakeChat extends CustomPainter {
  final bool dark;
  const _FakeChat({required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = dark ? const Color(0xFF0E1621) : const Color(0xFFEFF3E7),
    );
    final colors = dark
        ? const [
            Color(0xFFC6F04D),
            Color(0xFF2E4A2A),
            Color(0xFF22303F),
            Color(0xFF6E9A12),
          ]
        : const [
            Color(0xFFC6F04D),
            Color(0xFFDDE7CE),
            Color(0xFF6E9A12),
            Color(0xFFE7EDDD),
          ];
    for (var i = 0; i < 9; i++) {
      final p = Paint()
        ..color = colors[i % colors.length].withValues(alpha: 0.55);
      canvas.drawCircle(
        Offset(60.0 + (i * 137) % size.width, 70.0 + (i * 211) % size.height),
        46 + (i % 3) * 22,
        p,
      );
    }
    final line = Paint()
      ..color = (dark ? Colors.white : const Color(0xFF0E1621))
          .withValues(alpha: dark ? 0.10 : 0.06)
      ..strokeWidth = 2;
    for (var i = 0; i < 16; i++) {
      final y = 30.0 + i * 46;
      canvas.drawLine(Offset(20, y), Offset(size.width - 30, y), line);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}