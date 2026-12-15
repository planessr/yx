import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/theme.dart';
import '../core/video_call.dart';
import 'user_avatar.dart';

/// 视频通话小窗：App 内的浮层，不是系统画中画。
/// 只服务视频通话；语音那套保持原样没动。
class VideoCallWindow extends StatefulWidget {
  final VideoCallManager call;
  final VoidCallback onExpand;

  const VideoCallWindow({
    super.key,
    required this.call,
    required this.onExpand,
  });

  @override
  State<VideoCallWindow> createState() => _VideoCallWindowState();
}

class _VideoCallWindowState extends State<VideoCallWindow> {
  static Offset? _saved;

  Offset _pos = const Offset(-1, -1);
  bool _dragging = false;
  bool _overHangup = false;
  Size _screen = Size.zero;

  static const double _edge = 10;
  static const double _w = 96;
  static const double _h = 128;
  static const double _hang = 74;

  VideoCallManager get c => widget.call;

  bool get _visible =>
      c.minimized &&
      (c.state == CallState.active ||
          c.state == CallState.connecting ||
          c.state == CallState.outgoing ||
          c.state == CallState.incoming);

  @override
  void initState() {
    super.initState();
    c.addListener(_onCall);
  }

  @override
  void dispose() {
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
      _pos =
          _saved ?? Offset(screen.width - _w - _edge, screen.height * 0.22);
    }
    _pos = Offset(
      _pos.dx.clamp(_edge, screen.width - _w - _edge),
      _pos.dy.clamp(76.0, screen.height - _h - 96),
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
                              color: const Color(
                                0xFFE5484D,
                              ).withValues(alpha: 0.35),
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
                onLongPress: c.toggleCamera,
                onPanStart: (_) => setState(() => _dragging = true),
                onPanUpdate: (d) {
                  final next = _pos + d.delta;
                  setState(() {
                    _pos = Offset(
                      next.dx.clamp(0.0, _screen.width - _w),
                      next.dy.clamp(0.0, _screen.height - _h),
                    );
                    _overHangup = _hangRect.contains(
                      _pos + const Offset(_w / 2, _h / 2),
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
                  final left = _pos.dx + _w / 2 < _screen.width / 2;
                  setState(() {
                    _dragging = false;
                    _pos = Offset(
                      left ? _edge : _screen.width - _w - _edge,
                      _pos.dy.clamp(76.0, _screen.height - _h - 96),
                    );
                    _saved = _pos;
                  });
                },
                child: _card(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _card() {
    final hasRemote = c.remoteRenderer.srcObject != null;
    return Container(
      width: _w,
      height: _h,
      decoration: BoxDecoration(
        color: const Color(0xFF16212B),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: kBrand.withValues(alpha: _dragging ? 0.6 : 0.22),
          width: 1.2,
        ),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16)],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasRemote)
            RTCVideoView(
              c.remoteRenderer,
              objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              mirror: false,
            )
          else
            Center(
              child: UserAvatar(
                name: c.peerName.isEmpty ? '?' : c.peerName,
                id: c.peerId,
                size: 52,
              ),
            ),
          if (c.cameraOn && c.localRenderer.srcObject != null)
            Positioned(
              right: 5,
              top: 5,
              child: Container(
                width: 30,
                height: 42,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.25),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: RTCVideoView(
                  c.localRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  mirror: c.frontCamera,
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.55),
                  ],
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  GestureDetector(
                    onTap: c.toggleMute,
                    child: Icon(
                      c.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                      color: c.muted ? const Color(0xFFFFB020) : Colors.white,
                      size: 17,
                    ),
                  ),
                  GestureDetector(
                    onTap: c.hangup,
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: const BoxDecoration(
                        color: Color(0xFFE5484D),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.call_end_rounded,
                        color: Colors.white,
                        size: 15,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}