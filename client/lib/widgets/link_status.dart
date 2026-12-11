import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';

/// 会呼吸的状态点：连上呼吸绿、连接中呼吸黄、失败呼吸红
class PulseDot extends StatefulWidget {
  final Color color;
  final double size;
  const PulseDot({super.key, required this.color, this.size = 8});

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        final glow = widget.size * (1.9 + t * 0.6);
        return SizedBox(
          width: glow,
          height: glow,
          child: Center(
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 外圈光晕，跟着呼吸放大缩小
                Container(
                  width: glow,
                  height: glow,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(alpha: 0.10 + 0.16 * (1 - t)),
                  ),
                ),
                Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(alpha: 0.65 + 0.35 * t),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class LinkStatus {
  static Color colorOf(BuildContext c, LinkState s) {
    switch (s) {
      case LinkState.connected:
        return Yx.accent(c);
      case LinkState.connecting:
        return const Color(0xFFFFC53D);
      case LinkState.failed:
        return const Color(0xFFFF5A52);
    }
  }

  static String labelOf(LinkState s) {
    switch (s) {
      case LinkState.connected:
        return '已连接';
      case LinkState.connecting:
        return '连接中';
      case LinkState.failed:
        return '连接失败';
    }
  }

  /// 点 + 文字，首页标题栏和「我」页面共用
  static Widget badge(
    BuildContext c,
    LinkState s, {
    double fontSize = 13,
    FontWeight weight = FontWeight.w600,
  }) {
    final color = colorOf(c, s);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PulseDot(color: color, size: 8),
        const SizedBox(width: 2),
        Text(
          labelOf(s),
          style: TextStyle(fontSize: fontSize, color: color, fontWeight: weight),
        ),
      ],
    );
  }

  /// 只有点，不带文字（空间紧张时用）
  static Widget dotOnly(BuildContext c, LinkState s) =>
      PulseDot(color: colorOf(c, s), size: 8);
}