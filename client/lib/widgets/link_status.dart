import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/theme.dart';

/// 会呼吸的状态灯：像萤火虫一样由暗慢慢亮起来，再暗下去
/// 占位尺寸固定，只有颜色和光晕在变，不会带动页面其它元素跳动
class PulseDot extends StatefulWidget {
  final Color color;
  final double size;
  const PulseDot({super.key, required this.color, this.size = 9});

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat(reverse: true);

  late final Animation<double> _breathe =
      CurvedAnimation(parent: _c, curve: Curves.easeInOut);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final span = widget.size * 2.6;
    return SizedBox(
      width: span,
      height: span,
      child: Center(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _breathe,
            builder: (context, _) {
              final t = _breathe.value; // 0=最暗, 1=最亮
              return Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.color.withValues(alpha: 0.18 + 0.82 * t),
                  boxShadow: [
                    BoxShadow(
                      color: widget.color.withValues(alpha: 0.10 + 0.40 * t),
                      blurRadius: 2 + 6 * t,
                      spreadRadius: 0.5 + 1.2 * t,
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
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

  /// 只有灯，不带文字
  static Widget dotOnly(BuildContext c, LinkState s, {double size = 9}) =>
      PulseDot(color: colorOf(c, s), size: size);
}