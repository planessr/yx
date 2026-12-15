import 'package:flutter/material.dart';

import '../core/call_manager.dart';
import '../core/theme.dart';
import 'user_avatar.dart';

/// 语音通话小窗：App 内浮层，不是系统画中画。
/// 圆形头像 + 呼吸光环，右下角挂断；拖动跟手，松手吸边，拖到底部红区挂断。
class VoiceCallWindow extends StatefulWidget {
  final CallManager call;
  final VoidCallback onExpand;

  const VoiceCallWindow({
    super.key,
    required this.call,
    required this.onExpand,
  });

  @override
  State<VoiceCallWindow> createState() => _VoiceCallWindowState();
}

class _VoiceCallWindowState extends State<VoiceCallWindow>
    with SingleTickerProviderStateMixin {
  static Offset? _saved;

  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  Offset _pos = const Offset(-1, -1);
  bool _dragging = false;
  bool _overHangup = false;
  Size _screen = Size.zero;

  static const double _edge = 10;
  static const double _d = 62; // 圆形直径
  static const double _hang = 74;

  CallManager get c => widget.call;

  bool get _visible => c.minimized && c.inCall;

  @override
  void initState() {
    super.initState();
    c.addListener(_onCall);
    _breath.repeat(reverse: true);
  }

  @override
  void dispose() {
    _breath.dispose();
    c.removeListener(_onCall);
    super.dispose();
  }

  void _onCall() {
    if (mounted) setState(() {});
  }

  Rect get _hangRect => Rect.fromCenter(
    center: Offset(_screen.width / 2, _screen.height - 96),
    width: _hang + 40,
    height: _hang + 40,
  );

  void _place(Size screen) {
    if (_pos.dx < 0) {
      _pos = _saved ?? Offset(screen.width - _d - _edge, screen.height * 0.24);
    }
    _pos = Offset(
      _pos.dx.clamp(_edge, screen.width - _d - _edge),
      _pos.dy.clamp(76.0, screen.height - _d - 96),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        _screen = Size(box.maxWidth, box.maxHeight);
        _place(_screen);
        return Stack(
          children: [
            if (_dragging)
              Positioned(
                left: _screen.width / 2 - _hang / 2,
                top: _screen.height - 96 - _hang / 2,
                child: AnimatedScale(
                  scale: _overHangup ? 1.12 : 1,
                  duration: const Duration(milliseconds: 120),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: _hang,
                        height: _hang,
                        decoration: BoxDecoration(
                          color: _overHangup
                              ? const Color(0xFFE5484D)
                              : const Color(0xFFE5484D).withValues(alpha: 0.75),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFFE5484D)
                                  .withValues(alpha: 0.35),
                              blurRadius: 18,
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.call_end_rounded,
                          color: Colors.white,
                          size: 30,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        '拖到这里挂断',
                        style: TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            Positioned(
              left: _pos.dx,
              top: _pos.dy,
              child: GestureDetector(
                onTap: widget.onExpand,
                onLongPress: c.toggleMute,
                onPanStart: (_) => setState(() => _dragging = true),
                onPanUpdate: (d) {
                  final next = _pos + d.delta;
                  setState(() {
                    _pos = Offset(
                      next.dx.clamp(0.0, _screen.width - _d),
                      next.dy.clamp(0.0, _screen.height - _d),
                    );
                    _overHangup = _hangRect.contains(
                      _pos + const Offset(_d / 2, _d / 2),
                    );
                  });
                },
                onPanEnd: (_) {
                  if (_overHangup) {
                    setState(() {
                      _dragging = false;
                      _overHangup = false;
                    });
                    c.hangup();
                    return;
                  }
                  final left = _pos.dx + _d / 2 < _screen.width / 2;
                  setState(() {
                    _dragging = false;
                    _pos = Offset(
                      left ? _edge : _screen.width - _d - _edge,
                      _pos.dy.clamp(76.0, _screen.height - _d - 96),
                    );
                    _saved = _pos;
                  });
                },
                child: _bubble(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _bubble() {
    return SizedBox(
      width: _d + 16,
      height: _d + 16,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 呼吸光环：只说明"还在通话里"，不抢视线
          AnimatedBuilder(
            animation: _breath,
            builder: (_, __) => Container(
              width: _d + 16,
              height: _d + 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kBrand.withValues(alpha: 0.10 + 0.10 * _breath.value),
              ),
            ),
          ),
          Container(
            width: _d,
            height: _d,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: kBrand.withValues(alpha: _dragging ? 0.85 : 0.45),
                width: 1.6,
              ),
              boxShadow: const [
                BoxShadow(color: Colors.black54, blurRadius: 14),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: UserAvatar(
              name: c.peerName.isEmpty ? '?' : c.peerName,
              id: c.peerId,
              size: _d,
            ),
          ),
          if (c.muted)
            Positioned(
              left: 0,
              bottom: 6,
              child: Container(
                width: 20,
                height: 20,
                decoration: const BoxDecoration(
                  color: Color(0xFFFFB020),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.mic_off_rounded,
                  color: Colors.white,
                  size: 12,
                ),
              ),
            ),
          Positioned(
            right: 0,
            bottom: 2,
            child: GestureDetector(
              onTap: c.hangup,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5484D),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF0B141C), width: 2),
                ),
                child: const Icon(
                  Icons.call_end_rounded,
                  color: Colors.white,
                  size: 14,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
