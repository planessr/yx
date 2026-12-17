import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:just_audio/just_audio.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../widgets/game_invite.dart';

/// 「跳一跳」：按住蓄力、松手起跳，落在下一个方块上。
///
/// 尽量还原微信那一版的比例和手感：
/// 方块沿一条斜向远处排开、带体积感的灰白台子，深蓝小人站在台上，
/// 按住时本体和台子一起被压扁，松手沿斜线抛出去并在空中翻一圈；
/// 落在正中间算「完美」，连击 2、4、6… 翻倍，掉下去就结束。
class JumpGamePage extends StatefulWidget {
  const JumpGamePage({
    super.key,
    required this.app,
    required this.chatId,
    required this.peerId,
    required this.peerName,
  });

  final AppState app;
  final int chatId;
  final int peerId;
  final String peerName;

  @override
  State<JumpGamePage> createState() => _JumpGamePageState();
}

enum _BlockType { cube, cylinder }

/// 一个方块：世界坐标沿斜线，u 越大越远
class _Plat {
  _Plat(this.u, this.scale, this.tint, this.type);

  final double u;
  final double scale;

  /// 0 = 中性灰白，其余是偶尔出现的彩色台子
  final int tint;
  final _BlockType type;
}

enum _Mode { idle, charging, jumping, falling, over }

class _JumpGamePageState extends State<JumpGamePage>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;

  final Random _rnd = Random();

  final List<_Plat> _plats = [];
  int _cur = 0;

  _Mode _mode = _Mode.idle;
  double _power = 0;

  double _ju0 = 0;
  double _ju1 = 0;
  double _jt = 0;
  double _fall = 0;

  double _cam = 0;
  double _camTarget = 0;

  double _squash = 0;

  int _score = 0;
  int _best = 0;
  int _combo = 0;
  int _peerScore = 0;
  bool _invited = false;
  Timer? _noteTimer;

  String _perf = '';
  double _perfT = 0;

  bool _muted = false;
  AudioPlayer? _bgm;
  bool _disposed = false;

  /// 一个世界单位在屏幕上的横向长度
  double _s = 116;
  double _w = 390;
  double _h = 780;

  AppState get app => widget.app;

  /// 台子配色：中性灰白为主，偶尔彩色
  static const List<List<Color>> _tints = [
    [
      Color(0xFFF1F3F6),
      Color(0xFFDCE2E9),
      Color(0xFFC7CFD9),
      Color(0xFFB4BEC9),
    ],
    [
      Color(0xFFE6F0F2),
      Color(0xFFCFE0E4),
      Color(0xFFB8CDD3),
      Color(0xFFA3BBC2),
    ],
    [
      Color(0xFFF5ECE4),
      Color(0xFFE7D6C7),
      Color(0xFFD2BEA9),
      Color(0xFFBEA893),
    ],
    [
      Color(0xFFECE9F4),
      Color(0xFFD8D2E7),
      Color(0xFFC1B8D6),
      Color(0xFFAAA0C2),
    ],
    [
      Color(0xFFE8F1E9),
      Color(0xFFD0E2D3),
      Color(0xFFB6CEBB),
      Color(0xFF9DB8A3),
    ],
  ];

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_frame)..start();
    _newGame();
    _initBgm();
    app.onGameEvent = _onEvent;
    Sfx.warm();
  }

  @override
  void dispose() {
    _disposed = true;
    app.onGameEvent = null;
    _ticker.dispose();
    try {
      _bgm?.dispose();
    } catch (_) {}
    Sfx.mute(false);
    super.dispose();
  }

  Future<void> _initBgm() async {
    try {
      final p = AudioPlayer();
      _bgm = p;
      await p.setAsset('assets/sounds/dice_bgm.m4a');
      await p.setLoopMode(LoopMode.one);
      await p.setVolume(0.22);
      if (!_muted && !_disposed) unawaited(p.play());
    } catch (_) {}
  }

  Future<void> _invitePeer() async {
    await app.sendText(
      widget.chatId,
      inviteText(
        'jump',
        '${widget.peerName.isEmpty ? 'TA' : widget.peerName} 来比一局跳一跳',
      ),
    );
    if (!mounted) return;
    // 页面里给一句就行，不弹底部横幅
    setState(() => _invited = true);
    _noteTimer?.cancel();
    _noteTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _invited = false);
    });
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    Sfx.mute(_muted);
    try {
      if (_muted) {
        _bgm?.pause();
      } else {
        _bgm?.play();
      }
    } catch (_) {}
  }

  void _onEvent(Map<String, dynamic> d) {
    final from = (d['from'] as num?)?.toInt() ?? 0;
    if (from != widget.peerId) return;
    if ((d['kind'] as String? ?? '') != 'score') return;
    final p = d['payload'];
    if (p is! Map) return;
    final s = (p['score'] as num?)?.toInt() ?? 0;
    if (mounted) setState(() => _peerScore = s);
  }

  void _relayScore() {
    unawaited(app.gameRelay(widget.chatId, 'score', {'score': _score}));
  }

  // ---------------------------------------------------------------- 局

  void _newGame() {
    _plats.clear();
    _plats.add(_Plat(0, 1.0, 0, _BlockType.cube));
    _extend();
    _cur = 0;
    _mode = _Mode.idle;
    _power = 0;
    _jt = 0;
    _fall = 0;
    _squash = 0;
    _score = 0;
    _combo = 0;
    _cam = 0;
    _camTarget = 0;
    _perf = '';
    _perfT = 0;
  }

  double get _maxJump => 2.02;

  void _extend() {
    while (_plats.length < _cur + 6) {
      final gap = 1.02 + _rnd.nextDouble() * 0.86;
      final shrink = (1.0 - min(_plats.length, 40) * 0.004).clamp(0.78, 1.0);
      final tint = _rnd.nextDouble() < 0.32 ? 1 + _rnd.nextInt(4) : 0;
      final type = _rnd.nextDouble() < 0.4
          ? _BlockType.cylinder
          : _BlockType.cube;
      _plats.add(_Plat(_plats.last.u + gap, shrink, tint, type));
    }
  }

  void _startCharge() {
    if (_mode != _Mode.idle) return;
    setState(() {
      _mode = _Mode.charging;
      _power = 0;
    });
  }

  void _release() {
    if (_mode != _Mode.charging) return;
    final dist = _power * _maxJump;
    setState(() {
      _mode = _Mode.jumping;
      _ju0 = _plats[_cur].u;
      _ju1 = _plats[_cur].u + dist;
      _jt = 0;
      _power = 0;
    });
    Sfx.play('jump');
  }

  void _frame(Duration now) {
    final dt = _last == Duration.zero
        ? 0.016
        : (now - _last).inMicroseconds / 1e6;
    _last = now;
    if (_disposed) return;
    final d = dt.clamp(0.0, 0.05);
    var dirty = false;

    if (_mode == _Mode.charging) {
      _power = min(1.0, _power + d / 1.02);
      _squash = _power;
      dirty = true;
    } else if (_mode == _Mode.idle) {
      if (_squash > 0) {
        _squash = max(0, _squash - d * 4);
        dirty = true;
      }
    }

    if (_mode == _Mode.jumping) {
      _jt += d / 0.48;
      if (_jt >= 1) {
        _jt = 1;
        _land();
      }
      dirty = true;
    }

    if (_mode == _Mode.falling) {
      _fall += d;
      if (_fall > 0.9) {
        _mode = _Mode.over;
        if (_score > _best) _best = _score;
        _relayScore();
      }
      dirty = true;
    }

    if ((_cam - _camTarget).abs() > 0.001) {
      _cam += (_camTarget - _cam) * min(1.0, d * 10);
      dirty = true;
    }

    if (_perfT > 0) {
      _perfT = max(0, _perfT - d * 1.5);
      dirty = true;
    }

    if (dirty) setState(() {});
  }

  void _land() {
    final next = _cur + 1;
    final plat = _plats[next];
    final offset = (_ju1 - plat.u).abs();
    final half = 0.5 * plat.scale;

    if (offset <= half * 0.94) {
      _cur = next;
      final perfect = offset <= 0.085;
      if (perfect) {
        _combo++;
        final gain = 2 + (_combo - 1) * 2;
        _score += gain;
        _perf = '完美 +$gain';
        _perfT = 1;
        Sfx.play('pass');
      } else {
        _combo = 0;
        _score += 1;
        _perf = '';
        Sfx.play('step');
      }
      _mode = _Mode.idle;
      _jt = 0;
      _fall = 0;
      _extend();
      _camTarget = plat.u;
      _relayScore();
    } else {
      _mode = _Mode.falling;
      _fall = 0;
      Sfx.play('fall');
    }
  }

  // ---------------------------------------------------------------- 画面

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F3F5),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (ctx, box) {
            _layout(box.maxWidth, box.maxHeight);
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) {
                // 顶部那排是按钮，别一点就开始蓄力
                if (e.localPosition.dy < 120) return;
                _startCharge();
              },
              onPointerUp: (_) => _release(),
              onPointerCancel: (_) => _release(),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _Scene(
                          plats: _plats,
                          cur: _cur,
                          s: _s,
                          cam: _cam,
                          mode: _mode,
                          squash: _squash,
                          jt: _jt,
                          ju0: _ju0,
                          ju1: _ju1,
                          fall: _fall,
                          w: _w,
                          h: _h,
                        ),
                      ),
                    ),
                  ),
                  _hud(),
                  // 邀请发出后页面里飘一句，两秒自己淡掉
                  if (_invited)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 58,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.9),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '邀请已发到聊天，等 TA 点开',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF6E7B8A),
                                decoration: TextDecoration.none,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_perfT > 0 && _perf.isNotEmpty)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: box.maxHeight * 0.26,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity: _perfT.clamp(0.0, 1.0),
                          child: Column(
                            children: [
                              Text(
                                _perf,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF3A4756),
                                  letterSpacing: 1,
                                ),
                              ),
                              if (_combo > 1)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    '连击 x$_combo',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF98A4B2),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_mode == _Mode.idle && _score == 0) _hint(),
                  if (_mode == _Mode.over) _overCard(),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _layout(double w, double h) {
    _w = w;
    _h = h;
    _s = min(w * 0.29, 148);
  }

  Widget _hud() {
    return Positioned(
      left: 20,
      right: 20,
      top: 8,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: () => Navigator.of(context).maybePop(),
                behavior: HitTestBehavior.opaque,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: 8, right: 12),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 19,
                    color: Color(0xFF8A97A6),
                  ),
                ),
              ),
              Text(
                '$_score',
                style: const TextStyle(
                  fontSize: 46,
                  height: 1.0,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF3A4756),
                  shadows: [
                    Shadow(
                      color: Color(0x12000000),
                      blurRadius: 10,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '最高 $_best',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF9AA6B4),
                ),
              ),
            ],
          ),
          const Spacer(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              GestureDetector(
                onTap: _invitePeer,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: 10, right: 12),
                  child: Icon(
                    Icons.person_add_alt_1_rounded,
                    size: 19,
                    color: Color(0xFF9AA6B4),
                  ),
                ),
              ),
              GestureDetector(
                onTap: _toggleMute,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Icon(
                    _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                    size: 19,
                    color: const Color(0xFF9AA6B4),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'TA  $_peerScore',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF7C8A99),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hint() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 60,
      child: IgnorePointer(
        child: Column(
          children: const [
            Text(
              '按住蓄力 · 松手起跳',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF8A97A6),
                letterSpacing: 0.5,
              ),
            ),
            SizedBox(height: 7),
            Text(
              '落在方块正中间算「完美」，连击 2、4、6… 翻倍',
              style: TextStyle(fontSize: 11, color: Color(0xFFAEB8C4)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _overCard() {
    return Positioned.fill(
      child: Container(
        color: Colors.white.withValues(alpha: 0.55),
        alignment: Alignment.center,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 46),
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(
                color: Color(0x1F000000),
                blurRadius: 26,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '这局结束了',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF98A4B2),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '$_score',
                style: const TextStyle(
                  fontSize: 48,
                  height: 1,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF3A4756),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '最高 $_best　·　${widget.peerName} $_peerScore',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFFA0ACB9),
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: () => setState(_newGame),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF3A4756),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  child: const Text(
                    '再来一局',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 场景：背景、斜向排开的台子、小人、影子
class _Scene extends CustomPainter {
  _Scene({
    required this.plats,
    required this.cur,
    required this.s,
    required this.cam,
    required this.mode,
    required this.squash,
    required this.jt,
    required this.ju0,
    required this.ju1,
    required this.fall,
    required this.w,
    required this.h,
  });

  final List<_Plat> plats;
  final int cur;
  final double s;
  final double cam;
  final _Mode mode;
  final double squash;
  final double jt;
  final double ju0;
  final double ju1;
  final double fall;
  final double w;
  final double h;

  static const double _kx = 0.92;
  static const double _ky = 0.50;

  double get _anchorX => w * 0.30;
  double get _anchorY => h * 0.66;

  Offset _pos(double u) =>
      Offset(_anchorX + (u - cam) * s * _kx, _anchorY - (u - cam) * s * _ky);

  @override
  void paint(Canvas canvas, Size size) {
    _background(canvas, size);

    // 远的先画，近的压在上面
    for (var i = plats.length - 1; i >= 0; i--) {
      final p = plats[i];
      final c = _pos(p.u);
      final halfW = s * 0.5 * p.scale;
      if (c.dx + halfW * 2 < -40 || c.dx - halfW * 2 > w + 40) continue;
      if (c.dy < -s || c.dy > h + s) continue;
      _block(canvas, c, halfW, p, i == cur && mode == _Mode.charging);
    }

    _figure(canvas);
  }

  // ------------------------------------------------------------- 小人

  void _figure(Canvas canvas) {
    double u = plats[cur].u;
    double lift = 0;
    double spin = 0;
    double drop = 0;
    double stretch = 0;

    if (mode == _Mode.jumping) {
      final t = jt;
      final e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2;
      u = ju0 + (ju1 - ju0) * e;
      lift = sin(pi * t) * s * 1.05;
      spin = t * 2 * pi;
      stretch = sin(pi * t) * 0.10;
    } else if (mode == _Mode.falling) {
      u = ju1;
      drop = fall * fall * 460;
      spin = fall * 2.6;
    }

    final base = _pos(u);
    final groundY = base.dy;

    // 影子：跳起来就散开变淡
    final shW = s * 0.30;
    final fade = (1 - lift / (s * 1.6)).clamp(0.2, 1.0);
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(base.dx, groundY + s * 0.02),
        width: shW * (0.7 + 0.5 * fade),
        height: shW * 0.30 * (0.7 + 0.4 * fade),
      ),
      Paint()
        ..color = const Color(0xFF5C6A78).withValues(alpha: 0.20 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
    );

    final sq = mode == _Mode.charging ? squash : 0.0;
    final scaleY = (1 - sq * 0.34 + stretch).clamp(0.4, 1.4);
    final scaleX = (1 + sq * 0.30 - stretch * 0.4).clamp(0.6, 1.4);

    canvas.save();
    canvas.translate(base.dx, groundY - lift + drop);
    if (spin != 0) canvas.rotate(spin);
    _body(canvas, s, scaleX, scaleY);
    canvas.restore();
  }

  /// 小人：深蓝柱身 + 头顶浅色圆球，比例照着原作
  void _body(Canvas canvas, double s, double scaleX, double scaleY) {
    final bodyW = s * 0.215 * scaleX;
    final bodyH = s * 0.44 * scaleY;
    final headR = s * 0.098 * (0.6 + 0.4 * scaleX);

    final bodyRect = Rect.fromLTWH(-bodyW / 2, -bodyH, bodyW, bodyH);
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        bodyRect,
        topLeft: Radius.circular(bodyW * 0.30),
        topRight: Radius.circular(bodyW * 0.30),
        bottomLeft: Radius.circular(bodyW * 0.48),
        bottomRight: Radius.circular(bodyW * 0.48),
      ),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Color(0xFF44586F), Color(0xFF2C3D52), Color(0xFF1E2C3D)],
          stops: [0.0, 0.5, 1.0],
        ).createShader(bodyRect),
    );

    // 脖子上的那道暗
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          -bodyW * 0.22,
          -bodyH - headR * 0.18,
          bodyW * 0.44,
          headR * 0.55,
        ),
        Radius.circular(headR * 0.3),
      ),
      Paint()..color = const Color(0xFF17222F).withValues(alpha: 0.35),
    );

    final headC = Offset(0, -bodyH - headR * 0.62);
    canvas.drawCircle(
      headC,
      headR,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFFFFF), Color(0xFFE7ECF2), Color(0xFFC9D3DE)],
          stops: [0.0, 0.55, 1.0],
        ).createShader(Rect.fromCircle(center: headC, radius: headR)),
    );
  }

  // ------------------------------------------------------------- 台子

  void _block(Canvas canvas, Offset c, double halfW, _Plat p, bool pressed) {
    final t = _JumpGamePageState._tints[p.tint];
    // 等距方块：顶面是菱形，左、右两面各露一半
    final sq = halfW * 0.52;
    final h = s * 0.235 * p.scale;
    final sink = pressed ? s * 0.018 * squash : 0.0;
    final dx = c.dx;
    final dy = c.dy + sink;

    final top = Offset(dx, dy - sq);
    final right = Offset(dx + halfW, dy);
    final bottom = Offset(dx, dy + sq);
    final left = Offset(dx - halfW, dy);

    // 落地投影
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(dx - halfW * 0.04, dy + h + sq * 0.55),
        width: halfW * 1.95,
        height: sq * 0.95,
      ),
      Paint()
        ..color = const Color(0xFF6C7A88).withValues(alpha: 0.17)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );

    if (p.type == _BlockType.cylinder) {
      // 圆柱：上下两个椭圆 + 两侧母线
      final body = Path()
        ..moveTo(left.dx, dy)
        ..lineTo(left.dx, dy + h)
        ..arcToPoint(
          Offset(right.dx, dy + h),
          radius: Radius.elliptical(halfW, sq),
          clockwise: false,
        )
        ..lineTo(right.dx, dy)
        ..close();
      canvas.drawPath(
        body,
        Paint()
          ..shader =
              LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [t[1], t[0], t[2], t[3]],
                stops: const [0.0, 0.32, 0.72, 1.0],
              ).createShader(
                Rect.fromLTWH(dx - halfW, dy - sq, halfW * 2, h + sq * 2),
              ),
      );
      final topRect = Rect.fromCenter(
        center: Offset(dx, dy),
        width: halfW * 2,
        height: sq * 2,
      );
      canvas.drawOval(
        topRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, t[0]],
          ).createShader(topRect),
      );
    } else {
      // 左面偏暗、右面更暗，顶面最亮 —— 光从左上打过来
      canvas.drawPath(
        Path()
          ..moveTo(left.dx, dy)
          ..lineTo(bottom.dx, bottom.dy)
          ..lineTo(bottom.dx, bottom.dy + h)
          ..lineTo(left.dx, dy + h)
          ..close(),
        Paint()..color = t[1],
      );
      canvas.drawPath(
        Path()
          ..moveTo(right.dx, dy)
          ..lineTo(bottom.dx, bottom.dy)
          ..lineTo(bottom.dx, bottom.dy + h)
          ..lineTo(right.dx, dy + h)
          ..close(),
        Paint()..color = t[3],
      );
      final topPath = Path()
        ..moveTo(top.dx, top.dy)
        ..lineTo(right.dx, right.dy)
        ..lineTo(bottom.dx, bottom.dy)
        ..lineTo(left.dx, left.dy)
        ..close();
      final topRect = Rect.fromLTRB(dx - halfW, dy - sq, dx + halfW, dy + sq);
      canvas.drawPath(
        topPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.white, t[0]],
          ).createShader(topRect),
      );
      canvas.drawPath(
        topPath,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..color = Colors.white.withValues(alpha: 0.65),
      );
    }

    // 贴着方块的一层浅影，让它站得住
    canvas.drawPath(
      Path()
        ..moveTo(left.dx, dy + h)
        ..lineTo(bottom.dx, bottom.dy + h)
        ..lineTo(right.dx, dy + h)
        ..lineTo(bottom.dx, bottom.dy + h + sq * 0.16)
        ..close(),
      Paint()
        ..color = const Color(0xFF5C6A78).withValues(alpha: 0.06)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
  }
  // ------------------------------------------------------------- 背景

  void _background(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF6F7F8), Color(0xFFEFF2F4), Color(0xFFE5EAEE)],
          stops: [0.0, 0.5, 1.0],
        ).createShader(rect),
    );

    // 上方一点微光，和原作那种很淡的光晕接近
    canvas.drawCircle(
      Offset(size.width * 0.5, size.height * 0.22),
      size.width * 0.7,
      Paint()
        ..shader =
            RadialGradient(
              colors: [
                Colors.white.withValues(alpha: 0.55),
                Colors.white.withValues(alpha: 0),
              ],
            ).createShader(
              Rect.fromCircle(
                center: Offset(size.width * 0.5, size.height * 0.22),
                radius: size.width * 0.7,
              ),
            ),
    );
  }

  @override
  bool shouldRepaint(covariant _Scene o) => true;
}
