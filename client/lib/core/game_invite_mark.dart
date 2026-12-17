/// 游戏邀请卡的文本约定：一行人话 + 一行标记。
///
/// 标记放最后一行，这样旧版客户端（还不认识卡片）看到的是
/// 「XX 邀请你来一局五子棋」，后面才跟一小串标记；
/// 会话列表里我们把整条缩成「〔游戏邀请〕五子棋」，不露原文。
library;

const String kInviteMark = '[[game:';

/// 拼一条邀请消息
String inviteText(String game, String detail) => '$detail\n$kInviteMark$game]]';

/// 认出这是哪一局游戏，不是邀请卡返回 null
String? gameOfInvite(String text) {
  final i = text.indexOf(kInviteMark);
  if (i < 0) return null;
  final rest = text.substring(i + kInviteMark.length);
  final j = rest.indexOf(']]');
  if (j <= 0) return null;
  return rest.substring(0, j);
}

/// 标记之前那句人话
String inviteLine(String text) {
  final i = text.indexOf(kInviteMark);
  final head = i < 0 ? text : text.substring(0, i);
  return head.trim();
}

/// 会话列表 / 通知栏用的一行摘要
String? inviteSummary(String text) {
  final g = gameOfInvite(text);
  if (g == null) return null;
  const names = {'gomoku': '五子棋', 'jump': '跳一跳', 'dice': '掷骰子大冒险'};
  final name = names[g] ?? '游戏';
  return '〔游戏邀请〕$name';
}
