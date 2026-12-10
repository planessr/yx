import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yunxin_client/core/api_client.dart';
import 'package:yunxin_client/core/realtime.dart';

/// 用客户端自己的网络代码去打真实运行的后端，
/// 验证"客户端 ↔ 服务端"确实能通，而不只是各自单测通过。
void main() {
  const base = 'http://localhost:8088';

  test('客户端与后端全链路联调：注册/登录/建会话/实时收发/历史/已读/重连', () async {
    final suffix = DateTime.now().millisecondsSinceEpoch % 1000000;

    final apiA = ApiClient(baseUrl: base);
    final apiB = ApiClient(baseUrl: base);

    // 1. 两个客户端各自注册
    final regA = await apiA.register('dart_a_$suffix', '123456', '甲客户端');
    final regB = await apiB.register('dart_b_$suffix', '123456', '乙客户端');
    apiA.token = regA['token'] as String;
    apiB.token = regB['token'] as String;
    final meA = await apiA.me();
    final meB = await apiB.me();
    expect(meA.nickname, '甲客户端');
    expect(meB.nickname, '乙客户端');

    // 2. 通过用户名搜索找到对方（通讯录页走的就是这条路）
    final found = await apiA.searchUsers('dart_b_$suffix');
    expect(found.length, 1);
    expect(found.first.id, meB.id);

    // 3. 建立私聊
    final chat = await apiA.createDirect(meB.id);
    expect(chat.title, '乙客户端');

    // 4. 两端实时通道都连上
    final readyA = Completer<bool>();
    final readyB = Completer<bool>();
    final gotByB = Completer<String>();
    final gotReplyByA = Completer<String>();
    final gotReadByA = Completer<int>();

    final rtA = RealtimeClient(() => apiA.wsUrl);
    final rtB = RealtimeClient(() => apiB.wsUrl);

    rtA.onEvent = (ev) {
      switch (ev['type']) {
        case 'ready':
          if (!readyA.isCompleted) readyA.complete(true);
          break;
        case 'message.new':
          final d = ev['data'] as Map<String, dynamic>;
          if ((d['sender_id'] as num).toInt() == meB.id && !gotReplyByA.isCompleted) {
            gotReplyByA.complete(d['text'] as String);
          }
          break;
        case 'read':
          final d = ev['data'] as Map<String, dynamic>;
          if (!gotReadByA.isCompleted) {
            gotReadByA.complete((d['last_read_message_id'] as num).toInt());
          }
          break;
      }
    };

    rtB.onEvent = (ev) {
      switch (ev['type']) {
        case 'ready':
          if (!readyB.isCompleted) readyB.complete(true);
          break;
        case 'message.new':
          final d = ev['data'] as Map<String, dynamic>;
          if ((d['sender_id'] as num).toInt() == meA.id && !gotByB.isCompleted) {
            gotByB.complete(d['text'] as String);
          }
          break;
      }
    };

    rtA.connect();
    rtB.connect();
    expect(await readyA.future.timeout(const Duration(seconds: 8)), true);
    expect(await readyB.future.timeout(const Duration(seconds: 8)), true);

    // 5. 甲发消息，乙必须实时收到
    final sent = await apiA.sendMessage(chat.id, '你好，这是来自 Flutter 客户端的消息', clientMsgId: 'dart-c1');
    expect(sent.id, greaterThan(0));
    expect(await gotByB.future.timeout(const Duration(seconds: 8)), '你好，这是来自 Flutter 客户端的消息');

    // 6. 乙回一条，验证双向
    final sentB = await apiB.sendMessage(chat.id, '收到，双向实时正常', clientMsgId: 'dart-c2');
    expect(sentB.id, greaterThan(sent.id));
    expect(await gotReplyByA.future.timeout(const Duration(seconds: 8)), '收到，双向实时正常');

    // 7. 拉历史
    final page = await apiA.messages(chat.id);
    expect(page.messages.length, 2);
    expect(page.messages.first.text, '你好，这是来自 Flutter 客户端的消息');
    expect(page.messages.last.text, '收到，双向实时正常');

    // 8. 乙标已读，甲通过实时通道拿到回执
    rtB.sendRead(chat.id, sent.id);
    final readId = await gotReadByA.future.timeout(const Duration(seconds: 8));
    expect(readId, sent.id);

    // 9. 会话列表（首页列表接口）
    final chats = await apiA.listChats();
    final target = chats.firstWhere((c) => c.id == chat.id);
    expect(target.peer!.id, meB.id);
    expect(target.lastMessage!.text, '收到，双向实时正常');
    expect(target.unreadCount, 1);

    // 10. 幂等：同一条消息重复提交不会产生第二条
    final again = await apiA.sendMessage(chat.id, '你好，这是来自 Flutter 客户端的消息', clientMsgId: 'dart-c1');
    expect(again.id, sent.id);
    final page2 = await apiA.messages(chat.id);
    expect(page2.messages.length, 2);

    // 11. 断线重连：重新连上后仍能收到新消息
    final readyAgain = Completer<bool>();
    final gotAfterReconnect = Completer<String>();
    rtB.close();
    final rtB2 = RealtimeClient(() => apiB.wsUrl);
    rtB2.onEvent = (ev) {
      if (ev['type'] == 'ready' && !readyAgain.isCompleted) readyAgain.complete(true);
      if (ev['type'] == 'message.new') {
        final d = ev['data'] as Map<String, dynamic>;
        if (!gotAfterReconnect.isCompleted) gotAfterReconnect.complete(d['text'] as String);
      }
    };
    rtB2.connect();
    expect(await readyAgain.future.timeout(const Duration(seconds: 8)), true);
    await apiA.sendMessage(chat.id, '重连之后还能收到吗', clientMsgId: 'dart-c3');
    expect(await gotAfterReconnect.future.timeout(const Duration(seconds: 8)), '重连之后还能收到吗');

    rtA.close();
    rtB2.close();
  }, timeout: const Timeout(Duration(seconds: 120)));
}