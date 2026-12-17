import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/theme.dart';
import '../models/models.dart';

/// 聊天页里飘着的那只萤火虫。
///
/// 可以随手拖到聊天区任意位置，松手自动吸到左右最近的边——
/// 拖到中间挡着看消息的时候，它自己会让开。
/// 拍拍它：随机比个爱心、或者原地跳几下，做完再进养成页。
class PetFloating extends StatefulWidget {
  final PetState pet;
  final VoidCallback onTap;

  /// 用来记位置的会话 id，同一个会话下次还停在原地
  final int chatId;

  const PetFloating({
    super.key,
    required this.pet,
    required this.onTap,
    required this.chatId,
  });

  @override
  State<PetFloating> createState() => _PetFloatingState();
}

class _PetFloatingState extends State<PetFloating>
    with TickerProviderStateMixin {
  /// 每个会话记住自己的位置
  static final Map<int, Offset> _spots = {};

  /// 拍一拍反应：1 = 比爱心，2 = 跳几下
  late final AnimationController _react = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  int _reactKind = 0;
  int _hops = 3;
  double _reactHop = 0;
  double _reactSquish = 0;
  double _heart = 0;
  double _heartT = 0;
  bool _reacting = false;
  final Random _rnd = Random();

  late final AnimationController _idle = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 7),
  )..repeat();

  Offset _pos = const Offset(-1, -1);
  bool _dragging = false;
  Size _box = Size.zero;

  /// 圆形光晕的直径，比本体大一圈
  static const double _glow = 76;

  /// 吸边后本体离屏幕边留的缝，只有 2——贴着边但不切掉翅膀
  static const double _edge = 2;

  bool get _light => widget.pet.vibe >= 40;

  /// 本体多大：越小只越秀气，星萤最大；拖动时略放大一点点
  double get _bugSize {
    final form = _form(widget.pet.level);
    final base = const [0.0, 32.0, 36.0, 40.0, 43.0, 46.0][form.clamp(1, 5)];
    return _dragging ? base + 4 : base;
  }

  /// 光晕比本体大，所以要往外让出去，不然看着离边很远
  double get _pad => (_glow - _bugSize) / 2;

  void _place(Size box) {
    if (_pos.dx < 0) {
      // 默认就贴在左边、靠上一点，不挡消息也不挡输入框
      _pos = _spots[widget.chatId] ?? Offset(_edge, box.height * 0.12);
    }
    _pos = Offset(
      _pos.dx.clamp(0.0, max(0.0, box.width - _bugSize)),
      _pos.dy.clamp(0.0, max(0.0, box.height - _bugSize)),
    );
  }

  @override
  void initState() {
    super.initState();
    _react.addListener(_onReactTick);
    _react.addStatusListener((st) {
      if (st == AnimationStatus.completed && _reacting) {
        _reacting = false;
        if (mounted) widget.onTap();
      }
    });
  }

  @override
  void dispose() {
    _idle.dispose();
    _react.dispose();
    super.dispose();
  }

  void _onReactTick() {
    final v = _react.value.clamp(0.0, 1.0);
    if (_reactKind == 1) {
      // 比爱心：爱心从头顶冒出来，放大再飘走，身体轻轻抬一下
      setState(() {
        _heartT = v;
        _heart = sin(pi * v).clamp(0.0, 1.0);
        _reactHop = 0.16 * sin(pi * v);
        _reactSquish = 0.3 * sin(pi * v);
      });
    } else if (_reactKind == 2) {
      // 跳几下：2–4 个小跳，落地时压扁一点
      final phase = v * _hops;
      final frac = phase - phase.floor();
      final air = sin(pi * frac).clamp(0.0, 1.0);
      final landing = v < 1 ? (1 - air) : 0.0;
      setState(() {
        _heart = 0;
        _reactHop = air;
        _reactSquish = (landing * landing * 0.5).clamp(0.0, 0.5);
      });
    }
  }

  void _handleTap() {
    if (_reacting || _dragging) return;
    HapticFeedback.selectionClick();
    _react.stop();
    if (_rnd.nextBool()) {
      _reactKind = 1;
      _react.duration = const Duration(milliseconds: 850);
    } else {
      _reactKind = 2;
      _hops = 2 + _rnd.nextInt(3);
      _react.duration = Duration(milliseconds: 210 * _hops + 260);
    }
    _react.reset();
    _heart = 0;
    _heartT = 0;
    _reactHop = 0;
    _reactSquish = 0;
    _reacting = true;
    _react.forward();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _box = Size(box.maxWidth, box.maxHeight);
        _place(_box);
        return Stack(
          children: [
            Positioned(
              left: _pos.dx - _pad,
              top: _pos.dy - _pad,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _handleTap,
                onPanStart: (_) {
                  // 拖动时打断没做完的拍一拍反应
                  _reacting = false;
                  _react.stop();
                  _heart = 0;
                  _reactHop = 0;
                  setState(() => _dragging = true);
                },
                onPanUpdate: (d) {
                  final next = _pos + d.delta;
                  setState(() {
                    _pos = Offset(
                      next.dx.clamp(0.0, max(0.0, _box.width - _bugSize)),
                      next.dy.clamp(0.0, max(0.0, _box.height - _bugSize)),
                    );
                  });
                },
                onPanEnd: (_) {
                  // 松手吸边：离哪边近就去哪边，上下位置保持不动
                  final left = _pos.dx + _bugSize / 2 < _box.width / 2;
                  setState(() {
                    _dragging = false;
                    _pos = Offset(
                      left ? _edge : _box.width - _bugSize - _edge,
                      _pos.dy.clamp(0.0, max(0.0, _box.height - _bugSize)),
                    );
                    _spots[widget.chatId] = _pos;
                  });
                },
                child: _bug(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _bug() {
    return SizedBox(
      width: _glow,
      height: _glow,
      child: AnimatedBuilder(
        animation: Listenable.merge([_idle, _react]),
        builder: (_, __) {
          final t = _idle.value * pi * 2;
          // 上下轻轻浮，光一呼一吸；心情差就暗、飘得也慢
          final bob = sin(t) * (_dragging ? 0 : 2.6);
          // 拍一拍小跳：跳起来最高 24 像素
          final hopY = _reactHop * 24;
          final lum = _light ? 0.26 + 0.14 * sin(t * 2) : 0.10;
          return Transform.translate(
            offset: Offset(0, bob - hopY),
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  Container(
                    width: _dragging ? _glow : _glow * 0.86,
                    height: _dragging ? _glow : _glow * 0.86,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          kBrand.withValues(
                            alpha: (_dragging ? lum + 0.16 : lum) * 0.9,
                          ),
                          kBrand.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                  Transform.scale(
                    scaleX: 1 + _reactSquish * 0.14,
                    scaleY: 1 - _reactSquish * 0.16,
                    alignment: Alignment.bottomCenter,
                    child: Image.asset(
                      'assets/pet/f${_form(widget.pet.level)}.png',
                      width: _bugSize,
                      height: _bugSize,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                  if (_heart > 0) ...[
                    Positioned(
                      top: -6 - _heartT * 22,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity: _heart.clamp(0.0, 1.0),
                          child: Center(
                            child: Transform.scale(
                              scale: 0.4 + _heart * 0.62,
                              child: CustomPaint(
                                size: const Size(26, 24),
                                painter: _MiniHeartPainter(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 6 - _heartT * 34,
                      left: 40 + _heartT * 8,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity: (_heart * 0.75).clamp(0.0, 1.0),
                          child: Transform.scale(
                            scale: 0.4 + _heart * 0.5,
                            child: CustomPaint(
                              size: const Size(14, 13),
                              painter: _MiniHeartPainter(
                                color: const Color(0xFFFF9EBB),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 和养成页同一套形态换算（1 萤火 … 5 星萤）
int _form(int level) {
  if (level >= 8) return 5;
  if (level >= 6) return 4;
  if (level >= 4) return 3;
  if (level >= 2) return 2;
  return 1;
}

/// 拍一拍冒出来的小爱心
class _MiniHeartPainter extends CustomPainter {
  _MiniHeartPainter({this.color = const Color(0xFFFF6B9E)});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.5, h * 0.92)
      ..cubicTo(w * 0.05, h * 0.62, w * 0.02, h * 0.30, w * 0.24, h * 0.18)
      ..cubicTo(w * 0.38, h * 0.10, w * 0.48, h * 0.20, w * 0.5, h * 0.30)
      ..cubicTo(w * 0.52, h * 0.20, w * 0.62, h * 0.10, w * 0.76, h * 0.18)
      ..cubicTo(w * 0.98, h * 0.30, w * 0.95, h * 0.62, w * 0.5, h * 0.92)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawCircle(
      Offset(w * 0.30, h * 0.32),
      w * 0.07,
      Paint()..color = Colors.white.withValues(alpha: 0.75),
    );
  }

  @override
  bool shouldRepaint(covariant _MiniHeartPainter old) => old.color != color;
}
