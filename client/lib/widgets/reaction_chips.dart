import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../core/yx_emoji.dart';

/// 消息上的表情回应：一排小胶囊。自己点过的亮一点，点一下切换。
class ReactionChips extends StatelessWidget {
  const ReactionChips({
    super.key,
    required this.reactions,
    required this.myId,
    required this.alignEnd,
    required this.onTap,
  });

  final Map<String, List<int>> reactions;
  final int myId;
  final bool alignEnd;
  final void Function(String emoji) onTap;

  @override
  Widget build(BuildContext context) {
    final entries = reactions.entries.where((e) => e.value.isNotEmpty).toList();
    if (entries.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4, right: 4),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
        children: [
          for (final e in entries)
            GestureDetector(
              onTap: () => onTap(e.key),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: e.value.contains(myId)
                      ? kBrand.withValues(alpha: 0.22)
                      : Yx.chip(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: e.value.contains(myId)
                        ? kBrand.withValues(alpha: 0.55)
                        : Colors.transparent,
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    YxEmojiText(
                      e.key,
                      size: 16,
                      style: const TextStyle(fontSize: 12),
                    ),
                    if (e.value.length > 1) ...[
                      const SizedBox(width: 3),
                      Text(
                        '${e.value.length}',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: Yx.dim(context),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}