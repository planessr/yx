import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';

/// 双人跳绳。
///
/// 两个人一左一右拉着同一根绳，绳在两人之间甩成一道弧，一起跳。
/// 绳扫到最低点的时候起跳，踩到点上算一次；没踩到就绊倒，摔在地上。
/// 摔倒之后自己起不来——要对方「拉一把」，会被连人带绳拽起来。
///
/// 画面全部是现画的：绳是一条会呼吸的二次贝塞尔曲线，人有关节、有影子、
/// 起跳有收腿，摔倒会躺下、会被拖起来，不是贴一张图在那儿滑。
class RopeGamePage extends StatefulWidget {
  const RopeGamePage({
    super.key,
    required this.app,
    required this.chatId,
    required this.myName,
    required this.peerName,
  });

  final AppState app;
  final int chatId;
  final String myName;
  final String peerName;

  @override
  State<RopeGamePage> createState() => _RopeGamePageState();
}

class _RopeGamePageState extends State<RopeGamePage>
    with SingleTickerProviderStateMixin {
  /// 一下绳的时间：900ms 一次，两次点击之间能喘口气
  static const int kPeriod = 900;

  /// 踩点窗口：最低点前后各 170ms 内都算跳过了
  static const int kWindow = 170;

  /// 摔了之后多久没人拉就结束
  static const int kRescueMs = 3600;

  AppState get app => widget.app;

  bool _playing = false;
  bool _over = false;

  /// 共同得分：两个人一起跳，分是共用的
  int _score = 0;

  bool _myFallen = false;
  bool _peerFallen = false;
  int _myFallAt = 0;
  int _peerFallAt = 0;

  /// 拉人动画：0 没拉，1 拉起来了
  double _pull = 0;
  int _pullAt = 0;

  int _startAt = 0;
  double _phase = 0;
  double _jump = 0; // 0 站在地上，1 腾空最高
  int _flash = 0; // 成功时的闪光，递减
  String _hint = '';

  Timer? _tick;
  int _seed = 1;
  int _cycle = -1;
  bool _muted = false;

  @override
  void initState() {
    super.initState();
    app.onGameEvent = _onEvent;
    Sfx.warm();
    _tick = Timer.periodic(const Duration(milliseconds: 16), (_) => _frame());
  }

  @override
  void dispose() {
    app.onGameEvent = null;
    _tick?.cancel();
    Sfx.mute(false);
    super.dispose();
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    Sfx.mute(_muted);
  }

  // ---------------- 收发 ----------------

  Future<void> _begin() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    _seed = (now % 1000).toInt();
    setState(() {
      _playing = true;
      _over = false;
      _score = 0;
      _myFallen = false;
      _peerFallen = false;
      _pull = 0;
      _startAt = now;
      _phase = 0;
      _jump = 0;
      _cycle = -1;
      _hint = '绳甩起来就跳，踩到最低点';
    });
    Sfx.play('rope');
    await app.gameRelay(widget.chatId, 'begin', {'seed': _seed});
  }

  void _onEvent(Map<String, dynamic> d) {
    final from = (d['from'] as num?)?.toInt() ?? 0;
    if (from == app.me?.id) return;
    final kind = d['kind'] as String? ?? '';

    switch (kind) {
      case 'begin':
        final now = DateTime.now().millisecondsSinceEpoch;
        setState(() {
          _playing = true;
          _over = false;
          _score = 0;
          _myFallen = false;
          _peerFallen = false;
          _pull = 0;
          _startAt = now; // 各自从收到的那一刻开始数拍子
          _phase = 0;
          _jump = 0;
          _cycle = -1;
          _hint = '${widget.peerName} 开始甩绳了';
        });
        Sfx.play('rope');
        break;

      case 'pass':
        // 对方跳过一个：分数取两个人的最大值，两边的数字就不会越差越远
        final s = ((d['payload'] as Map?)?['score'] as num?)?.toInt() ?? _score;
        if (s > _score) setState(() => _score = s);
        break;

      case 'fall':
        // 对方摔了：我这边出现「拉一把」
        final s = ((d['payload'] as Map?)?['score'] as num?)?.toInt();
        setState(() {
          _peerFallen = true;
          _peerFallAt = DateTime.now().millisecondsSinceEpoch;
          if (s != null) _score = s;
          _hint = '${widget.peerName} 绊倒了，快拉他一把';
        });
        // 两个人都趴下了：绳子停，这一局就输了
        if (_myFallen) _lose('两个人都摔了，绳子停了');
        break;

      case 'save':
        // 我被拉起来了，重新开始数拍子
        final now = DateTime.now().millisecondsSinceEpoch;
        setState(() {
          _myFallen = false;
          _pull = 1;
          _pullAt = now;
          _startAt = now + 500; // 留半秒站起来的功夫
          _hint = '被拉起来了，接着跳';
        });
        break;

      case 'pulled':
        setState(() {
          _peerFallen = false;
          _pull = 1;
          _pullAt = DateTime.now().millisecondsSinceEpoch;
          _hint = '拉起来了';
        });
        break;

      case 'over':
        setState(() {
          _playing = false;
          _over = true;
          _hint = '这一局结束了';
        });
        break;
    }
  }

  /// 收场。不管怎么结束，都是这一局输了：两个人一起趴下，或者有人没被拉起来。
  void _lose(String text) {
    if (_over) return;
    HapticFeedback.heavyImpact();
    Sfx.play('lose');
    setState(() {
      _playing = false;
      _over = true;
      _jump = 0;
      _hint = text;
    });
    app.gameRelay(widget.chatId, 'over', {'score': _score});
  }

  // ---------------- 每帧 ----------------

  void _frame() {
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;

    if (_playing && !_myFallen) {
      final el = now - _startAt;
      if (el < 0) {
        // 刚从地上爬起来，还在站稳
        if (_jump != 0) setState(() => _jump = 0);
      } else {
        final ph = (el % kPeriod) / kPeriod;
        // 绳到最低点时人跳到最高
        final j = (0.5 + 0.5 * cos(2 * pi * ph)).clamp(0.0, 1.0);
        // 每过一圈绳，来一下风声，人就跟着这个节奏跳
        final c = el ~/ kPeriod;
        if (c != _cycle) {
          _cycle = c;
          Sfx.play('rope');
        }
        setState(() {
          _phase = ph;
          _jump = j;
          if (_flash > 0) _flash--;
        });
      }
    } else if (_playing && _myFallen) {
      // 摔着的时候绳松下来
      if (_phase > 0.02) setState(() => _phase = 0.02);
    }

    if (_pull > 0) {
      final t = (now - _pullAt) / 700;
      if (t >= 1) {
        setState(() => _pull = 0);
      } else {
        setState(() => _pull = 1 - t);
      }
    }

    if (_playing && _myFallen && now - _myFallAt > kRescueMs) {
      _lose('没人拉你，这一局输了');
    }
    if (_playing && _peerFallen && now - _peerFallAt > kRescueMs) {
      _lose('${widget.peerName} 没被拉起来，这一局输了');
    }
  }

  // ---------------- 操作 ----------------

  void _tapJump() {
    if (!_playing || _over || _myFallen) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final el = now - _startAt;
    if (el < 0) return;
    final tt = el % kPeriod;
    final d = min(tt, kPeriod - tt);
    if (d <= kWindow) {
      HapticFeedback.lightImpact();
      Sfx.play('pass');
      setState(() {
        _score++;
        _flash = 10;
        _hint = '过了一次，$_score 个';
      });
      app.gameRelay(widget.chatId, 'pass', {'score': _score});
    } else {
      _fall();
    }
  }

  void _fall() {
    final now = DateTime.now().millisecondsSinceEpoch;
    HapticFeedback.heavyImpact();
    Sfx.play('fall');
    setState(() {
      _myFallen = true;
      _myFallAt = now;
      _jump = 0;
      _hint = '绊住了，等 ${widget.peerName} 拉你';
    });
    app.gameRelay(widget.chatId, 'fall', {'score': _score});
    if (_peerFallen) _lose('两个人都摔了，绳子停了');
  }

  void _pullPeer() {
    if (!_peerFallen) return;
    HapticFeedback.mediumImpact();
    Sfx.play('save');
    setState(() {
      _pull = 1;
      _pullAt = DateTime.now().millisecondsSinceEpoch;
      _peerFallen = false;
      _hint = '把人拉起来了，接着跳';
    });
    app.gameRelay(widget.chatId, 'save', {'score': _score});
  }

  // ---------------- 界面 ----------------

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF070C14) : const Color(0xFFEFF3F6),
      appBar: AppBar(
        title: const Text('一起跳绳'),
        actions: [
          IconButton(
            tooltip: _muted ? '开声音' : '静音',
            icon: Icon(
              _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            ),
            onPressed: _toggleMute,
          ),
          IconButton(
            tooltip: '结束这一局',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              app.gameRelay(widget.chatId, 'over', {'score': _score});
              setState(() {
                _playing = false;
                _over = false;
                _myFallen = false;
                _peerFallen = false;
                _hint = '';
              });
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _topBar(dark),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // 点屏幕就是跳；摔倒时点屏幕没用，得等对方拉
              onTapDown: (_) => _tapJump(),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _RopePainter(
                        dark: dark,
                        phase: _phase,
                        jump: _jump,
                        myFallen: _myFallen,
                        peerFallen: _peerFallen,
                        pull: _pull,
                        flash: _flash,
                        playing: _playing,
                        seed: _seed,
                      ),
                    ),
                  ),
                  if (!_playing && !_over) _startPanel(dark),
                  if (_peerFallen && _playing) _rescueButton(dark),
                  if (_over) _overPanel(dark),
                ],
              ),
            ),
          ),
          _hintBar(dark),
        ],
      ),
    );
  }

  Widget _topBar(bool dark) {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 12),
      color: dark ? const Color(0xFF0D141F) : Colors.white,
      child: Row(
        children: [
          Text(
            '一起跳了',
            style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
          ),
          const SizedBox(width: 8),
          Text(
            '$_score',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: Yx.accent(context),
            ),
          ),
          const Spacer(),
          Text(
            _myFallen
                ? '我摔着'
                : _peerFallen
                ? '${widget.peerName} 摔着'
                : _playing
                ? '在跳'
                : '没开始',
            style: TextStyle(
              fontSize: 12,
              color: _myFallen || _peerFallen
                  ? const Color(0xFFE5533D)
                  : Yx.dim(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _startPanel(bool dark) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 36),
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF111A26) : Colors.white,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 150,
              height: 96,
              child: CustomPaint(
                painter: _RopePainter(
                  dark: dark,
                  phase: 0.5,
                  jump: 0.2,
                  myFallen: false,
                  peerFallen: false,
                  pull: 0,
                  flash: 0,
                  playing: false,
                  seed: 3,
                  compact: true,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '两个人一根绳',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Yx.fg(context),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '绳扫到最低点时点屏幕起跳，两人一起跳。\n'
              '谁绊倒就摔在地上，自己起不来——\n'
              '要对方按住「拉一把」把人拽起来，\n'
              '${kRescueMs ~/ 1000} 秒没人拉，这一局就结束了。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.65,
                color: Yx.dim(context),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _begin,
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: kBrandInk,
                  minimumSize: const Size(0, 46),
                ),
                child: const Text('甩起来'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rescueButton(bool dark) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 26,
      child: Center(
        child: GestureDetector(
          onTap: _pullPeer,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            decoration: BoxDecoration(
              color: kBrand,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: kBrand.withValues(alpha: 0.4),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.link_rounded, size: 19, color: kBrandInk),
                const SizedBox(width: 7),
                Text(
                  '拉 ${widget.peerName} 一把',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: kBrandInk,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _overPanel(bool dark) {
    return Center(
      child: Container(
        padding: const EdgeInsets.fromLTRB(26, 20, 26, 18),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF111A26) : Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '这一局输了',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Yx.fg(context),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '一起跳了 $_score 个',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Yx.accent(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _hint,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _begin,
              style: FilledButton.styleFrom(
                backgroundColor: kBrand,
                foregroundColor: kBrandInk,
              ),
              child: const Text('再来一局'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _hintBar(bool dark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 16),
      color: dark ? const Color(0xFF0D141F) : Colors.white,
      child: SafeArea(
        top: false,
        child: Text(
          _hint.isEmpty ? '点屏幕起跳' : _hint,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 画

class _RopePainter extends CustomPainter {
  _RopePainter({
    required this.dark,
    required this.phase,
    required this.jump,
    required this.myFallen,
    required this.peerFallen,
    required this.pull,
    required this.flash,
    required this.playing,
    required this.seed,
    this.compact = false,
  });

  final bool dark;
  final double phase;
  final double jump;
  final bool myFallen;
  final bool peerFallen;
  final double pull;
  final int flash;
  final bool playing;
  final int seed;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final groundY = compact ? h * 0.86 : h * 0.78;

    _paintSky(canvas, size);

    // 人的站位：我在左，对方在右
    final lx = compact ? w * 0.24 : w * 0.27;
    final rx = compact ? w * 0.76 : w * 0.73;
    final scale = compact ? 0.62 : 1.0;
    final bodyH = 62.0 * scale;

    // 手的高度：站着时在肩下方，摔倒时贴地
    final handY = groundY - bodyH - 8 * scale;
    final jumpL = myFallen ? 0.0 : jump;
    final jumpR = peerFallen ? 0.0 : jump;

    final handL = Offset(lx + 20 * scale, handY - jumpL * 34 * scale);
    final handR = Offset(rx - 20 * scale, handY - jumpR * 34 * scale);

    _paintRope(canvas, handL, handR, groundY, size);

    // 影子
    _shadow(canvas, lx, groundY, jumpL, scale);
    _shadow(canvas, rx, groundY, jumpR, scale);

    _figure(
      canvas,
      Offset(lx, groundY),
      jump: jumpL,
      fallen: myFallen,
      hand: handL,
      skin: const Color(0xFFF3D2AE),
      cloth: kBrand,
      hair: dark ? const Color(0xFF23303F) : const Color(0xFF2C3A4A),
      faceRight: true,
      scale: scale,
      pull: peerFallen ? pull : 0,
    );
    _figure(
      canvas,
      Offset(rx, groundY),
      jump: jumpR,
      fallen: peerFallen,
      hand: handR,
      skin: const Color(0xFFF3D2AE),
      cloth: const Color(0xFFFF8A4C),
      hair: dark ? const Color(0xFF23303F) : const Color(0xFF2C3A4A),
      faceRight: false,
      scale: scale,
      pull: 0,
    );
  }

  void _paintSky(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [const Color(0xFF070C14), const Color(0xFF0D1A22)]
              : [const Color(0xFFEFF3F6), const Color(0xFFE2EAE4)],
        ).createShader(rect),
    );

    // 远处一点点萤光
    final r = Random(seed);
    final dot = Paint()..color = kBrand.withValues(alpha: dark ? 0.24 : 0.14);
    for (var i = 0; i < 26; i++) {
      final x = r.nextDouble() * size.width;
      final y = r.nextDouble() * size.height * 0.55;
      canvas.drawCircle(Offset(x, y), 0.8 + r.nextDouble() * 1.5, dot);
    }

    // 地面
    final gy = compact ? size.height * 0.86 : size.height * 0.78;
    canvas.drawRect(
      Rect.fromLTWH(0, gy, size.width, size.height - gy),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [const Color(0xFF0F1B1A), const Color(0xFF0A1210)]
              : [const Color(0xFFDCE6DC), const Color(0xFFD2DED2)],
        ).createShader(Rect.fromLTWH(0, gy, size.width, size.height - gy)),
    );
  }

  /// 绳：一条二次贝塞尔，控制点高度决定松紧
  void _paintRope(
    Canvas canvas,
    Offset a,
    Offset b,
    double groundY,
    Size size,
  ) {
    final handY = (a.dy + b.dy) / 2;
    final maxSag = (groundY - handY + 6).clamp(10.0, 400.0);
    // phase 0 绳子扫到最低，0.5 收在最高
    final k = (0.5 + 0.5 * cos(2 * pi * phase)).clamp(0.0, 1.0);
    final sag = 14 + (maxSag - 14) * k;

    // 有人摔倒时绳子松一点、往下垂
    final slack = (myFallen || peerFallen) ? 10.0 : 0.0;
    final ctrl = Offset((a.dx + b.dx) / 2, handY + 2 * (sag + slack));

    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, b.dx, b.dy);

    // 绳子的光
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..color = kBrand.withValues(alpha: 0.16)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..color = dark ? const Color(0xFFBEE58A) : const Color(0xFF6E8F3C),
    );
    // 绳头两个小结
    canvas.drawCircle(
      a,
      3.4,
      Paint()..color = dark ? const Color(0xFFBEE58A) : const Color(0xFF6E8F3C),
    );
    canvas.drawCircle(
      b,
      3.4,
      Paint()..color = dark ? const Color(0xFFBEE58A) : const Color(0xFF6E8F3C),
    );
  }

  void _shadow(Canvas canvas, double x, double groundY, double jump, double s) {
    final t = (1 - jump * 0.75).clamp(0.25, 1.0);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(x, groundY + 3),
        width: 44 * s * t,
        height: 9 * s * t,
      ),
      Paint()..color = Colors.black.withValues(alpha: dark ? 0.32 : 0.1),
    );
  }

  /// 一个人：头、身体、两条腿、一只手（另一只手连同握着绳）
  void _figure(
    Canvas canvas,
    Offset foot, {
    required double jump,
    required bool fallen,
    required Offset hand,
    required Color skin,
    required Color cloth,
    required Color hair,
    required bool faceRight,
    required double scale,
    required double pull,
  }) {
    final s = scale;
    final lift = jump * 34 * s;
    final dir = faceRight ? 1.0 : -1.0;

    canvas.save();
    if (fallen) {
      // 摔倒：整个人往握绳那侧倒下去
      canvas.translate(foot.dx, foot.dy - 6 * s);
      canvas.rotate(dir * 1.28);
      canvas.translate(0, -6 * s);
    } else {
      canvas.translate(foot.dx, foot.dy - lift);
    }

    final headR = 11.5 * s;
    final hipY = -26 * s;
    final shoulderY = -44 * s;
    final headY = -58 * s;

    // 腿：腾空时收起来，落地时伸直
    final tuck = jump * 10 * s;
    final legPaint = Paint()
      ..color = dark ? const Color(0xFF2A3644) : const Color(0xFF3A4656)
      ..strokeWidth = 5 * s
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(
      Offset(-3 * s, hipY),
      Offset(-6 * s, -2 * s + tuck * 0.4),
      legPaint,
    );
    canvas.drawLine(
      Offset(3 * s, hipY),
      Offset(6 * s, -2 * s + tuck * 0.4),
      legPaint,
    );

    // 身体
    final bodyRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(-9 * s, shoulderY, 9 * s, hipY + 2 * s),
      Radius.circular(6 * s),
    );
    canvas.drawRRect(bodyRect, Paint()..color = cloth);
    // 衣服上的一点高光，别看着像色块
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(-6 * s, shoulderY + 3 * s, -1 * s, hipY),
        Radius.circular(3 * s),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.16),
    );

    // 头
    canvas.drawCircle(Offset(0, headY), headR, Paint()..color = skin);
    // 头发：一半的圆
    canvas.drawArc(
      Rect.fromCircle(center: Offset(0, headY), radius: headR),
      pi * 1.02,
      pi * 0.96,
      true,
      Paint()..color = hair,
    );
    // 眼睛
    final eye = Paint()..color = const Color(0xFF2A2F36);
    canvas.drawCircle(Offset(dir * 3.4 * s, headY + 1 * s), 1.5 * s, eye);
    canvas.drawCircle(Offset(dir * -2.2 * s, headY + 1 * s), 1.5 * s, eye);
    // 腮红
    canvas.drawCircle(
      Offset(dir * 6 * s, headY + 4.4 * s),
      2.2 * s,
      Paint()..color = const Color(0xFFE98B7A).withValues(alpha: 0.55),
    );

    canvas.restore();

    // 手臂画在世界坐标里，才能正好搭在绳头上
    final shoulder = fallen
        ? Offset(foot.dx + dir * 8 * s, foot.dy - 14 * s)
        : Offset(foot.dx + dir * 6 * s, foot.dy - lift + shoulderY + 5 * s);
    canvas.drawLine(
      shoulder,
      hand,
      Paint()
        ..color = skin
        ..strokeWidth = 4.6 * s
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(hand, 3.4 * s, Paint()..color = skin);
    // 握绳的手上缠一圈
    canvas.drawCircle(
      hand,
      3.4 * s,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6 * s
        ..color = dark ? const Color(0xFFBEE58A) : const Color(0xFF6E8F3C),
    );
  }

  @override
  bool shouldRepaint(covariant _RopePainter o) =>
      o.phase != phase ||
      o.jump != jump ||
      o.myFallen != myFallen ||
      o.peerFallen != peerFallen ||
      o.pull != pull ||
      o.flash != flash ||
      o.dark != dark ||
      o.playing != playing;
}
