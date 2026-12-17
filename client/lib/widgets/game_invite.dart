import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../pages/dice_game_page.dart';
import '../pages/gomoku_page.dart';
import '../pages/jump_game_page.dart';

/// 游戏邀请卡：在聊天里发一条特殊文本，客户端把它画成一张卡，
/// 对方点一下就进同一个游戏页，进去之后两边自动握手对上。
///
/// 文本格式是「一行说明 + 一行标记」，标记放后面：
/// 万一哪天通知栏把原文露出来，看到的也是人话，不是一串代码。
const String kInviteMark = '[[game:';

String inviteText(String game, String detail) =>
    '$detail\n$kInviteMark$game]]';

/// 从消息文本里认出是哪一局游戏，不是邀请卡就返回 null
String? gameOfInvite(String text) {
  final i = text.indexOf(kInviteMark);
  if (i < 0) return null;
  final rest = text.substring(i + kInviteMark.length);
  final j = rest.indexOf(']]');
  if (j <= 0) return null;
  return rest.substring(0, j);
}

/// 邀请卡上那条说明（标记之前的部分）
String inviteLine(String text) {
  final i = text.indexOf(kInviteMark);
  final head = i < 0 ? text : text.substring(0, i);
  return head.trim();
}

class GameMeta {
  const GameMeta(this.key, this.title, this.tag, this.accent, this.icon);

  final String key;
  final String title;
  final String tag;
  final Color accent;
  final IconData icon;

  static const gomoku = GameMeta(
    'gomoku',
    '五子棋',
    '对战 · 轮流',
    Color(0xFF8A7BEA),
    Icons.grid_3x3_rounded,
  );
  static const jump = GameMeta(
    'jump',
    '跳一跳',
    '对战 · 比分',
    Color(0xFF3FA9C9),
    Icons.vertical_align_top_rounded,
  );
  static const dice = GameMeta(
    'dice',
    '掷骰子大冒险',
    '情侣 · 轮流',
    Color(0xFFF48FB1),
    Icons.casino_rounded,
  );

  static const all = [gomoku, jump, dice];

  static GameMeta? of(String? key) {
    for (final g in all) {
      if (g.key == key) return g;
    }
    return null;
  }
}

/// 点开邀请卡：按卡里的游戏进对应页面
void openInvitedGame(
  BuildContext context,
  AppState app,
  Chat chat,
  String game, {
  required String peerName,
}) {
  final meta = GameMeta.of(game);
  if (meta == null) return;
  final peerId = chat.peer?.id ?? 0;
  final peerAvatar = chat.peer?.avatar ?? '';
  final myName = app.me?.nickname ?? '我';
  Widget page;
  switch (meta.key) {
    case 'gomoku':
      page = GomokuPage(
        app: app,
        chatId: chat.id,
        peerId: peerId,
        peerAvatar: peerAvatar,
        myName: myName,
        peerName: peerName,
      );
      break;
    case 'dice':
      page = DiceGamePage(
        app: app,
        chatId: chat.id,
        peerId: peerId,
        peerAvatar: peerAvatar,
        myName: myName,
        peerName: peerName,
      );
      break;
    default:
      page = JumpGamePage(
        app: app,
        chatId: chat.id,
        peerId: peerId,
        peerName: peerName,
      );
  }
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
}

/// 聊天里那张邀请卡
class GameInviteCard extends StatelessWidget {
  const GameInviteCard({
    super.key,
    required this.game,
    required this.line,
    required this.mine,
    required this.onTap,
  });

  final GameMeta game;

  /// 卡上的那句话，比如「溜溜 邀请你来一局五子棋」
  final String line;
  final bool mine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final bg = dark ? const Color(0xFF18212B) : Colors.white;
    final lineColor = dark ? const Color(0xFF1F2A35) : const Color(0xFFE6EAEF);

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 232,
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: game.accent.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.3 : 0.07),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 顶部一条淡色带，让卡片有游戏感
            Container(
              height: 4,
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(16),
                ),
                gradient: LinearGradient(
                  colors: [
                    game.accent.withValues(alpha: 0.9),
                    game.accent.withValues(alpha: 0.25),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: game.accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(game.icon, size: 21, color: game.accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                game.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: Yx.fg(context),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: game.accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                game.tag,
                                style: TextStyle(
                                  fontSize: 8.5,
                                  fontWeight: FontWeight.w700,
                                  color: game.accent,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          line.isEmpty ? '邀请你来一局' : line,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.3,
                            color: Yx.dim(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
              decoration: BoxDecoration(
                color: lineColor,
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Text(
                    mine ? '邀请已发出，等 TA 进来' : '点这里进去一起玩',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: mine ? Yx.dim(context) : game.accent,
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 11,
                    color: game.accent.withValues(alpha: 0.8),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}