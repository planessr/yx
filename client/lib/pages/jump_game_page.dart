import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/stickers.dart';
import '../core/theme.dart';

/// 双人跳一跳。
///
/// 规则很简单：轮流跳，蓄力越久跳越远，落在下一个方块上得一分，
/// 掉下去就换人，掉三次结束，比谁分高。
///
/// 两个人怎么同步：只同步「结果」，不同步过程。开局时发起方生成一个随机种子发过去，
/// 两边用同一个种子长出同一串方块；每次跳完把「我这一跳得分 / 有没有掉下去」发给对方。
/// 这样对方看不到你跳跃的过程，但局面永远是一致的，也不会因为丢包把两边搞乱。
class JumpGamePage extends StatefulWidget {
  const JumpGamePage({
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
  State<JumpGamePage> createState() => _JumpGamePageState();
}

class _JumpGamePageState extends State<JumpGamePage>
    with SingleTickerProviderStateMixin {
  // ---- 局面 ----
  int _seed = 0;
  bool _started = false;
  bool _myTurn = false;
  int _myScore = 0;
  int _peerScore = 0;
  int _myLives = 3;
  int _peerLives = 3;
  bool _over = false;
  String _hint = '等对方开始，或者你先开始';

  // ---- 动作 ----
  bool _charging = false;
  bool _flying = false;
  double _power = 0;
  int _idx = 0; // 现在站在第几个方块上
  double _playerX = 0; // 世界坐标
  double _playerY = 0; // 相对地面的高度（正数向上）
  int _flyStart = 0;
  double _flyFrom = 0;
  double _flyTo = 0;
  bool _falling = false;

  final List<double> _squares = []; // 每个方块的左边世界坐标
  static const double _squareW = 58;
  static const double _viewShift = 0.28; // 当前方块固定在屏幕左侧 28% 处

  Timer? _tick;
  Timer? _chargeTimer;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    app.onGameEvent = _onEvent;
    _tick = Timer.periodic(const Duration(milliseconds: 16), (_) => _frame());
  }

  @override
  void dispose() {
    app.onGameEvent = null;
    _tick?.cancel();
    _chargeTimer?.cancel();
    super.dispose();
  }

  // ---------------- 对外收发 ----------------

  Future<void> _begin() async {
    final seed = DateTime.now().millisecondsSinceEpoch % 100000;
    _build(seed);
    setState(() {
      _started = true;
      _myTurn = true;
      _over = false;
      _myScore = 0;
      _peerScore = 0;
      _myLives = 3;
      _peerLives = 3;
      _hint = '你先跳，长按蓄力';
    });
    await app.gameRelay(widget.chatId, 'begin', {'seed': seed});
  }

  void _onEvent(Map<String, dynamic> d) {
    final from = (d['from'] as num?)?.toInt() ?? 0;
    if (from == app.me?.id) return;
    final kind = d['kind'] as String? ?? '';
    final p = (d['payload'] as Map?)?.cast<String, dynamic>() ?? {};

    switch (kind) {
      case 'begin':
        final seed = (p['seed'] as num?)?.toInt() ?? 0;
        if (seed == 0) return;
        _build(seed);
        setState(() {
          _started = true;
          _over = false;
          // 发起方先手，我等着
          _myTurn = false;
          _myScore = 0;
          _peerScore = 0;
          _myLives = 3;
          _peerLives = 3;
          _hint = '${widget.peerName} 先跳';
        });
        break;
      case 'step':
        final score = (p['score'] as num?)?.toInt() ?? 0;
        final dead = p['dead'] as bool? ?? false;
        // 对方一直跳到掉下去为止，所以只有掉下去那一刻回合才交给我
        setState(() {
          _peerScore = score;
          if (dead) {
            _peerLives = max(0, _peerLives - 1);
            if (_peerLives <= 0) {
              _finish('你赢了');
            } else {
              _myTurn = true;
              _hint = '对方掉下去了，轮到你了';
            }
          } else {
            _hint = '${widget.peerName} 还在跳（$score 分）';
          }
        });
        break;
      case 'quit':
        setState(() {
          _started = false;
          _hint = '对方离开了，可以重开一局';
        });
        break;
    }
  }

  Future<void> _reportStep(bool dead) async {
    await app.gameRelay(widget.chatId, 'step', {
      'score': _myScore,
      'dead': dead,
    });
  }

  void _finish(String text) {
    setState(() {
      _over = true;
      _myTurn = false;
      _hint = text;
    });
  }

  // ---------------- 局面生成 ----------------

  void _build(int seed) {
    _seed = seed;
    final r = Random(seed);
    _squares
      ..clear()
      ..add(0);
    var x = 0.0;
    for (var i = 0; i < 40; i++) {
      x += 78 + r.nextDouble() * 92; // 步长 78~170，蓄满一定能到
      _squares.add(x);
    }
    _idx = 0;
    _playerX = _squareW / 2;
    _playerY = 0;
    _falling = false;
    _flying = false;
    _power = 0;
  }

  // ---------------- 每帧 ----------------

  void _frame() {
    if (!mounted) return;
    var dirty = false;
    if (_charging) {
      setState(() {
        _power = min(1.0, _power + 16 / 1300);
      });
      return;
    }
    if (_flying) {
      final t = (DateTime.now().millisecondsSinceEpoch - _flyStart) / 480;
      if (t >= 1) {
        _land();
      } else {
        setState(() {
          _playerX = _flyFrom + (_flyTo - _flyFrom) * t;
          _playerY = 4 * 78 * t * (1 - t) * (0.5 + _power * 0.7);
        });
      }
      dirty = true;
    } else if (_falling) {
      setState(() {
        _playerY -= 9;
      });
      dirty = true;
    }
    if (dirty) return;
  }

  void _startCharge() {
    if (!_canPlay) return;
    HapticFeedback.selectionClick();
    _chargeTimer?.cancel();
    setState(() {
      _charging = true;
      _power = 0;
    });
  }

  void _release() {
    if (!_charging) return;
    setState(() => _charging = false);
    final target = _playerX + 34 + _power * 148;
    setState(() {
      _flying = true;
      _flyFrom = _playerX;
      _flyTo = target;
      _flyStart = DateTime.now().millisecondsSinceEpoch;
    });
  }

  bool get _canPlay =>
      _started && !_over && _myTurn && !_flying && !_falling && !_charging;

  void _land() {
    final next = _idx + 1;
    final left = next < _squares.length ? _squares[next] : -1.0;
    final right = left + _squareW;
    final hit = left >= 0 && _playerX >= left && _playerX <= right + 6;
    setState(() {
      _flying = false;
      _playerY = 0;
    });
    if (hit) {
      HapticFeedback.lightImpact();
      setState(() {
        _idx = next;
        _myScore++;
        _playerX = left + _squareW / 2;
        _power = 0;
        _hint = '漂亮，$_myScore 分，接着跳';
      });
      _reportStep(false);
      if (_myScore >= 10) _finish('你先到 10 分，赢了');
    } else {
      HapticFeedback.heavyImpact();
      setState(() {
        _falling = true;
        _hint = '掉下去了，换对方';
      });
      Future.delayed(const Duration(milliseconds: 620), () {
        if (!mounted) return;
        setState(() {
          _falling = false;
          _myLives = max(0, _myLives - 1);
          _myTurn = false;
          _playerX = _squareW / 2;
          _playerY = 0;
          _idx = 0;
          _power = 0;
          if (_myLives <= 0) {
            _over = true;
            _hint = '你掉完三次了，${widget.peerName} 赢';
          } else {
            _hint = '等 ${widget.peerName} 跳';
          }
        });
        _reportStep(true);
      });
    }
  }

  // ---------------- 渲染 ----------------

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final screenW = MediaQuery.sizeOf(context).width;
    final camX = _started ? _squares[_idx] - screenW * _viewShift : 0.0;
    final groundY = 300.0;

    return Scaffold(
      backgroundColor: dark ? const Color(0xFF070C14) : const Color(0xFFEFF3F6),
      appBar: AppBar(
        title: const Text('跳一跳'),
        actions: [
          IconButton(
            tooltip: '重开一局',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () {
              app.gameRelay(widget.chatId, 'quit', {});
              setState(() {
                _started = false;
                _over = false;
                _hint = '等对方开始，或者你先开始';
              });
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _scoreBar(dark),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _startCharge(),
              onTapUp: (_) => _release(),
              onTapCancel: _release,
              child: ClipRect(
                child: Stack(
                  children: [
                    // 夜空背景
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _SkyPainter(dark: dark, seed: _seed),
                      ),
                    ),
                    if (_started) ...[
                      // 方块
                      for (var i = 0; i < _squares.length; i++)
                        if ((_squares[i] - camX) > -120 &&
                            (_squares[i] - camX) < screenW + 120)
                          Positioned(
                            left: _squares[i] - camX,
                            top: groundY,
                            child: Container(
                              width: _squareW,
                              height: 400,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: i == _idx
                                      ? [kBrand, kBrand.withValues(alpha: 0.55)]
                                      : [
                                          kBrand.withValues(alpha: 0.42),
                                          kBrand.withValues(alpha: 0.16),
                                        ],
                                ),
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(7),
                                ),
                              ),
                            ),
                          ),
                      // 角色：就是那只萤火虫
                      Positioned(
                        left: _playerX - camX - 29,
                        top: groundY - 60 - _playerY,
                        child: Transform.rotate(
                          angle: _flying ? (_playerY > 20 ? -0.16 : 0.12) : 0,
                          child: SizedBox(
                            width: 58,
                            height: 58,
                            child: stickerImage('s01', size: 58),
                          ),
                        ),
                      ),
                      // 蓄力条
                      if (_charging)
                        Positioned(
                          left: screenW * 0.5 - 90,
                          top: groundY - 130,
                          child: _powerBar(),
                        ),
                    ],
                    if (!_started) _startPanel(dark),
                    if (_over) _overPanel(dark),
                  ],
                ),
              ),
            ),
          ),
          _hintBar(dark),
        ],
      ),
    );
  }

  Widget _scoreBar(bool dark) {
    Widget score(String name, int v, bool mine) {
      return Column(
        children: [
          Text(
            name,
            style: TextStyle(
              fontSize: 12,
              color: mine ? Yx.accent(context) : Yx.dim(context),
            ),
          ),
          Text(
            '$v',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              color: mine ? Yx.accent(context) : Yx.fg(context),
            ),
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 12),
      color: dark ? const Color(0xFF0D141F) : Colors.white,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          score('我', _myScore, true),
          Column(
            children: [
              Text(
                _started ? (_myTurn ? '轮到我' : '等对方') : '未开始',
                style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  _hearts(_myLives),
                  const SizedBox(width: 18),
                  _hearts(_peerLives),
                ],
              ),
            ],
          ),
          score(widget.peerName, _peerScore, false),
        ],
      ),
    );
  }

  Widget _hearts(int n) {
    return Row(
      children: [
        for (var i = 0; i < 3; i++)
          Icon(
            i < n ? Icons.circle : Icons.circle_outlined,
            size: 7,
            color: i < n ? kBrand : Yx.dim(context).withValues(alpha: 0.4),
          ),
      ],
    );
  }

  Widget _powerBar() {
    return Container(
      width: 180,
      height: 12,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(7),
      ),
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: _power.clamp(0.02, 1.0),
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [kBrand, Color(0xFFF3C94B)]),
            borderRadius: BorderRadius.circular(7),
          ),
        ),
      ),
    );
  }

  Widget _startPanel(bool dark) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 40),
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF111A26) : Colors.white,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 84,
              height: 84,
              child: stickerImage('s01', size: 84),
            ),
            const SizedBox(height: 14),
            Text(
              '两个人轮流跳',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Yx.fg(context),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '按住屏幕蓄力，松手起跳。\n落在下一个方块上得 1 分，掉下去换人，\n掉三次结束，或者谁先到 10 分。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: Yx.dim(context),
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _begin,
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: kBrandInk,
                  minimumSize: const Size(0, 46),
                ),
                child: const Text('开始对局'),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '对方会自动进入同一局',
              style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _overPanel(bool dark) {
    return Center(
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF111A26) : Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _myScore > _peerScore
                  ? '你赢了 🎉'
                  : _myScore == _peerScore
                  ? '平局'
                  : '${widget.peerName} 赢了',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Yx.fg(context),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '$_myScore : $_peerScore',
              style: TextStyle(fontSize: 22, color: Yx.accent(context)),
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
      color: dark ? const Color(0xFF0D141F) : Colors.white,
      child: SafeArea(
        top: false,
        child: Text(
          _hint,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: Yx.dim(context)),
        ),
      ),
    );
  }
}

/// 夜空：一点点星和远处萤光，纯手绘，不占资源
class _SkyPainter extends CustomPainter {
  _SkyPainter({required this.dark, required this.seed});
  final bool dark;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Random(seed == 0 ? 7 : seed);
    final dot = Paint()..color = kBrand.withValues(alpha: dark ? 0.3 : 0.16);
    for (var i = 0; i < 34; i++) {
      final x = r.nextDouble() * size.width;
      final y = r.nextDouble() * size.height * 0.62;
      final rad = 0.8 + r.nextDouble() * 1.6;
      canvas.drawCircle(Offset(x, y), rad, dot);
    }
    // 一层很淡的地面渐变，别让方块看着像浮在空中
    final ground = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          kBrand.withValues(alpha: 0),
          kBrand.withValues(alpha: dark ? 0.06 : 0.1),
        ],
      ).createShader(
        Rect.fromLTWH(0, size.height * 0.55, size.width, size.height * 0.45),
      );
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.55, size.width, size.height * 0.45),
      ground,
    );
  }

  @override
  bool shouldRepaint(covariant _SkyPainter old) =>
      old.dark != dark || old.seed != seed;
}