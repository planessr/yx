import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/models/models.dart';
import 'package:yunxin_client/pages/chat_page.dart';
import 'package:yunxin_client/widgets/frosted_action_menu.dart';

/// 长按：按住不动要弹菜单；按着滑动不能弹（否则翻记录就乱弹）
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final m =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      const MethodChannel('com.yingxun.im/service'),
      (call) async => true,
    );
    m.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
  });

  Future<void> pumpPage(WidgetTester tester, String type) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.view.physicalSize = const Size(780, 1600);
    tester.view.devicePixelRatio = 2.0;

    final app = AppState();
    app.me = const User(
      id: 1,
      username: 'me',
      nickname: '我',
      avatar: '',
      online: true,
      lastSeen: 0,
    );
    const peer = User(
      id: 2,
      username: 'peer',
      nickname: '溜溜',
      avatar: '',
      online: true,
      lastSeen: 0,
    );
    const chat = Chat(
      id: 1,
      type: 'direct',
      title: '溜溜',
      peer: peer,
      unreadCount: 0,
      updatedAt: 0,
    );
    app.chats.add(chat);
    app.messages[1] = [
      Message(
        id: 10,
        chatId: 1,
        senderId: 2,
        clientMsgId: 'a',
        type: type,
        text: '文字',
        replyTo: 0,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        media: const Media(id: 5, url: 'x', size: 1234, name: 'a.jpg'),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.dark(), home: ChatPage(app: app, chat: chat)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final bubble = find.byKey(const ValueKey('bubble-10-a'));
    expect(bubble, findsOneWidget);
    await tester.ensureVisible(bubble);
    await tester.pump(const Duration(milliseconds: 100));
  }

  for (final type in ['image', 'file']) {
    testWidgets('$type 点一下不弹菜单（照旧打开预览）', (tester) async {
      await pumpPage(tester, type);
      await tester.tap(find.byKey(const ValueKey('bubble-10-a')));
      await tester.pump(const Duration(milliseconds: 400));
      debugPrint(
        'TAP $type menu=${find.byType(FrostedActionMenu).evaluate().length}',
      );
      expect(find.byType(FrostedActionMenu), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });
  }

  for (final type in ['image', 'video', 'file', 'text']) {
    testWidgets('$type 按住不动会弹菜单', (tester) async {
      await pumpPage(tester, type);
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('bubble-10-a'))),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final menu = find.byType(FrostedActionMenu);
      debugPrint('HOLD $type menu=${menu.evaluate().length}');
      expect(menu, findsOneWidget);
      await g.up();
      await tester.pump(const Duration(milliseconds: 200));
      // 手指抬起那一下不能被当成点击把菜单关掉
      expect(find.byType(FrostedActionMenu), findsOneWidget);
      // 把页面里那些「对方正在输入」之类的定时器跑完，测试收尾才干净
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('$type 按住后滑动不弹菜单', (tester) async {
      await pumpPage(tester, type);
      final g = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('bubble-10-a'))),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await g.moveBy(const Offset(0, 120));
      await tester.pump(const Duration(milliseconds: 500));
      debugPrint(
        'DRAG $type menu=${find.byType(FrostedActionMenu).evaluate().length}',
      );
      expect(find.byType(FrostedActionMenu), findsNothing);
      await g.up();
      await tester.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('从首页 push 进来的聊天页也能弹菜单', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.view.physicalSize = const Size(780, 1600);
    tester.view.devicePixelRatio = 2.0;
    final app = AppState();
    app.me = const User(
      id: 1,
      username: 'me',
      nickname: '我',
      avatar: '',
      online: true,
      lastSeen: 0,
    );
    const peer = User(
      id: 2,
      username: 'peer',
      nickname: '溜溜',
      avatar: '',
      online: true,
      lastSeen: 0,
    );
    const chat = Chat(
      id: 1,
      type: 'direct',
      title: '溜溜',
      peer: peer,
      unreadCount: 0,
      updatedAt: 0,
    );
    app.chats.add(chat);
    app.messages[1] = [
      Message(
        id: 10,
        chatId: 1,
        senderId: 2,
        clientMsgId: 'a',
        type: 'file',
        text: '',
        replyTo: 0,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        media: const Media(id: 5, url: 'x', size: 1234, name: 'a.jpg'),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(
                    builder: (_) => ChatPage(app: app, chat: chat),
                  ),
                ),
                child: const Text('进'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    final bubble = find.byKey(const ValueKey('bubble-10-a'));
    expect(bubble, findsOneWidget);
    final g = await tester.startGesture(tester.getCenter(bubble));
    await tester.pump(const Duration(milliseconds: 500));
    debugPrint(
      'PUSHED file menu=${find.byType(FrostedActionMenu).evaluate().length}',
    );
    expect(find.byType(FrostedActionMenu), findsOneWidget);
    await g.up();
    await tester.pump(const Duration(seconds: 10));
  });

  // 窄屏 + 自己发的文件（6 个菜单项，比屏幕还宽）：以前这里 clamp 会抛异常，菜单直接不显示
  for (final w in [320.0, 360.0, 390.0]) {
    testWidgets('宽 ${w.toInt()} 的屏幕长按自己的文件也能弹菜单', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      tester.view.physicalSize = Size(w * 2, 1600);
      tester.view.devicePixelRatio = 2.0;
      final app = AppState();
      app.me = const User(
        id: 1,
        username: 'me',
        nickname: '我',
        avatar: '',
        online: true,
        lastSeen: 0,
      );
      const peer = User(
        id: 2,
        username: 'peer',
        nickname: '溜溜',
        avatar: '',
        online: true,
        lastSeen: 0,
      );
      const chat = Chat(
        id: 1,
        type: 'direct',
        title: '溜溜',
        peer: peer,
        unreadCount: 0,
        updatedAt: 0,
      );
      app.chats.add(chat);
      app.messages[1] = [
        Message(
          id: 10,
          chatId: 1,
          senderId: 1, // 自己发的：引用/更换/保存/分享/转发/删除，六项
          clientMsgId: 'a',
          type: 'file',
          text: '',
          replyTo: 0,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          media: const Media(id: 5, url: 'x', size: 1234, name: 'a.jpg'),
        ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: ChatPage(app: app, chat: chat),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final bubble = find.byKey(const ValueKey('bubble-10-a'));
      await tester.ensureVisible(bubble);
      final g = await tester.startGesture(tester.getCenter(bubble));
      await tester.pump(const Duration(milliseconds: 500));
      debugPrint(
        'NARROW ${w.toInt()} menu=${find.byType(FrostedActionMenu).evaluate().length}',
      );
      expect(find.byType(FrostedActionMenu), findsOneWidget);
      expect(tester.takeException(), isNull);
      await g.up();
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
