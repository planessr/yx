import 'dart:async';
import 'package:flutter/material.dart';

import '../core/theme.dart';

OverlayEntry? _cur;
VoidCallback? _curDismiss;

/// 全局统一的轻提示。
///
/// 取代系统 SnackBar：纯色胶囊，悬浮在底部但避开输入框，
/// 整条提示都不接管手势，所以它出现时依然能点屏幕、正常打字。
///
/// 这里刻意做到「零图层、零装饰线」：
/// 不用 BackdropFilter、不用 FadeTransition/Opacity 淡入、不画描边、不画阴影，
/// 淡入淡出全靠背景色和文字色自己插值。之前那两条横线就是模糊层/阴影在
/// 部分安卓机型上的边缘伪影，这套写法从根上没有能画线的东西。
void yxToast(
  BuildContext context,
  String message, {
  Duration duration = const Duration(milliseconds: 2200),
  double lift = 0,
}) {
  final text = message.trim();
  if (text.isEmpty) return;

  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  final mq = MediaQuery.maybeOf(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final bottom = (mq?.viewInsets.bottom ?? 0) + 30 + lift;

  // 连着弹多条时，新的顶掉旧的，不在屏幕上堆一串
  _curDismiss?.call();
  _curDismiss = null;

  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _YxToastLayer(
      message: text,
      duration: duration,
      bottom: bottom,
      dark: dark,
      onGone: () {
        if (entry.mounted) entry.remove();
        if (identical(_cur, entry)) {
          _cur = null;
          _curDismiss = null;
        }
      },
    ),
  );
  _cur = entry;
  _curDismiss = () {
    if (entry.mounted) entry.remove();
  };
  overlay.insert(entry);
}

class _YxToastLayer extends StatefulWidget {
  const _YxToastLayer({
    required this.message,
    required this.duration,
    required this.bottom,
    required this.dark,
    required this.onGone,
  });

  final String message;
  final Duration duration;
  final double bottom;
  final bool dark;
  final VoidCallback onGone;

  @override
  State<_YxToastLayer> createState() => _YxToastLayerState();
}

class _YxToastLayerState extends State<_YxToastLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 210),
  )..forward();

  @override
  void initState() {
    super.initState();
    Future.delayed(widget.duration, () async {
      if (!mounted) return;
      await _c.reverse();
      if (mounted) widget.onGone();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final base = dark ? const Color(0xFF1C2735) : const Color(0xFFFFFFFF);
    final fg = dark ? const Color(0xFFF2F6FB) : kBrandInk;

    return Positioned(
      left: 0,
      right: 0,
      bottom: widget.bottom,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = Curves.easeOutCubic.transform(_c.value.clamp(0.0, 1.0));
            return Padding(
              padding: EdgeInsets.only(bottom: (1 - t) * 8),
              child: Center(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 34),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  // 只有一块圆角纯色，没有描边、没有阴影、没有模糊，
                  // 也不做半透明淡入：文字一旦带透明度，部分安卓机型就会在
                  // 字下面压出两道绿线，所以这里全程不透明、不建图层。
                  decoration: BoxDecoration(
                    color: base,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 前面挂一枚自己的图标，一眼就知道是萤讯在说话
                      SizedBox(
                        width: 19,
                        height: 19,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: Image.asset(
                            'assets/logo.png',
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => const SizedBox(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text.rich(
                          TextSpan(
                            text: widget.message,
                            style: TextStyle(
                              fontSize: 13.8,
                              height: 1.32,
                              fontWeight: FontWeight.w500,
                              // 明确关死上下划线，任何继承来的装饰线都不生效
                              decoration: TextDecoration.none,
                              decorationColor: Colors.transparent,
                              color: fg,
                            ),
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}