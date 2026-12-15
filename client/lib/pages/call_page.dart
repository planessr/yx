import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/call_manager.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../widgets/user_avatar.dart';

/// 全屏通话界面：呼出、来电、通话中、结束共用一套
class CallPage extends StatefulWidget {
  final CallManager call;
  const CallPage({super.key, required this.call});

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  Timer? _ring;
  bool _sounded = false;

  @override
  void initState() {
    super.initState();
    widget.call.addListener(_sync);
    _sync();
    // 全屏来电界面已经顶在最前面了，把上面那条横幅通知撤掉，免得压着头像
    NativeBridge.dismissCallBanner();
  }

  @override
  void dispose() {
    widget.call.removeListener(_sync);
    _ring?.cancel();
    super.dispose();
  }

  void _sync() {
    final s = widget.call.state;
    // 通话期间允许原生把界面缩成小窗；
    // ringing 单独传过去，原生靠它区分"正在响铃"和"已经接通"——
    // 混在一起会导致来电刚响就被当成接通而停铃（上一版就是这么把铃声掐没的）
    NativeBridge.setCallActive(
      s != CallState.idle && s != CallState.ended,
      ringing: s == CallState.incoming,
      callId: widget.call.callId,
    );
    final shouldRing = s == CallState.incoming;
    if (shouldRing && _ring == null) {
      _startRing();
    } else if (!shouldRing) {
      _stopRing();
      // 界面这一层也补一枪原生停铃：铃声是原生起的，Dart 侧漏一次就一边通话一边响
      if (s != CallState.idle) NativeBridge.stopCallRing(widget.call.callId);
    }
    if (mounted) setState(() {});
  }

  void _startRing() {
    _ring?.cancel();
    _sounded = false;
    // 用震动加提示音顶一下，正式铃声由系统通知负责
    _ring = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      HapticFeedback.heavyImpact();
      if (!_sounded) {
        _sounded = true;
        SystemSound.play(SystemSoundType.alert);
      }
    });
    HapticFeedback.heavyImpact();
  }

  void _stopRing() {
    _ring?.cancel();
    _ring = null;
  }

  String _statusText() {
    final c = widget.call;
    switch (c.state) {
      case CallState.outgoing:
        return '正在呼叫…';
      case CallState.incoming:
        return '邀请你进行语音通话';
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
    final c = widget.call;
    final s = c.state;

    final compact =
        MediaQuery.of(context).size.width < 340 &&
        MediaQuery.of(context).size.height < 520;
    if (compact) return _compactView(c, s);

    return PopScope(
      canPop: s == CallState.ended || s == CallState.idle,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (s == CallState.incoming) {
          c.reject();
          return;
        }
        // 通话中按返回 = 缩成小窗挂着，跟微信一样；挂断要点红色按钮
        if (s == CallState.outgoing) {
          c.cancel();
          return;
        }
        c.minimize();
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B141C),
        body: SafeArea(
          child: Stack(
            children: [
              Column(
                children: [
                  const Spacer(flex: 2),
                  _avatar(c, s),
                  const SizedBox(height: 28),
                  Text(
                    c.peerName.isEmpty ? '未知用户' : c.peerName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _statusText(),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      fontSize: 15,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  // 接通了却听不到：直接说出来，别让人对着屏幕猜
                  if (s == CallState.active && c.audioHint.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(
                        top: 8,
                        left: 40,
                        right: 40,
                      ),
                      child: Text(
                        c.audioHint,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFFFFB020),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  // 接通不了的时候把最近一步显示出来，卡在哪一眼就知道
                  if ((s == CallState.connecting ||
                          s == CallState.outgoing ||
                          (s == CallState.active && c.audioHint.isNotEmpty)) &&
                      c.lastDiag.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(
                        top: 8,
                        left: 40,
                        right: 40,
                      ),
                      child: Text(
                        c.lastDiag,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.35),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  const Spacer(flex: 3),
                  _actions(c, s),
                  const SizedBox(height: 42),
                ],
              ),
              // 收起成小窗：跟返回键一个效果，但看得见摸得着
              if (s == CallState.active || s == CallState.connecting)
                Positioned(
                  left: 4,
                  top: 4,
                  child: IconButton(
                    tooltip: '收起成小窗',
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: Colors.white.withValues(alpha: 0.75),
                      size: 28,
                    ),
                    onPressed: () {
                      c.minimize();
                      Navigator.of(context).pop();
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 画中画小窗里的样子：只留头像、名字、计时和一个挂断键
  Widget _compactView(CallManager c, CallState s) {
    final active = s == CallState.active || s == CallState.connecting;
    return Scaffold(
      backgroundColor: const Color(0xFF0B141C),
      body: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UserAvatar(
                  name: c.peerName.isEmpty ? '?' : c.peerName,
                  id: c.peerId,
                  size: 64,
                ),
                const SizedBox(height: 8),
                Text(
                  c.peerName.isEmpty ? '未知用户' : c.peerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _statusText(),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.6),
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 10),
                InkWell(
                  onTap: active
                      ? c.hangup
                      : (s == CallState.incoming ? c.reject : c.cancel),
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: const BoxDecoration(
                      color: Color(0xFFE5484D),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.call_end_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _avatar(CallManager c, CallState s) {
    final ringing = s == CallState.outgoing || s == CallState.incoming;
    Widget inner = UserAvatar(
      name: c.peerName.isEmpty ? '?' : c.peerName,
      id: c.peerId,
      size: 116,
    );

    if (!ringing) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: kBrand.withValues(alpha: 0.5), width: 2),
        ),
        child: inner,
      );
    }

    return _Ripple(child: inner);
  }

  Widget _actions(CallManager c, CallState s) {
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
            icon: Icons.call_rounded,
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
          const SizedBox(width: 26),
          _RoundButton(
            icon: Icons.volume_up_rounded,
            color: c.speaker
                ? Colors.white
                : Colors.white.withValues(alpha: 0.14),
            iconColor: c.speaker ? const Color(0xFF14181F) : Colors.white,
            label: c.speaker ? '免提中' : '免提',
            onTap: c.toggleSpeaker,
          ),
          const SizedBox(width: 26),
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
          radius: 40,
          child: Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: iconColor, size: 30),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ],
    );
  }
}

/// 呼叫中的呼吸动画
class _Ripple extends StatefulWidget {
  final Widget child;
  const _Ripple({required this.child});

  @override
  State<_Ripple> createState() => _RippleState();
}

class _RippleState extends State<_Ripple> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl;

  @override
  void initState() {
    super.initState();
    _ctl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctl,
      builder: (context, _) {
        return Stack(
          alignment: Alignment.center,
          children: [
            for (final offset in [0.0, 0.5])
              Builder(
                builder: (context) {
                  final t = ((_ctl.value + offset) % 1.0);
                  final size = 116 + t * 46;
                  return Opacity(
                    opacity: (1 - t) * 0.28,
                    child: Container(
                      width: size,
                      height: size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: kBrand, width: 2),
                      ),
                    ),
                  );
                },
              ),
            widget.child,
          ],
        );
      },
    );
  }
}
