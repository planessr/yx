import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/yx_toast.dart';

/// 一起养的萤火虫。
///
/// 两个人共养一只：说话、喂食、摸摸头、逗它玩都会让它长大。
/// 长时间没人管，心情会往下掉，尾巴上的光就暗了。
/// 画面全部现画：翅膀一直在扑，尾巴的光一呼一吸，
/// 摸一下会缩一下再弹回来，喂食有光点飞过去，逗它会原地蹦一下。
class PetPage extends StatefulWidget {
  const PetPage({
    super.key,
    required this.app,
    required this.chatId,
    required this.peerName,
  });

  final AppState app;
  final int chatId;
  final String peerName;

  @override
  State<PetPage> createState() => _PetPageState();
}

class _PetPageState extends State<PetPage> with TickerProviderStateMixin {
  late final AnimationController _idle;
  late final AnimationController _action;

  PetState? _pet;
  bool _loading = true;
  String _err = '';

  /// 正在做的动作：feed / touch / play
  String _doing = '';
  double _squish = 0; // 0 正常，1 压扁
  double _hop = 0; // 0 站地上，1 蹦到最高
  double _burst = 0; // 光点迸开的进度 0..1
  int _burstGain = 0;
  double _burstAt = -10;

  @override
  void initState() {
    super.initState();
    _idle = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();
    _action = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    );
    _action.addListener(_onActionTick);
    widget.app.petEvent.addListener(_onPeerEvent);
    _load();
  }

  @override
  void dispose() {
    widget.app.petEvent.removeListener(_onPeerEvent);
    _idle.dispose();
    _action.dispose();
    super.dispose();
  }

  double get _t => _idle.value * 12; // 秒

  void _onActionTick() {
    final v = _action.value;
    setState(() {
      // 前半段压下去，后半段弹回来
      _squish = v < 0.35 ? v / 0.35 : (1 - (v - 0.35) / 0.65);
      _hop = sin(pi * v.clamp(0.0, 1.0));
      if (v > 0.35) {
        _burst = ((v - 0.35) / 0.65).clamp(0.0, 1.0);
      }
    });
  }

  void _onPeerEvent() {
    final d = widget.app.petEvent.value;
    if (d == null || !mounted) return;
    if ((d['chat_id'] as num?)?.toInt() != widget.chatId) return;
    if ((d['from'] as num?)?.toInt() == widget.app.me?.id) return;
    final g = (d['gain'] as num?)?.toInt() ?? 0;
    setState(() {
      _burstGain = g;
      _burstAt = 0;
      _burst = 0.02;
      _hop = 0;
    });
    _action.forward(from: 0);
    _load(silent: true);
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final p = await widget.app.loadPet(widget.chatId);
      if (!mounted) return;
      setState(() {
        _pet = p;
        _loading = false;
        _err = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _err = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _do(String kind) async {
    if (_doing.isNotEmpty) return;
    final p = _pet;
    if (p == null) return;
    if (kind == 'feed' && p.feedsLeft <= 0) {
      yxToast(context, '今天已经喂过三次了，它也吃不下了');
      HapticFeedback.lightImpact();
      return;
    }
    if (kind == 'play' && p.playsLeft <= 0) {
      yxToast(context, '今天玩够了，明天再逗它');
      return;
    }
    if (kind == 'touch' && !p.canTouch) {
      final s = (p.touchLeftMs / 1000).ceil();
      yxToast(context, '它刚被摸过，${s ~/ 60} 分 ${s % 60} 秒后再来');
      return;
    }
    setState(() => _doing = kind);
    HapticFeedback.mediumImpact();
    _burst = 0;
    _burstAt = 0;
    _action.forward(from: 0);
    try {
      final np = await widget.app.petAction(widget.chatId, kind);
      if (!mounted) return;
      setState(() {
        _pet = np;
        _burstGain = np.gain;
      });
    } catch (e) {
      if (!mounted) return;
      yxToast(context, e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _doing = '');
    }
  }

  Future<void> _rename() async {
    final p = _pet;
    if (p == null) return;
    final ctl = TextEditingController(text: p.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('给它起个名字'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLength: 8,
          decoration: const InputDecoration(hintText: '小灯笼'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('算了'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
            child: const Text('就叫这个'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == p.name) return;
    try {
      final np = await widget.app.renamePet(widget.chatId, name);
      if (!mounted) return;
      setState(() => _pet = np);
      yxToast(context, '以后它就叫「${np.name}」了');
    } catch (e) {
      if (!mounted) return;
      yxToast(context, e.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _pet;
    return Scaffold(
      backgroundColor: const Color(0xFF07101A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07101A),
        foregroundColor: const Color(0xFFE9EEF4),
        title: Text(p == null ? '一起养萤火虫' : p.name),
        actions: [
          IconButton(
            tooltip: '改名字',
            icon: const Icon(Icons.edit_rounded, size: 20),
            onPressed: p == null ? null : _rename,
          ),
          IconButton(
            tooltip: '怎么养',
            icon: const Icon(Icons.help_outline_rounded, size: 21),
            onPressed: _showHelp,
          ),
        ],
      ),
      body: _loading
          ? const Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : _err.isNotEmpty
          ? _errorView()
          : Column(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (p!.canTouch) {
                        _do('touch');
                      } else {
                        setState(() => _squish = 0);
                        _action.forward(from: 0);
                        HapticFeedback.selectionClick();
                      }
                    },
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: AnimatedBuilder(
                            animation: _idle,
                            builder: (_, _) => CustomPaint(
                              painter: _FireflyPainter(
                                t: _t,
                                squish: _squish,
                                hop: _hop,
                                burst: _burst,
                                burstGain: _burstGain,
                                vibe: p!.vibe,
                                level: p.level,
                                stage: p.stage,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 14,
                          child: _headline(p!),
                        ),
                      ],
                    ),
                  ),
                ),
                _bottom(p!),
              ],
            ),
    );
  }

  Widget _errorView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            '萤火虫没找到',
            style: TextStyle(color: Color(0xFFE9EEF4), fontSize: 15),
          ),
          const SizedBox(height: 8),
          Text(
            _err,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFF8695A6), fontSize: 12),
          ),
          const SizedBox(height: 14),
          FilledButton(onPressed: _load, child: const Text('再试一次')),
        ],
      ),
    );
  }

  Widget _headline(PetState p) {
    return Column(
      children: [
        Text(
          p.stage,
          style: TextStyle(
            fontSize: 12,
            letterSpacing: 4,
            color: kBrand.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '和 ${widget.peerName} 一起养的第 ${p.days} 天',
          style: const TextStyle(fontSize: 12.5, color: Color(0xFF8695A6)),
        ),
      ],
    );
  }

  Widget _bottom(PetState p) => _petBottom(
    context,
    p,
    onFeed: () => _do('feed'),
    onTouch: () => _do('touch'),
    onPlay: () => _do('play'),
  );

  void _showHelp() {
    showDialog(
      context: context,
      builder: (ctx) {
        final dark = Yx.dark(ctx);
        return AlertDialog(
          backgroundColor: Yx.card(ctx),
          title: Text('怎么养这只萤火虫', style: TextStyle(color: Yx.fg(ctx))),
          content: Text(
            '· 在聊天里说话，每条 +1 成长，一天最多 40 点\n'
            '· 喂食每天 3 次，每次 +9 成长\n'
            '· 摸摸头 20 分钟一次，+2 成长\n'
            '· 逗它玩每天 2 次，每次 +6 成长\n'
            '· 连续照料会攒「连续照看天数」\n'
            '· 长时间没人理，心情会慢慢掉下去，光也会变暗\n\n'
            '成长到一定值会升级：萤火 → 小萤 → 亮萤 → 大萤 → 星萤。',
            style: TextStyle(
              fontSize: 13,
              height: 1.7,
              color: dark ? const Color(0xFFB8C4D0) : kBrandInk,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }
}

// ------------------------------------------------------------------ 画

class _FireflyPainter extends CustomPainter {
  _FireflyPainter({
    required this.t,
    required this.squish,
    required this.hop,
    required this.burst,
    required this.burstGain,
    required this.vibe,
    required this.level,
    required this.stage,
  });

  final double t;
  final double squish;
  final double hop;
  final double burst;
  final int burstGain;
  final int vibe;
  final int level;
  final String stage;

  @override
  void paint(Canvas canvas, Size size) {
    _night(canvas, size);

    final cx = size.width / 2;
    final cy = size.height * 0.54;
    // 心情差的时候光就暗
    final bright = 0.45 + (vibe / 100) * 0.55;

    // 悬停：慢慢起落
    final float = sin(t * 1.15) * 7;
    final hopY = -hop * 46;

    // 叶子
    _leaf(canvas, Offset(cx, cy + 74), size.width * 0.46, t);

    canvas.save();
    canvas.translate(cx, cy + float + hopY);
    final sc = 1.22 + level * 0.032;
    canvas.scale(sc);
    // 压扁：横向撑开一点、纵向压下去一点
    canvas.scale(1 + squish * 0.12, 1 - squish * 0.16);

    // 尾巴那一团光
    _tailGlow(canvas, bright);

    // 翅膀（在身后）
    _wings(canvas, bright);

    // 身体
    _body(canvas, bright);

    canvas.restore();

    // 迸开的光点和 "+9"
    if (burst > 0 && burst < 1) {
      _sparks(canvas, Offset(cx, cy + float + hopY), burst, bright);
      if (burstGain > 0)
        _gainText(canvas, Offset(cx, cy + float + hopY - 108), burst);
    }

    // 周围本来就有的小亮点
    _motes(canvas, size, bright);
  }

  void _night(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -0.15),
          radius: 1.05,
          colors: [Color(0xFF12202B), Color(0xFF07101A)],
        ).createShader(rect),
    );

    // 远处的草叶，压得很暗
    final grass = Paint()
      ..color = const Color(0xFF0E1D1E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 9; i++) {
      final x = size.width * (0.04 + i * 0.115);
      final h = 26.0 + (i % 3) * 16;
      final sway = sin(t * 0.8 + i) * 4;
      final base = size.height * 0.93;
      canvas.drawPath(
        Path()
          ..moveTo(x, base)
          ..quadraticBezierTo(
            x + sway,
            base - h * 0.6,
            x + sway * 1.8,
            base - h,
          ),
        grass,
      );
    }

    // 地面的一点反光
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(size.width / 2, size.height * 0.9),
        width: size.width * 0.8,
        height: 40,
      ),
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                const Color(0xFF1C2E24).withValues(alpha: 0.85),
                const Color(0xFF07101A).withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCenter(
                center: Offset(size.width / 2, size.height * 0.9),
                width: size.width * 0.8,
                height: 40,
              ),
            ),
    );
  }

  void _leaf(Canvas canvas, Offset c, double w, double t) {
    // 身下的一点接触阴影，让萤火虫看着是浮在叶子上而不是贴在空中
    canvas.drawOval(
      Rect.fromCenter(center: Offset(c.dx, c.dy - 40), width: 46, height: 12),
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                Colors.black.withValues(alpha: 0.32),
                Colors.black.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCenter(
                center: Offset(c.dx, c.dy - 40),
                width: 46,
                height: 12,
              ),
            ),
    );

    // 叶身：左右两个弧收在尖端
    final path = Path()
      ..moveTo(c.dx - w, c.dy - 2)
      ..cubicTo(
        c.dx - w * 0.55,
        c.dy - 30,
        c.dx + w * 0.45,
        c.dy - 26,
        c.dx + w,
        c.dy - 1,
      )
      ..cubicTo(
        c.dx + w * 0.42,
        c.dy + 20,
        c.dx - w * 0.52,
        c.dy + 22,
        c.dx - w,
        c.dy - 2,
      )
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2A5741), Color(0xFF0F221B)],
        ).createShader(Rect.fromLTWH(c.dx - w, c.dy - 30, w * 2, 52)),
    );
    // 高光边
    canvas.drawPath(
      Path()
        ..moveTo(c.dx - w * 0.92, c.dy - 3)
        ..cubicTo(
          c.dx - w * 0.5,
          c.dy - 26,
          c.dx + w * 0.4,
          c.dy - 23,
          c.dx + w * 0.92,
          c.dy - 2,
        ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFF3E7A5B).withValues(alpha: 0.75),
    );
    // 叶脉
    canvas.drawPath(
      Path()
        ..moveTo(c.dx - w * 0.9, c.dy)
        ..quadraticBezierTo(c.dx, c.dy - 6, c.dx + w * 0.92, c.dy - 2),
      Paint()
        ..color = const Color(0xFF356B4E).withValues(alpha: 0.8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3,
    );
    // 尾巴的光落在叶子上
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(c.dx, c.dy - 6),
        width: w * 0.75,
        height: 30,
      ),
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                kBrand.withValues(alpha: 0.26),
                kBrand.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCenter(
                center: Offset(c.dx, c.dy - 6),
                width: w * 0.75,
                height: 30,
              ),
            ),
    );
  }

  /// 尾巴上的光：一呼一吸
  void _tailGlow(Canvas canvas, double bright) {
    final beat = 0.85 + 0.15 * sin(t * 2.2);
    final r = 64.0 * beat * (0.7 + bright * 0.4);
    final c = const Offset(0, 20);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          colors: [
            kBrand.withValues(alpha: 0.55 * bright),
            const Color(0xFFE4FF7A).withValues(alpha: 0.18 * bright),
            kBrand.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  void _wings(Canvas canvas, double bright) {
    // 扑翅膀：一秒钟五六下，前后翅错开一点
    final f = sin(t * 2 * pi * 5.2);
    final fore = 0.42 + 0.30 * f;
    final hind = 0.38 + 0.26 * sin(t * 2 * pi * 5.2 - 0.6);

    for (final dir in [-1.0, 1.0]) {
      _wing(canvas, dir, -18, fore, 46.0, 64.0, bright, true);
      _wing(canvas, dir, -4, hind, 36.0, 50.0, bright, false);
    }
  }

  void _wing(
    Canvas canvas,
    double dir,
    double pivotY,
    double angle,
    double w,
    double h,
    double bright,
    bool fore,
  ) {
    canvas.save();
    canvas.translate(0, pivotY);
    canvas.rotate(dir * (0.30 + angle));
    canvas.scale(dir, 1);
    final path = Path()
      ..moveTo(0, 0)
      ..cubicTo(w * 0.30, -h * 0.86, w * 1.08, -h * 0.74, w * 1.02, -h * 0.10)
      ..cubicTo(w * 0.98, h * 0.40, w * 0.34, h * 0.30, 0, 0)
      ..close();
    final rect = Rect.fromLTWH(0, -h, w * 1.3, h * 1.3);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xFFDFF7FF)
                .withValues(alpha: (fore ? 0.42 : 0.30) * (0.6 + bright * 0.4)),
            const Color(0xFF9FE8C8)
                .withValues(alpha: (fore ? 0.22 : 0.16) * bright),
          ],
        ).createShader(rect),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0xFFEAFBFF).withValues(alpha: 0.5 * bright),
    );
    // 翅脉
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.06, -h * 0.04)
        ..quadraticBezierTo(w * 0.45, -h * 0.32, w * 0.86, -h * 0.02),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = const Color(0xFFEAFBFF).withValues(alpha: 0.30 * bright),
    );
    canvas.restore();
  }

  void _body(Canvas canvas, double bright) {
    // 整体轮廓：上面一截是头，往下鼓成发光的肚子，一整块，别拼成一坨
    final body = Path()
      ..moveTo(0, -50)
      ..cubicTo(24, -50, 32, -30, 32, -8)
      ..cubicTo(32, 22, 20, 50, 0, 50)
      ..cubicTo(-20, 50, -32, 22, -32, -8)
      ..cubicTo(-32, -30, -24, -50, 0, -50)
      ..close();
    final bodyRect = Rect.fromLTWH(-32, -50, 64, 100);
    canvas.drawPath(
      body,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF4C5B3A),
            Color(0xFF5E7530),
            Color(0xFF8FB53C),
            Color(0xFFD8F25C),
          ],
          stops: [0.0, 0.32, 0.66, 1.0],
        ).createShader(bodyRect),
    );
    // 肚子那一块再亮一圈，像灯芯
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(0, 26), width: 44, height: 42),
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                const Color(0xFFFDFFB8).withValues(alpha: 0.95),
                const Color(0xFFE8FF7C).withValues(alpha: 0.35),
                const Color(0xFFE8FF7C).withValues(alpha: 0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ).createShader(
              Rect.fromCenter(
                center: const Offset(0, 26),
                width: 44,
                height: 42,
              ),
            ),
    );
    // 腹部一节一节
    final seg = Paint()
      ..color = const Color(0xFF6E8A28).withValues(alpha: 0.30)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    for (var i = 0; i < 3; i++) {
      final y = 8 + i * 12.0;
      final w = 22.0 + i * 3.4;
      canvas.drawPath(
        Path()
          ..moveTo(-w, y)
          ..quadraticBezierTo(0, y + 6, w, y),
        seg,
      );
    }
    // 边缘一圈亮光，让它从夜里浮出来
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xFFEFFF9A).withValues(alpha: 0.30 * bright),
    );

    // 腿：细细的三对，从肚子两侧伸出去
    final leg = Paint()
      ..color = const Color(0xFF33401F)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    for (final dir in [-1.0, 1.0]) {
      for (var i = 0; i < 3; i++) {
        final baseY = 2.0 + i * 12;
        canvas.drawPath(
          Path()
            ..moveTo(dir * 30, baseY)
            ..quadraticBezierTo(
              dir * (46 + i * 2),
              baseY + 5,
              dir * (40 + i * 3),
              baseY + 16,
            ),
          leg,
        );
      }
    }

    // 眼睛：大、亮、有高光，可爱全靠这里
    for (final dir in [-1.0, 1.0]) {
      final eyeC = Offset(dir * 12, -24);
      canvas.drawOval(
        Rect.fromCenter(center: eyeC, width: 20, height: 23),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(eyeC.dx - dir * 2, eyeC.dy + 1.6),
          width: 13,
          height: 15,
        ),
        Paint()..color = const Color(0xFF1A2430),
      );
      canvas.drawCircle(
        Offset(eyeC.dx - dir * 4.6, eyeC.dy - 4.2),
        2.9,
        Paint()..color = Colors.white.withValues(alpha: 0.95),
      );
      canvas.drawCircle(
        Offset(eyeC.dx + dir * 3.0, eyeC.dy + 4.4),
        1.4,
        Paint()..color = Colors.white.withValues(alpha: 0.6),
      );
      // 腮红
      canvas.drawOval(
        Rect.fromCenter(center: Offset(dir * 23, -10), width: 11, height: 6.5),
        Paint()..color = const Color(0xFFFF8A9B).withValues(alpha: 0.48),
      );
    }

    // 小嘴
    canvas.drawPath(
      Path()
        ..moveTo(-4, -6)
        ..quadraticBezierTo(0, -2.4, 4, -6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xFF2B3A18).withValues(alpha: 0.8),
    );

    // 触角：末端一点光，轻轻摆
    for (final dir in [-1.0, 1.0]) {
      final sway = sin(t * 1.7 + (dir > 0 ? 0.8 : 0)) * 3;
      final tip = Offset(dir * (18 + sway * 0.4), -66 + sway * 0.2);
      final pth = Path()
        ..moveTo(dir * 8, -48)
        ..quadraticBezierTo(dir * 15, -58, tip.dx, tip.dy);
      canvas.drawPath(
        pth,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFF41521F),
      );
      canvas.drawCircle(
        tip,
        8,
        Paint()
          ..shader = RadialGradient(
            colors: [
              kBrand.withValues(alpha: 0.7 * bright),
              kBrand.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: tip, radius: 8)),
      );
      canvas.drawCircle(tip, 2.4, Paint()..color = const Color(0xFFF6FFB4));
    }
  }

  void _sparks(Canvas canvas, Offset c, double p, double bright) {
    final rnd = Random(31);
    for (var i = 0; i < 12; i++) {
      final a = rnd.nextDouble() * 2 * pi;
      final d = 58 + rnd.nextDouble() * 66 * p;
      final dot = Offset(c.dx + cos(a) * d, c.dy + sin(a) * d - p * 10);
      final r = (4.0 * (1 - p * 0.6)).clamp(0.0, 4.0);
      canvas.drawCircle(
        dot,
        r,
        Paint()
          ..color = kBrand.withValues(alpha: (1 - p) * 0.9 * bright)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
      );
    }
  }

  void _gainText(Canvas canvas, Offset c, double p) {
    final tp = TextPainter(
      text: TextSpan(
        text: '+$burstGain',
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          fontFamilyFallback: const ['CJK'],
          color: kBrand.withValues(alpha: (1 - p) * 0.95),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - p * 26));
  }

  void _motes(Canvas canvas, Size size, double bright) {
    final rnd = Random(19);
    for (var i = 0; i < 16; i++) {
      final bx = rnd.nextDouble() * size.width;
      final by = rnd.nextDouble() * size.height * 0.8;
      final speed = 0.2 + rnd.nextDouble() * 0.5;
      final y = (by - t * 12 * speed) % (size.height * 0.9);
      final x = bx + sin(t * 0.7 + i) * 9;
      final a = (0.25 + 0.35 * sin(t * 1.6 + i)) * bright;
      canvas.drawCircle(
        Offset(x, y),
        1.6,
        Paint()
          ..color = kBrand.withValues(alpha: a.clamp(0.0, 1.0))
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FireflyPainter o) =>
      o.t != t ||
      o.squish != squish ||
      o.hop != hop ||
      o.burst != burst ||
      o.burstGain != burstGain ||
      o.vibe != vibe ||
      o.level != level;
}

// ------------------------------------------------------------- 面板

Widget _petBottom(
  BuildContext context,
  PetState p, {
  required VoidCallback onFeed,
  required VoidCallback onTouch,
  required VoidCallback onPlay,
}) {
  return Container(
    width: double.infinity,
    decoration: const BoxDecoration(
      color: Color(0xFF0C1622),
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
    child: SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: kBrand.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Lv.${p.level}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: kBrand,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: LinearProgressIndicator(
                    value: p.progress,
                    minHeight: 7,
                    backgroundColor: const Color(0xFF1B2735),
                    valueColor: const AlwaysStoppedAnimation(kBrand),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Text(
                '${p.cur}/${p.need}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFF8695A6),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _petMoodIcon(p.vibe),
              const SizedBox(width: 6),
              Text(
                _petMoodText(p.vibe),
                style: const TextStyle(fontSize: 12, color: Color(0xFF9AA8B6)),
              ),
              const Spacer(),
              Text(
                '连续照看 ${p.streak} 天',
                style: const TextStyle(fontSize: 12, color: Color(0xFF8695A6)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _actionBtn(
                icon: Icons.local_florist_rounded,
                label: '喂食',
                sub: p.feedsLeft > 0 ? '剩 ${p.feedsLeft} 次' : '明天再来',
                enabled: p.feedsLeft > 0,
                onTap: onFeed,
              ),
              const SizedBox(width: 10),
              _actionBtn(
                icon: Icons.pan_tool_alt_rounded,
                label: '摸摸头',
                sub: p.canTouch ? '+2 成长' : '等一会儿',
                enabled: p.canTouch,
                onTap: onTouch,
              ),
              const SizedBox(width: 10),
              _actionBtn(
                icon: Icons.sports_volleyball_rounded,
                label: '逗它玩',
                sub: p.playsLeft > 0 ? '剩 ${p.playsLeft} 次' : '明天再来',
                enabled: p.playsLeft > 0,
                onTap: onPlay,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '在聊天里说话也会让它长大 · 一天最多长 40 点',
            style: TextStyle(fontSize: 11, color: const Color(0xFF5F6E7D)),
          ),
        ],
      ),
    ),
  );
}

Widget _petMoodIcon(int vibe) {
  final (icon, color) = vibe >= 70
      ? (Icons.favorite_rounded, const Color(0xFFFF6E8A))
      : vibe >= 40
      ? (Icons.favorite_border_rounded, const Color(0xFFFFB25E))
      : (Icons.heart_broken_rounded, const Color(0xFF7C8B9A));
  return Icon(icon, size: 14, color: color);
}

String _petMoodText(int v) {
  if (v >= 85) return '心情超好，光特别亮';
  if (v >= 70) return '心情不错';
  if (v >= 45) return '有点想你了';
  if (v >= 25) return '心情低落，光暗了';
  return '很久没人陪它了';
}

Widget _actionBtn({
  required IconData icon,
  required String label,
  required String sub,
  required bool enabled,
  required VoidCallback onTap,
}) {
  return Expanded(
    child: GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: enabled ? const Color(0xFF17233150) : const Color(0xFF121C27),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: enabled
                ? kBrand.withValues(alpha: 0.32)
                : const Color(0xFF1B2735),
          ),
        ),
        child: Column(
          children: [
            Icon(
              icon,
              size: 21,
              color: enabled ? kBrand : const Color(0xFF4E5C6A),
            ),
            const SizedBox(height: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: enabled
                    ? const Color(0xFFE9EEF4)
                    : const Color(0xFF5F6E7D),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              sub,
              style: TextStyle(
                fontSize: 10.5,
                color: enabled
                    ? const Color(0xFF8695A6)
                    : const Color(0xFF4E5C6A),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 预览用：不连服务端，按给定的一帧画面渲染（golden 测试看图用）
class PetPreview extends StatelessWidget {
  const PetPreview({
    super.key,
    required this.pet,
    required this.peerName,
    this.t = 1.4,
    this.squish = 0,
    this.hop = 0,
    this.burst = 0,
    this.burstGain = 0,
  });

  final PetState pet;
  final String peerName;
  final double t;
  final double squish;
  final double hop;
  final double burst;
  final int burstGain;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF07101A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07101A),
        foregroundColor: const Color(0xFFE9EEF4),
        title: Text(pet.name),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 12),
            child: Icon(Icons.edit_rounded, size: 20),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _FireflyPainter(
                      t: t,
                      squish: squish,
                      hop: hop,
                      burst: burst,
                      burstGain: burstGain,
                      vibe: pet.vibe,
                      level: pet.level,
                      stage: pet.stage,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 14,
                  child: Column(
                    children: [
                      Text(
                        pet.stage,
                        style: TextStyle(
                          fontSize: 12,
                          letterSpacing: 4,
                          color: kBrand.withValues(alpha: 0.85),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '和 $peerName 一起养的第 ${pet.days} 天',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF8695A6),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _petBottom(
            context,
            pet,
            onFeed: () {},
            onTouch: () {},
            onPlay: () {},
          ),
        ],
      ),
    );
  }
}
