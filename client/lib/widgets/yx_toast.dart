import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../core/theme.dart';

OverlayEntry? _cur;
VoidCallback? _curDismiss;

/// 全局统一的轻提示。
///
/// 取代系统 SnackBar：半透明毛玻璃胶囊，悬浮在底部但避开输入框，
/// 整条提示都不接管手势，所以它出现时依然能正常点屏幕、正常打字。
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
    final anim = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
    final dark = widget.dark;
    final accent = dark ? kBrand : kBrandDeep;

    return Positioned(
      left: 0,
      right: 0,
      bottom: widget.bottom,
      child: IgnorePointer(
        child: FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.22),
              end: Offset.zero,
            ).animate(anim),
            child: Center(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 34),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: dark
                          ? const Color(0x66000000)
                          : const Color(0x22000000),
                      blurRadius: 20,
                      offset: const Offset(0, 7),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        // 上亮下暗的一层薄玻璃，压在气泡上面也能分出层次
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: dark
                              ? const [Color(0xF0243140), Color(0xDD131C28)]
                              : const [Color(0xFBFFFFFF), Color(0xF0F4F7EE)],
                        ),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: dark
                              ? const Color(0x33FFFFFF)
                              : const Color(0x1F0E1621),
                          width: 0.9,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: accent,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: accent.withAlpha(130),
                                  blurRadius: 7,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 9),
                          Flexible(
                            child: Text(
                              widget.message,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13.8,
                                height: 1.32,
                                fontWeight: FontWeight.w500,
                                color: dark
                                    ? const Color(0xFFF2F6FB)
                                    : kBrandInk,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}