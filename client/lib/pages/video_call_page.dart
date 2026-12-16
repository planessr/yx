import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../core/video_call.dart';
import '../widgets/user_avatar.dart';

/// 视频通话全屏页：跟语音通话完全独立，互不干扰
class VideoCallPage extends StatefulWidget {
  final VideoCallManager call;
  const VideoCallPage({super.key, required this.call});

  @override
  State<VideoCallPage> createState() => _VideoCallPageState();
}

class _VideoCallPageState extends State<VideoCallPage> {
  Timer? _ring;

  VideoCallManager get c => widget.call;

  @override
  void initState() {
    super.initState();
    c.addListener(_sync);
    _sync();
    NativeBridge.dismissCallBanner();
  }

  @override
  void dispose() {
    c.removeListener(_sync);
    _ring?.cancel();
    super.dispose();
  }

  void _sync() {
    final s = c.state;
    // 响铃阶段也要让原生知道"在通话里"，但传 ringing 免得它把铃声停掉
    NativeBridge.setCallActive(
      s != CallState.idle && s != CallState.ended,
      ringing: s == CallState.incoming,
      callId: c.callId,
    );
    if (s == CallState.incoming) {
      _ring ??= Timer.periodic(const Duration(milliseconds: 1200), (_) {
        HapticFeedback.heavyImpact();
      });
    } else {
      _ring?.cancel();
      _ring = null;
    }
    if (mounted) setState(() {});
  }

  String _status() {
    switch (c.state) {
      case CallState.outgoing:
        return '正在呼叫…';
      case CallState.incoming:
        return '邀请你视频通话';
      case CallState.connecting:
        return '正在接通…';
      case CallState.active:
        final d = c.duration;
        final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
        final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
        return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
      case CallState.ended:
        return c.endReason.isEmpty ? '通话结束' : c.endReason;
      case CallState.idle:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = c.state;
    final live = s == CallState.active || s == CallState.connecting;
    return PopScope(
      canPop: s == CallState.ended || s == CallState.idle,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (s == CallState.incoming) {
          c.reject();
          return;
        }
        // 通话中按返回 = 缩成 App 内的小窗，接着聊别的
        c.minimize();
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B141C),
        body: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFF0B141C)),
            if (live && c.remoteRenderer.srcObject != null)
              RTCVideoView(
                c.remoteRenderer,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                mirror: false,
              )
            else
              _waiting(s),

            // 顶部信息条
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(18, 8, 10, 18),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.45),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Row(
                    children: [
                      if (live)
                        _glass(Icons.close_fullscreen_rounded, () {
                          c.minimize();
                          Navigator.of(context).pop();
                        }),
                      if (live) const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              c.peerName.isEmpty ? '未知用户' : c.peerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _status(),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12.5,
                                fontFeatures: const [
                                  ui.FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      _switchCamChip(),
                    ],
                  ),
                ),
              ),
            ),

            // 自己的画面
            if (live)
              Positioned(
                right: 14,
                top: MediaQuery.of(context).padding.top + 78,
                child: GestureDetector(
                  onTap: c.switchCamera,
                  child: Container(
                    width: 96,
                    height: 132,
                    decoration: BoxDecoration(
                      color: const Color(0xFF16212B),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      boxShadow: const [
                        BoxShadow(color: Colors.black38, blurRadius: 14),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: c.cameraOn && c.localRenderer.srcObject != null
                        ? RTCVideoView(
                            c.localRenderer,
                            objectFit: RTCVideoViewObjectFit
                                .RTCVideoViewObjectFitCover,
                            mirror: c.frontCamera,
                          )
                        : Center(
                            child: Icon(
                              c.cameraOn
                                  ? Icons.videocam_outlined
                                  : Icons.videocam_off_rounded,
                              color: Colors.white54,
                              size: 26,
                            ),
                          ),
                  ),
                ),
              ),

            // 底部按钮
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Container(
                  padding: const EdgeInsets.only(top: 22, bottom: 34),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.6),
                      ],
                    ),
                  ),
                  child: _actions(s),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _waiting(CallState s) {
    final ringing = s == CallState.outgoing || s == CallState.incoming;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: kBrand.withValues(alpha: ringing ? 0.35 : 0.55),
                width: 2,
              ),
            ),
            child: UserAvatar(
              name: c.peerName.isEmpty ? '?' : c.peerName,
              id: c.peerId,
              size: 116,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            c.peerName.isEmpty ? '未知用户' : c.peerName,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 21,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            s == CallState.connecting ? '正在接通…' : '画面马上就来',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.55),
              fontSize: 13,
            ),
          ),
          if (c.videoHint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8, left: 40, right: 40),
              child: Text(
                c.videoHint,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFFFB020), fontSize: 12),
              ),
            ),
          if (s == CallState.active && c.audioHint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8, left: 40, right: 40),
              child: Text(
                c.audioHint,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFFFB020), fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _switchCamChip() {
    if (c.state != CallState.active && c.state != CallState.connecting) {
      return const SizedBox.shrink();
    }
    return GestureDetector(
      onTap: c.switchCamera,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.32),
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cameraswitch_rounded, color: Colors.white, size: 15),
            SizedBox(width: 4),
            Text('翻转', style: TextStyle(color: Colors.white, fontSize: 11.5)),
          ],
        ),
      ),
    );
  }

  Widget _actions(CallState s) {
    if (s == CallState.incoming) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _RoundButton(
            icon: Icons.call_end_rounded,
            color: const Color(0xFFE5484D),
            label: '拒绝',
            onTap: c.reject,
          ),
          const SizedBox(width: 70),
          _RoundButton(
            icon: Icons.videocam_rounded,
            color: const Color(0xFF30C48D),
            label: '接听',
            onTap: c.accept,
          ),
        ],
      );
    }
    if (s == CallState.outgoing) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _RoundButton(
            icon: Icons.call_end_rounded,
            color: const Color(0xFFE5484D),
            label: '取消',
            onTap: c.cancel,
          ),
        ],
      );
    }
    if (s == CallState.active || s == CallState.connecting) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _RoundButton(
            icon: c.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            color: c.muted
                ? Colors.white
                : Colors.white.withValues(alpha: 0.14),
            iconColor: c.muted ? const Color(0xFF14181F) : Colors.white,
            label: c.muted ? '已静音' : '静音',
            onTap: c.toggleMute,
          ),
          const SizedBox(width: 20),
          _RoundButton(
            icon: c.cameraOn
                ? Icons.videocam_rounded
                : Icons.videocam_off_rounded,
            color: c.cameraOn
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.white,
            iconColor: c.cameraOn ? Colors.white : const Color(0xFF14181F),
            label: c.cameraOn ? '摄像头' : '已关闭',
            onTap: c.toggleCamera,
          ),
          const SizedBox(width: 20),
          _RoundButton(
            icon: Icons.call_end_rounded,
            color: const Color(0xFFE5484D),
            label: '挂断',
            onTap: c.hangup,
          ),
        ],
      );
    }
    return const SizedBox(height: 70);
  }

  Widget _glass(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.32),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 19),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color iconColor;
  final String label;
  final VoidCallback onTap;

  const _RoundButton({
    required this.icon,
    required this.color,
    required this.label,
    required this.onTap,
    this.iconColor = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkResponse(
          onTap: onTap,
          radius: 38,
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: iconColor, size: 27),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 11.5),
        ),
      ],
    );
  }
}
