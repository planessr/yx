import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../core/theme.dart';

OverlayEntry? _cur;
VoidCallback? _curDismiss;

/// 全局统一的轻提示。
///
/// 取代系统 SnackBar：半透明毛玻璃胶囊，左边挂一枚萤讯的图标，
/// 悬浮在底部但避开输入框，整条提示都不接管手势，
/// 所以它出现时依然能点屏幕、正常打字。
///
/// 玻璃只做「模糊 + 半透明底色」：不描边、不投影、文字全程不透明，
/// 这样既保留了毛玻璃的质感，也不会在字上下压出那两道伪影线。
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
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(13, 9, 18, 9),
                        decoration: BoxDecoration(
                          // 一层薄玻璃：深色下压一点冷色，浅色下压一点白
                          color: dark
                              ? const Color(0x3D1A2433)
                              : const Color(0xC7FFFFFF),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 前面挂一枚自己的图标，一眼就知道是萤讯在说话
                            Container(
                              width: 21,
                              height: 21,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Image.asset(
                                'assets/logo.png',
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => const SizedBox(),
                              ),
                            ),
                            const SizedBox(width: 9),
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
