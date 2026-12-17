import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/theme.dart';
import '../models/models.dart';
import '../widgets/yx_toast.dart';

/// 五个形态：按等级算，图是画好的一套（assets/pet/f1..f5）
int petForm(int level) {
  if (level >= 8) return 5; // 星萤
  if (level >= 6) return 4; // 大萤
  if (level >= 4) return 3; // 亮萤
  if (level >= 2) return 2; // 小萤
  return 1; // 萤火
}

String petAsset(int level) => 'assets/pet/f${petForm(level)}.png';

/// 背景里的成长之树：跟着萤火虫形态从嫩芽长成星光古树
String petTreeAsset(int level) => 'assets/pet/tree${petForm(level)}.png';

/// 树在舞台里占画面高度的比例
double petTreeScale(int form) =>
    const [0.0, 0.34, 0.48, 0.60, 0.70, 0.78][form.clamp(1, 5)];

/// 每个形态在画面上占多大：幼虫最小，星萤最大
double petSpriteScale(int form) =>
    const [0.0, 0.58, 0.82, 0.92, 1.0, 1.08][form.clamp(1, 5)];

/// 一起养的萤火虫。
///
/// 两个人共养一只：说话、喂食、摸摸头、逗它玩都会让它长大。
/// 长时间没人管，心情会往下掉，身上的光就暗了。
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

  String _doing = '';
  double _squish = 0;
  double _hop = 0;
  double _burst = 0;
  int _burstGain = 0;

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

  double get _t => _idle.value * 12;

  void _onActionTick() {
    final v = _action.value;
    setState(() {
      _squish = v < 0.35 ? v / 0.35 : (1 - (v - 0.35) / 0.65);
      _hop = sin(pi * v.clamp(0.0, 1.0));
      if (v > 0.35) _burst = ((v - 0.35) / 0.65).clamp(0.0, 1.0);
    });
  }

  void _onPeerEvent() {
    final d = widget.app.petEvent.value;
    if (d == null || !mounted) return;
    if ((d['chat_id'] as num?)?.toInt() != widget.chatId) return;
    if ((d['from'] as num?)?.toInt() == widget.app.me?.id) return;
    setState(() {
      _burstGain = (d['gain'] as num?)?.toInt() ?? 0;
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
      final m = (p.touchLeftMs / 60000).ceil();
      yxToast(context, '它刚被摸过，$m 分钟后再来');
      return;
    }
    setState(() => _doing = kind);
    HapticFeedback.mediumImpact();
    _burst = 0;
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
      backgroundColor: const Color(0xFF06101A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF06101A),
        foregroundColor: const Color(0xFFE9EEF4),
        // 这页固定用深色底，标题颜色必须写死浅色：否则浅色模式下会继承深色标题字，看不见
        titleTextStyle: const TextStyle(
          color: Color(0xFFE9EEF4),
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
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
      body: _body(),
    );
  }

  Widget _body() {
    final p = _pet;
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (p == null) return _errorView();
    return Column(
      children: [
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (p.canTouch) {
                _do('touch');
              } else {
                _action.forward(from: 0);
                HapticFeedback.selectionClick();
              }
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: _idle,
                    builder: (_, _) => _PetStage(
                      level: p.level,
                      vibe: p.vibe,
                      t: _t,
                      squish: _squish,
                      hop: _hop,
                      burst: _burst,
                      burstGain: _burstGain,
                    ),
                  ),
                ),
                Positioned(left: 0, right: 0, top: 14, child: _headline(p)),
              ],
            ),
          ),
        ),
        _bottom(p),
      ],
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
            '成长到一定值会变形态：萤火 → 小萤 → 亮萤 → 大萤 → 星萤。',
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

// ------------------------------------------------------------- 舞台

/// 夜空 + 地面 + 萤火虫本体，画面和动画都在这里。
///
/// 位置用同一套坐标算：脚下地平线 [groundY]、身子宽度 [base]，
/// 这样呼吸、起落、蹦跳都不会和地上的光和影子脱节。
class _PetStage extends StatelessWidget {
  const _PetStage({
    required this.level,
    required this.vibe,
    required this.t,
    this.squish = 0,
    this.hop = 0,
    this.burst = 0,
    this.burstGain = 0,
  });

  final int level;
  final int vibe;
  final double t;
  final double squish;
  final double hop;
  final double burst;
  final int burstGain;

  @override
  Widget build(BuildContext context) {
    final form = petForm(level);
    return LayoutBuilder(
      builder: (ctx, box) {
        // 萤火虫缩一点、站到右边，把左边让给树，两个都能完整看到
        final base = min(box.maxWidth * 0.42, 260.0) * petSpriteScale(form);
        final groundY = box.maxHeight * 0.73;
        final float = sin(t * 1.15) * 5 - hop * 30;
        final breath = 1 + 0.016 * sin(t * 2.1);
        final cx = box.maxWidth * 0.69;
        final treeH = box.maxHeight * petTreeScale(form);
        final treeW = min(treeH, box.maxWidth * 0.76);
        final treeLeft = box.maxWidth * 0.38 - treeW / 2;
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _ScenePainter(
                  t: t,
                  vibe: vibe,
                  base: base,
                  groundY: groundY,
                  cx: cx,
                  lift: float,
                  hop: hop,
                  burst: burst,
                  burstGain: burstGain,
                ),
              ),
            ),
            // 背景成长树：扎在萤火虫脚下这片地上，等级越高树越大。
            // 整棵树绕着根部轻轻摆，像被风吹着的树冠
            Positioned(
              left: treeLeft,
              width: treeW,
              bottom: box.maxHeight - (groundY + base * 0.04),
              height: treeH,
              child: IgnorePointer(
                child: Transform.translate(
                  offset: Offset(sin(t * 0.68 + 0.4) * treeW * 0.006, 0),
                  child: Transform.rotate(
                    angle: sin(t * 0.74) * 0.009 + sin(t * 0.29 + 1.1) * 0.005,
                    alignment: Alignment.bottomCenter,
                    child: Image.asset(
                      petTreeAsset(level),
                      fit: BoxFit.contain,
                      alignment: Alignment.bottomCenter,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
            ),
            // 树脚下那片草坪：草叶、花、地面闪光
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _MeadowPainter(
                    t: t,
                    base: base,
                    groundY: groundY + base * 0.02,
                    cx: cx,
                    bright: 0.5 + (vibe / 100) * 0.5,
                  ),
                ),
              ),
            ),
            // 飘下来的叶子和前面的萤火小光点（盖在人和草上面，才有前后景）
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _FrontPainter(
                    t: t,
                    groundY: groundY + base * 0.02,
                    treeLeft: treeLeft,
                    treeW: treeW,
                    treeTop: box.maxHeight - (groundY + base * 0.04) - treeH,
                    bright: 0.5 + (vibe / 100) * 0.5,
                  ),
                ),
              ),
            ),
            if (burst > 0 && burst < 1 && burstGain > 0)
              Positioned(
                left: 0,
                right: 0,
                top: groundY - base * 1.16 + float - burst * 26,
                child: Opacity(
                  opacity: (1 - burst).clamp(0.0, 1.0),
                  child: Text(
                    '+$burstGain',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: kBrand.withValues(alpha: 0.95),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: cx - base / 2,
              top: groundY - base * 0.985 + float,
              width: base,
              height: base,
              child: Transform.rotate(
                angle: sin(t * 0.9) * 0.02 - squish * 0.02,
                alignment: Alignment.bottomCenter,
                child: Transform.scale(
                  scaleX: (1 + squish * 0.12) * breath,
                  scaleY: (1 - squish * 0.15) / breath,
                  alignment: Alignment.bottomCenter,
                  child: Image.asset(
                    petAsset(level),
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 树脚下那片草坪：一层草坡、两排会摆的草叶、几朵花，外加地上亮晶晶的点
class _MeadowPainter extends CustomPainter {
  _MeadowPainter({
    required this.t,
    required this.base,
    required this.groundY,
    required this.cx,
    required this.bright,
  });

  final double t;
  final double base;
  final double groundY;
  final double cx;
  final double bright;

  @override
  void paint(Canvas canvas, Size size) {
    final top = groundY;
    final h = size.height - top;
    if (h <= 4) return;
    final w = size.width;

    // 草坡：上沿是一条起伏的弧，下面由暖绿转深，托住整棵树
    final band = Path()..moveTo(0, top + h * 0.30);
    for (double x = 0; x <= w; x += 12) {
      final y =
          top +
          h * 0.16 +
          sin(x / w * 5.4 + 0.7) * h * 0.055 +
          sin(x / 61 + 2.1) * h * 0.022;
      band.lineTo(x, y);
    }
    band
      ..lineTo(w, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      band,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1B4034), Color(0xFF0D221B)],
        ).createShader(Rect.fromLTRB(0, top, w, size.height)),
    );
    // 草坡上沿压一道薄薄的亮边，夜里有月光的意思
    canvas.drawPath(
      band,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..color = const Color(0xFF3E7A56).withValues(alpha: 0.55),
    );

    // 萤火虫照亮脚下一小片草
    final glow = Rect.fromCenter(
      center: Offset(cx, top + h * 0.42),
      width: base * 1.15,
      height: h * 0.9,
    );
    canvas.drawOval(
      glow,
      Paint()
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16)
        ..shader = RadialGradient(
          colors: [
            kBrand.withValues(alpha: 0.16 * bright),
            kBrand.withValues(alpha: 0),
          ],
        ).createShader(glow),
    );

    final rnd = Random(20240607);
    final back = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final front = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // 后排：矮一点、偏暗，铺满整条坡
    back.strokeWidth = 1.6;
    for (var i = 0; i < 44; i++) {
      final x = rnd.nextDouble() * w;
      final hh = h * (0.16 + rnd.nextDouble() * 0.16);
      final y = top + h * (0.24 + rnd.nextDouble() * 0.32);
      back.color = const Color(0xFF25503A).withValues(alpha: 0.85);
      _blade(canvas, back, x, y, hh, (rnd.nextDouble() - 0.5) * hh * 0.9, i);
    }

    // 前排：长一点、亮一点，风一吹一片一片地倒
    front.strokeWidth = 2.1;
    for (var i = 0; i < 26; i++) {
      final x = rnd.nextDouble() * w;
      final hh = h * (0.30 + rnd.nextDouble() * 0.28);
      final y = top + h * (0.55 + rnd.nextDouble() * 0.45);
      front.color = Color.lerp(
        const Color(0xFF3C7A52),
        const Color(0xFF6FBF74),
        rnd.nextDouble(),
      )!.withValues(alpha: 0.9);
      _blade(
        canvas,
        front,
        x,
        y,
        hh,
        (rnd.nextDouble() - 0.5) * hh * 1.2,
        i + 60,
      );
    }

    // 几朵小花：茎 + 花瓣 + 花心
    const petals = [Color(0xFFF3AFC5), Color(0xFFF7E7C8), Color(0xFFEFD87A)];
    for (var i = 0; i < 9; i++) {
      final x = rnd.nextDouble() * w;
      final y = top + h * (0.62 + rnd.nextDouble() * 0.3);
      final hh = h * (0.14 + rnd.nextDouble() * 0.12);
      final phase = rnd.nextDouble() * 6.28;
      final sway = sin(t * 1.05 + phase) * hh * 0.16;
      final head = Offset(x + sway, y - hh);
      canvas.drawPath(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + sway * 0.5, y - hh * 0.55, head.dx, head.dy),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFF3E7A52).withValues(alpha: 0.9),
      );
      final col = petals[i % petals.length];
      final r = h * 0.026 + 1.4;
      for (var k = 0; k < 5; k++) {
        final a = k * 2 * pi / 5 + t * 0.12;
        canvas.drawCircle(
          Offset(head.dx + cos(a) * r, head.dy + sin(a) * r * 0.9),
          r * 0.82,
          Paint()..color = col.withValues(alpha: 0.92),
        );
      }
      canvas.drawCircle(
        head,
        r * 0.62,
        Paint()..color = const Color(0xFFF6D461),
      );
    }

    // 地面上的小闪光：像露水和鳞粉，一闪一闪
    for (var i = 0; i < 16; i++) {
      final x = rnd.nextDouble() * w;
      final y = top + h * (0.2 + rnd.nextDouble() * 0.78);
      final tw = (sin(t * 2.4 + i * 1.7) + 1) / 2;
      final a = (0.15 + 0.75 * pow(tw, 3)) * bright;
      if (a <= 0.03) continue;
      final r = 0.9 + 1.5 * tw;
      canvas.drawCircle(
        Offset(x, y),
        r * 2.6,
        Paint()
          ..color = const Color(0xFFEAFBD0).withValues(alpha: a * 0.22)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.drawCircle(
        Offset(x, y),
        r,
        Paint()..color = const Color(0xFFF2FFDF).withValues(alpha: a),
      );
    }
  }

  /// 一根草：从根部往上收，wind 越靠上越明显
  void _blade(
    Canvas canvas,
    Paint paint,
    double x,
    double y,
    double hh,
    double lean,
    int seed,
  ) {
    final sway = sin(t * (1.1 + (seed % 5) * 0.09) + seed * 0.7) * hh * 0.13;
    canvas.drawPath(
      Path()
        ..moveTo(x, y)
        ..quadraticBezierTo(
          x + lean * 0.35 + sway * 0.35,
          y - hh * 0.6,
          x + lean + sway,
          y - hh,
        ),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _MeadowPainter o) =>
      o.t != t || o.base != base || o.groundY != groundY || o.bright != bright;
}

/// 树上飘下来的叶子 + 前面飞的小萤火点
class _FrontPainter extends CustomPainter {
  _FrontPainter({
    required this.t,
    required this.groundY,
    required this.treeLeft,
    required this.treeW,
    required this.treeTop,
    required this.bright,
  });

  final double t;
  final double groundY;
  final double treeLeft;
  final double treeW;
  final double treeTop;
  final double bright;

  @override
  void paint(Canvas canvas, Size size) {
    _leaves(canvas, size);
    _flies(canvas, size);
  }

  void _leaves(Canvas canvas, Size size) {
    final cy = treeTop + (groundY - treeTop) * 0.55;
    for (var i = 0; i < 6; i++) {
      final speed = 0.055 + (i % 3) * 0.016;
      final p = (t * speed + i * 0.17) % 1.0;
      // 从树冠边缘出发，斜斜地飘到草地上
      final sx = treeLeft + treeW * (0.2 + ((i * 37) % 60) / 100);
      final x =
          sx +
          sin(p * 5.2 + i * 1.9) * treeW * 0.10 +
          p * ((i.isEven) ? 26 : -22);
      final y = cy + (groundY - cy) * p + sin(p * 3.1 + i) * 10;
      final fade = p < 0.12
          ? p / 0.12
          : p > 0.82
          ? (1 - p) / 0.18
          : 1.0;
      if (fade <= 0.02) continue;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(sin(p * 6.4 + i) * 0.9 + i * 0.6);
      final w = 7.0 + (i % 3) * 2.4;
      final col = i.isEven ? const Color(0xFF7DC06A) : const Color(0xFFA9D96B);
      final leaf = Path()
        ..moveTo(0, -w * 0.5)
        ..quadraticBezierTo(w * 0.62, -w * 0.1, 0, w * 0.5)
        ..quadraticBezierTo(-w * 0.62, -w * 0.1, 0, -w * 0.5)
        ..close();
      canvas.drawPath(
        leaf,
        Paint()..color = col.withValues(alpha: 0.9 * fade * bright),
      );
      canvas.drawLine(
        Offset(0, -w * 0.42),
        Offset(0, w * 0.42),
        Paint()
          ..strokeWidth = 0.7
          ..color = const Color(0xFF2C5A3A).withValues(alpha: 0.6 * fade),
      );
      canvas.restore();
    }
  }

  void _flies(Canvas canvas, Size size) {
    final rnd = Random(7717);
    for (var i = 0; i < 12; i++) {
      final bx = rnd.nextDouble() * size.width;
      final by =
          groundY - 10 - rnd.nextDouble() * (size.height - groundY) * 1.5;
      final ampX = 12 + rnd.nextDouble() * 26;
      final ampY = 8 + rnd.nextDouble() * 18;
      final sp = 0.35 + rnd.nextDouble() * 0.45;
      final x = bx + sin(t * sp + i * 2.1) * ampX;
      final y = by + sin(t * sp * 1.37 + i * 1.3) * ampY;
      final pulse = (sin(t * 1.9 + i * 1.7) + 1) / 2;
      final a = (0.25 + 0.75 * pow(pulse, 2.2)) * bright;
      final r = 1.6 + 1.5 * pulse;
      canvas.drawCircle(
        Offset(x, y),
        r * 5.2,
        Paint()
          ..color = kBrand.withValues(alpha: 0.16 * a)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
      canvas.drawCircle(
        Offset(x, y),
        r * 2.1,
        Paint()
          ..color = kBrand.withValues(alpha: 0.42 * a)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.4),
      );
      canvas.drawCircle(
        Offset(x, y),
        r * 0.85,
        Paint()..color = const Color(0xFFF4FFD9).withValues(alpha: a),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FrontPainter o) =>
      o.t != t || o.groundY != groundY || o.bright != bright;
}

/// 夜里的草地、地上的一圈光、接触阴影、两侧的草、迸开的光点
class _ScenePainter extends CustomPainter {
  _ScenePainter({
    required this.t,
    required this.vibe,
    required this.base,
    required this.groundY,
    required this.cx,
    required this.lift,
    required this.hop,
    required this.burst,
    required this.burstGain,
  });

  final double t;
  final int vibe;
  final double base;
  final double groundY;
  final double cx;
  final double lift;
  final double hop;
  final double burst;
  final int burstGain;

  double get _bright => 0.5 + (vibe / 100) * 0.5;

  @override
  void paint(Canvas canvas, Size size) {
    _night(canvas, size);

    // 身外的光雾（跟着身子一起浮）
    final hc = Offset(cx, groundY - base * 0.46 + lift);
    final haloR = base * 0.95 * (0.94 + 0.06 * sin(t * 2.0));
    canvas.drawCircle(
      hc,
      haloR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            kBrand.withValues(alpha: 0.26 * _bright),
            kBrand.withValues(alpha: 0.09 * _bright),
            kBrand.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.38, 1.0],
        ).createShader(Rect.fromCircle(center: hc, radius: haloR)),
    );

    _ground(canvas, Offset(cx, groundY + base * 0.045), base);

    // 影子：跳起来就小一点淡一点
    final sc = Offset(cx, groundY + base * 0.03);
    canvas.drawOval(
      Rect.fromCenter(
        center: sc,
        width: base * (0.46 - hop * 0.14),
        height: base * (0.10 - hop * 0.03),
      ),
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                Colors.black.withValues(alpha: 0.5 * (1 - hop * 0.5)),
                Colors.black.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCenter(
                center: sc,
                width: base * 0.46,
                height: base * 0.10,
              ),
            ),
    );

    if (burst > 0 && burst < 1) {
      _sparks(canvas, Offset(cx, groundY - base * 0.48 + lift), burst);
    }

    _motes(canvas, size);
  }

  void _night(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -0.15),
          radius: 1.05,
          colors: [Color(0xFF14222B), Color(0xFF050E16)],
        ).createShader(rect),
    );

    final grass = Paint()
      ..color = const Color(0xFF12241F)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 11; i++) {
      final x = size.width * (0.02 + i * 0.096);
      final hh = 20.0 + (i % 4) * 13;
      final sway = sin(t * 0.8 + i) * 4;
      final b = size.height * 0.97;
      canvas.drawPath(
        Path()
          ..moveTo(x, b)
          ..quadraticBezierTo(x + sway, b - hh * 0.6, x + sway * 1.9, b - hh),
        grass,
      );
    }
  }

  /// 地面：一片打在地上的柔光 + 两侧的草，别做成一块绿饼
  void _ground(Canvas canvas, Offset c, double w) {
    // 地上的光（萤火虫照亮脚下一圈）
    final gr = Rect.fromCenter(
      center: Offset(c.dx, c.dy + w * 0.02),
      width: w * 1.55,
      height: w * 0.42,
    );
    canvas.drawOval(
      gr,
      Paint()
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12)
        ..shader = RadialGradient(
          colors: [
            kBrand.withValues(alpha: 0.14 * _bright),
            kBrand.withValues(alpha: 0.05 * _bright),
            kBrand.withValues(alpha: 0),
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(gr),
    );

    // 两侧的草，把画面框住
    for (final (dx, hh, sw) in [
      (-0.62, 0.16, -0.05),
      (-0.50, 0.11, 0.03),
      (-0.40, 0.07, -0.02),
      (0.58, 0.15, 0.05),
      (0.46, 0.10, -0.03),
      (0.37, 0.065, 0.02),
    ]) {
      final x = c.dx + w * dx;
      final y = c.dy + w * 0.02;
      final sway = sin(t * 0.9 + dx * 6) * w * 0.012;
      final col = Color.lerp(
        const Color(0xFF2A4C39),
        const Color(0xFF3C6E4E),
        (dx.abs() - 0.35).clamp(0.0, 1.0),
      )!;
      canvas.drawPath(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(
            x + w * sw + sway,
            y - w * hh * 0.62,
            x + w * sw * 2.0 + sway * 1.6,
            y - w * hh,
          ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round
          ..color = col,
      );
    }
  }

  void _sparks(Canvas canvas, Offset c, double p) {
    final rnd = Random(31);
    for (var i = 0; i < 12; i++) {
      final a = rnd.nextDouble() * 2 * pi;
      final d = base * 0.42 + rnd.nextDouble() * base * 0.5 * p;
      canvas.drawCircle(
        Offset(c.dx + cos(a) * d, c.dy + sin(a) * d * 0.9 - p * 10),
        (4.0 * (1 - p * 0.6)).clamp(0.4, 4.0),
        Paint()
          ..color = kBrand.withValues(alpha: (1 - p) * 0.9 * _bright)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
      );
    }
  }

  void _motes(Canvas canvas, Size size) {
    final rnd = Random(19);
    for (var i = 0; i < 18; i++) {
      final bx = rnd.nextDouble() * size.width;
      final by = rnd.nextDouble() * size.height * 0.82;
      final speed = 0.2 + rnd.nextDouble() * 0.5;
      final y = (by - t * 12 * speed) % (size.height * 0.92);
      final x = bx + sin(t * 0.7 + i) * 9;
      final a = (0.22 + 0.3 * sin(t * 1.6 + i)) * _bright;
      canvas.drawCircle(
        Offset(x, y),
        1.5,
        Paint()
          ..color = kBrand.withValues(alpha: a.clamp(0.0, 1.0))
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ScenePainter o) =>
      o.t != t ||
      o.vibe != vibe ||
      o.base != base ||
      o.groundY != groundY ||
      o.cx != cx ||
      o.lift != lift ||
      o.hop != hop ||
      o.burst != burst ||
      o.burstGain != burstGain;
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
                sub: p.canTouch
                    ? '+2 成长'
                    : '${(p.touchLeftMs / 60000).ceil()} 分钟后',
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
          const Text(
            '在聊天里说话也会让它长大 · 一天最多长 40 点',
            style: TextStyle(fontSize: 11, color: Color(0xFF5F6E7D)),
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
          color: enabled ? const Color(0xFF172331) : const Color(0xFF121C27),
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

// ------------------------------------------------------------- 预览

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
      backgroundColor: const Color(0xFF06101A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF06101A),
        foregroundColor: const Color(0xFFE9EEF4),
        titleTextStyle: const TextStyle(
          color: Color(0xFFE9EEF4),
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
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
                  child: _PetStage(
                    level: pet.level,
                    vibe: pet.vibe,
                    t: t,
                    squish: squish,
                    hop: hop,
                    burst: burst,
                    burstGain: burstGain,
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

/// 预览用：五个形态排一行看一眼
class PetFormsPreview extends StatelessWidget {
  const PetFormsPreview({super.key});

  static const _forms = [
    (1, '萤火', 'Lv.1 幼虫'),
    (2, '小萤', 'Lv.2 刚长翅膀'),
    (4, '亮萤', 'Lv.4 会发光'),
    (6, '大萤', 'Lv.6 呆毛 + 双翅'),
    (8, '星萤', 'Lv.8 星冠'),
  ];

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF06101A),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
        child: Center(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final f in _forms)
                SizedBox(
                  width: 192,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 292,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Image.asset(
                            petAsset(f.$1),
                            width: 148 * petSpriteScale(petForm(f.$1)),
                            filterQuality: FilterQuality.medium,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        f.$2,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: kBrand.withValues(alpha: 0.92),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        f.$3,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF7B8A99),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
