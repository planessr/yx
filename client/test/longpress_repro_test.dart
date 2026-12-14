import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/app_state.dart';
import 'package:yunxin_client/core/theme.dart';
import 'package:yunxin_client/models/models.dart';
import 'package:yunxin_client/pages/chat_page.dart';
import 'package:yunxin_client/widgets/frosted_action_menu.dart';

/// 复现：图片 / 视频 / 文件气泡长按弹不出菜单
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

  Future<void> run(WidgetTester tester, String type) async {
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
    expect(bubble, findsOneWidget);
    await tester.ensureVisible(bubble);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.longPress(bubble);
    await tester.pump(const Duration(milliseconds: 300));

    final menu = find.byType(FrostedActionMenu);
    debugPrint('TYPE=$type menu=${menu.evaluate().length}');
    expect(menu, findsOneWidget, reason: '$type 长按没有弹出菜单');
  }

  testWidgets('image long press', (t) => run(t, 'image'));
  testWidgets('video long press', (t) => run(t, 'video'));
  testWidgets('file long press', (t) => run(t, 'file'));
  testWidgets('text long press', (t) => run(t, 'text'));
}