import 'dart:math';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../models/models.dart';

/// 聊天页里飘着的那只萤火虫。
///
/// 可以随手拖到聊天区任意位置，松手自动吸到左右最近的边——
/// 拖到中间挡着看消息的时候，它自己会让开。
/// 点它进养成页。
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
    with SingleTickerProviderStateMixin {
  /// 每个会话记住自己的位置
  static final Map<int, Offset> _spots = {};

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
  void dispose() {
    _idle.dispose();
    super.dispose();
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
                onTap: widget.onTap,
                onPanStart: (_) => setState(() => _dragging = true),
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
        animation: _idle,
        builder: (_, __) {
          final t = _idle.value * pi * 2;
          // 上下轻轻浮，光一呼一吸；心情差就暗、飘得也慢
          final bob = sin(t) * (_dragging ? 0 : 2.6);
          final lum = _light ? 0.26 + 0.14 * sin(t * 2) : 0.10;
          return Transform.translate(
            offset: Offset(0, bob),
            child: Center(
              child: Stack(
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
                  Image.asset(
                    'assets/pet/f${_form(widget.pet.level)}.png',
                    width: _bugSize,
                    height: _bugSize,
                    filterQuality: FilterQuality.medium,
                  ),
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
