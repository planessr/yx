import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/yx_emoji.dart';

/// 气泡里那块「引用」——左边一条竖线，上面是被引用人的名字，下面是摘要
class QuotedBubble extends StatelessWidget {
  final String name;
  final String text;

  /// 是不是自己发的气泡（自己这边颜色按深色文字走）
  final bool mine;

  const QuotedBubble({
    super.key,
    required this.name,
    required this.text,
    required this.mine,
  });

  @override
  Widget build(BuildContext context) {
    final fg = mine ? Yx.fg(context) : kBrandInk;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      decoration: BoxDecoration(
        color: (mine ? Colors.black : kBrandInk).withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: mine ? Yx.fg(context).withValues(alpha: 0.45) : kBrandDeep,
            width: 2.4,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: fg.withValues(alpha: 0.85),
            ),
          ),
          if (text.isNotEmpty)
            YxEmojiText(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.25,
                color: fg.withValues(alpha: 0.66),
              ),
            ),
        ],
      ),
    );
  }
}