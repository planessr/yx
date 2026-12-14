import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/widgets/frosted_action_menu.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final f = File('test/_font.ttf');
    final loader = FontLoader('CJK')
      ..addFont(Future.value(f.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    final icons = File(
      '/home/user/sdk/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    final il = FontLoader('MaterialIcons')
      ..addFont(Future.value(icons.readAsBytesSync().buffer.asByteData()));
    await il.load();
  });

  testWidgets('narrow menu 6 items', (tester) async {
    tester.view.physicalSize = const Size(720, 400);
    tester.view.devicePixelRatio = 2.0;
    final base = AppTheme.dark();
    final theme = base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: 'CJK'),
    );
    const acts = [
      MenuAction(icon: Icons.reply_rounded, label: '引用', onTap: _noop),
      MenuAction(icon: Icons.swap_horiz_rounded, label: '更换', onTap: _noop),
      MenuAction(icon: Icons.download_rounded, label: '保存', onTap: _noop),
      MenuAction(icon: Icons.ios_share_rounded, label: '分享', onTap: _noop),
      MenuAction(icon: Icons.forward_rounded, label: '转发', onTap: _noop),
      MenuAction(
        icon: Icons.delete_outline_rounded,
        label: '删除',
        danger: true,
        onTap: _noop,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Builder(
          builder: (c) => Scaffold(
            backgroundColor: const Color(0xFF0B131C),
            body: Center(
              child: SizedBox(
                width: 360 - 16,
                child: const FrostedActionMenu(
                  actions: acts,
                  arrowX: 300,
                  above: false,
                  dark: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('menu_narrow.png'),
    );
  });
}

void _noop() {}
