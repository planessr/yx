import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 底部三个标签：对话 / 通讯录 / 我
/// 未读数按微信的放法挂在文字右上角
class YxBottomBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  final int chatUnread;
  final int contactUnread;

  const YxBottomBar({
    super.key,
    required this.index,
    required this.onTap,
    required this.chatUnread,
    required this.contactUnread,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    return Container(
      decoration: BoxDecoration(
        color: Yx.card(context),
        border: Border(top: BorderSide(color: Yx.line(context), width: 0.7)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 54,
          child: Row(
            children: [
              _item(
                context,
                i: 0,
                label: '对话',
                icon: Icons.chat_bubble_outline_rounded,
                activeIcon: Icons.chat_bubble_rounded,
                count: chatUnread,
                dark: dark,
              ),
              _item(
                context,
                i: 1,
                label: '通讯录',
                icon: Icons.people_outline_rounded,
                activeIcon: Icons.people_rounded,
                count: contactUnread,
                dark: dark,
              ),
              _item(
                context,
                i: 2,
                label: '我',
                icon: Icons.person_outline_rounded,
                activeIcon: Icons.person_rounded,
                count: 0,
                dark: dark,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context, {
    required int i,
    required String label,
    required IconData icon,
    required IconData activeIcon,
    required int count,
    required bool dark,
  }) {
    final active = index == i;
    final color = active ? Yx.accent(context) : Yx.dim(context);
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(i),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(active ? activeIcon : icon, size: 23, color: color),
            const SizedBox(height: 3),
            Stack(
              clipBehavior: Clip.none,
              children: [
                // 右侧留 4px，红点才不会咬到最后一个字
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.1,
                      color: color,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (count > 0)
                  Positioned(right: -13, top: -9, child: _pill(count)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _pill(int count) {
    return Container(
      constraints: const BoxConstraints(minWidth: 14),
      height: 14,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFFF3B30),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(
          fontSize: 9,
          height: 1.0,
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
