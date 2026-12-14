import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 长按消息菜单里的一项
class MenuAction {
  final IconData icon;
  final String label;
  final bool danger;
  final VoidCallback onTap;

  const MenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });
}

/// 贴着消息气泡的小菜单：毛玻璃背景、横向一排、圆角，带一个指向气泡的尖角
class FrostedActionMenu extends StatelessWidget {
  final List<MenuAction> actions;

  /// 尖角在菜单宽度内的横向位置
  final double arrowX;

  /// true = 菜单在气泡上方（尖角朝下），false = 在下方（尖角朝上）
  final bool above;

  final bool dark;

  const FrostedActionMenu({
    super.key,
    required this.actions,
    required this.arrowX,
    required this.above,
    required this.dark,
  });

  static const double itemWidth = 58;
  static const double height = 66;

  static double widthFor(int count) => count * itemWidth + 12;

  @override
  Widget build(BuildContext context) {
    final glass = (dark ? const Color(0xFF1A2230) : Colors.white).withValues(
      alpha: dark ? 0.72 : 0.80,
    );
    final lineColor = (dark ? Colors.white : Colors.black).withValues(
      alpha: dark ? 0.12 : 0.07,
    );
    final ax = arrowX.clamp(18.0, widthFor(actions.length) - 18.0);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              height: height,
              decoration: BoxDecoration(
                color: glass,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: lineColor, width: 0.8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [for (final a in actions) _item(a)],
              ),
            ),
          ),
        ),
        Positioned(
          left: ax - 7,
          top: above ? height - 6 : -6,
          child: Transform.rotate(
            angle: 0.7854,
            child: Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                color: glass,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: lineColor, width: 0.8),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _item(MenuAction a) {
    final color = a.danger
        ? const Color(0xFFFF5F6D)
        : (dark ? Colors.white : const Color(0xFF1B2430));
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: a.onTap,
      child: SizedBox(
        width: 54,
        height: 58,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(a.icon, size: 20, color: color),
            const SizedBox(height: 5),
            Text(
              a.label,
              style: TextStyle(
                fontSize: 11,
                height: 1.1,
                color: color,
                fontWeight: FontWeight.w500,
                // 关掉继承来的上下划线，不然每个字底下会多一条横线
                decoration: TextDecoration.none,
                decorationColor: Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}