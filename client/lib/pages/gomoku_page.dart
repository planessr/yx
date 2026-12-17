import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../widgets/game_invite.dart';
import '../widgets/user_avatar.dart';

/// 双人五子棋：15 路棋盘，轮流出子，落子实时同步给对方。
///
/// 棋盘是一块摆在深色桌面上的木纹盘，棋子按真实棋子的样子画：
/// 黑子是带高光的黑曜石，白子是带一点暖调的骨白。
/// 最后落的那一手会有一圈荧光绿的呼吸光，赢的五子连成一条发光的线。
class GomokuPage extends StatefulWidget {
  const GomokuPage({
    super.key,
    required this.app,
    required this.chatId,
    required this.peerId,
    required this.peerAvatar,
    required this.myName,
    required this.peerName,
  });

  final AppState app;
  final int chatId;
  final int peerId;
  final String peerAvatar;
  final String myName;
  final String peerName;

  @override
  State<GomokuPage> createState() => _GomokuPageState();
}

const int _kN = 15; // 15 路
const int _kCells = _kN * _kN;

class _GomokuPageState extends State<GomokuPage> with TickerProviderStateMixin {
  /// 0 空、其他是落子的人的 uid
  final List<int> _cells = List<int>.filled(_kCells, 0);
  final List<List<int>> _moves = [];

  int _turnUid = 0;
  int _winnerUid = 0;
  List<int> _winLine = const [];
  int _lastIdx = -1;

  bool _replay = false;
  bool _peerReady = false;
  bool _readyReplied = false;
  bool _muted = false;

  /// 已经点过「开始」，接下来才是邀请
  bool _started = false;

  /// 对方在申请悔棋
  bool _undoAsk = false;

  /// 我发过悔棋申请，等他点头
  bool _undoSent = false;

  /// 邀请确实发出去了
  bool _invited = false;
  String _note = '';
  Timer? _sayTimer;

  /// 上次存档留下多少手，开始面板上提一句
  int _lastHand = 0;

  /// 落点预览：先点一下选中，可以拖着挪，再点一下才真的落
  int _ghost = -1;
  bool _dragging = false;

  AudioPlayer? _bgm;

  AnimationController? _pulse;
  late final AnimationController _drop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  late final AnimationController _win = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  AppState get app => widget.app;
  int get _myId => app.me?.id ?? 0;
  int get _peerId => widget.peerId;
  int get _starterUid => (_peerId > 0 && _peerId < _myId) ? _peerId : _myId;
  bool get _iAmStarter => _starterUid == _myId;
  bool get _iAmBlack => _iAmStarter;
  bool get _isMyTurn => _turnUid == _myId && _winnerUid == 0;
  bool get _over => _winnerUid != 0 || _moves.length >= _kCells;
  bool get _draw => _winnerUid == 0 && _moves.length >= _kCells;

  @override
  void initState() {
    super.initState();
    _turnUid = _starterUid;
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);
    app.onGameEvent = _onEvent;
    Sfx.warm();
    _initBgm();
    _restore();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(app.gameRelay(widget.chatId, 'ready', {}));
    });
  }

  @override
  void dispose() {
    app.onGameEvent = null;
    try {
      _bgm?.dispose();
    } catch (_) {}
    _pulse?.dispose();
    _drop.dispose();
    _win.dispose();
    Sfx.mute(false);
    super.dispose();
  }

  // ---------------------------------------------------------------- 存档

  String get _prefKey => 'gomoku_${widget.chatId}';

  Future<void> _restore() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_prefKey);
      if (raw == null || raw.isEmpty) return;
      final d = jsonDecode(raw);
      if (d is! Map) return;
      final rawMoves = d['moves'];
      if (rawMoves is! List) return;
      final list = <List<int>>[];
      for (final e in rawMoves) {
        if (e is! List || e.length < 3) continue;
        list.add([
          (e[0] as num).toInt(),
          (e[1] as num).toInt(),
          (e[2] as num).toInt(),
        ]);
      }
      if (!mounted) return;
      setState(() {
        _lastHand = list.length;
        _applyMoves(list);
      });
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_prefKey, jsonEncode({'moves': _moves}));
    } catch (_) {}
  }

  // ---------------------------------------------------------------- 收发

  void _onEvent(Map<String, dynamic> d) {
    final from = (d['from'] as num?)?.toInt() ?? 0;
    if (from == _myId) return;
    final kind = d['kind'] as String? ?? '';
    final payload = d['payload'];
    final p = payload is Map
        ? Map<String, dynamic>.from(payload)
        : <String, dynamic>{};

    switch (kind) {
      case 'ready':
        _onPeerReady();
        break;
      case 'state':
        _adoptState(p);
        break;
      case 'move':
        _onRemoteMove(p);
        break;
      case 'reset':
        _resetLocal();
        break;
      case 'undo_req':
        if (!mounted) return;
        setState(() => _undoAsk = true);
        Sfx.play('step');
        break;
      case 'undo_ok':
        _applyUndo(_myId);
        if (mounted) setState(() => _undoSent = false);
        break;
      case 'undo_no':
        if (!mounted) return;
        setState(() => _undoSent = false);
        _say('TA 没同意这次悔棋');
        break;
    }
  }

  void _onPeerReady() {
    if (!mounted) return;
    setState(() => _peerReady = true);
    if (!_readyReplied) {
      _readyReplied = true;
      unawaited(app.gameRelay(widget.chatId, 'ready', {}));
    }
    // 谁手上棋多就按谁的对局对齐，两边一进来就是同一盘
    if (_moves.isNotEmpty) {
      unawaited(
        app.gameRelay(widget.chatId, 'state', {
          'moves': [
            for (final m in _moves) [m[0], m[1], m[2]],
          ],
        }),
      );
    }
  }

  void _adoptState(Map<String, dynamic> p) {
    final raw = p['moves'];
    if (raw is! List) return;
    final list = <List<int>>[];
    for (final e in raw) {
      if (e is! List || e.length < 3) continue;
      list.add([
        (e[0] as num).toInt(),
        (e[1] as num).toInt(),
        (e[2] as num).toInt(),
      ]);
    }
    // 短的那边跟着长的走，已经下完的不回退
    if (list.length <= _moves.length) return;
    if (!mounted) return;
    setState(() => _applyMoves(list));
    _save();
  }

  void _onRemoteMove(Map<String, dynamic> p) {
    final r = (p['r'] as num?)?.toInt() ?? -1;
    final c = (p['c'] as num?)?.toInt() ?? -1;
    if (r < 0 || c < 0 || r >= _kN || c >= _kN) return;
    if (_cells[r * _kN + c] != 0 || _over) return;
    if (!mounted) return;
    setState(() => _place(r, c, _peerId));
    _drop.forward(from: 0);
    Sfx.play('step');
    _save();
  }

  // ---------------------------------------------------------------- 棋局

  void _applyMoves(List<List<int>> list) {
    for (var i = 0; i < _kCells; i++) {
      _cells[i] = 0;
    }
    _moves.clear();
    _winnerUid = 0;
    _winLine = const [];
    _lastIdx = -1;
    _replay = true;
    for (final m in list) {
      final r = m[0], c = m[1], uid = m[2];
      if (r < 0 || c < 0 || r >= _kN || c >= _kN) continue;
      if (_cells[r * _kN + c] != 0) continue;
      _place(r, c, uid);
    }
    _replay = false;
    _turnUid = _nextTurn();
    if (_winnerUid != 0) _win.value = 1;
  }

  int _nextTurn() {
    if (_moves.isEmpty) return _starterUid;
    final last = _moves.last[2];
    if (last == _starterUid) return _starterUid == _myId ? _peerId : _myId;
    return _starterUid;
  }

  void _place(int r, int c, int uid) {
    final idx = r * _kN + c;
    _cells[idx] = uid;
    _moves.add([r, c, uid]);
    _lastIdx = idx;
    final line = _lineAt(r, c, uid);
    if (line.length >= 5) {
      _winnerUid = uid;
      _winLine = line;
      _turnUid = uid;
      if (!_replay) {
        _win.forward(from: 0);
        Sfx.play(uid == _myId ? 'win' : 'lose');
      }
      return;
    }
    _turnUid = uid == _starterUid
        ? (_starterUid == _myId ? _peerId : _myId)
        : _starterUid;
  }

  /// 找出一条 5 连（含长连），返回这条线上的格子下标
  List<int> _lineAt(int r, int c, int uid) {
    const dirs = [
      [0, 1],
      [1, 0],
      [1, 1],
      [1, -1],
    ];
    for (final d in dirs) {
      final line = <int>[r * _kN + c];
      for (final sign in [1, -1]) {
        var rr = r + d[0] * sign, cc = c + d[1] * sign;
        while (rr >= 0 && rr < _kN && cc >= 0 && cc < _kN) {
          if (_cells[rr * _kN + cc] != uid) break;
          if (sign > 0) {
            line.add(rr * _kN + cc);
          } else {
            line.insert(0, rr * _kN + cc);
          }
          rr += d[0] * sign;
          cc += d[1] * sign;
        }
      }
      if (line.length >= 5) return line;
    }
    return const [];
  }

  /// 第一次点选中、可以拖着挪，再点同一处才落子
  void _tapAt(int r, int c) {
    if (!_isMyTurn || _over) return;
    final idx = r * _kN + c;
    if (_cells[idx] != 0) return;
    if (_ghost == idx) {
      _commit();
      return;
    }
    setState(() {
      _ghost = idx;
      _undoSent = false;
    });
    Sfx.play('step');
  }

  /// 拖动时预览跟着手指走，多挪几次也不怕落错
  void _dragTo(Offset p, _Geo geo) {
    if (!_isMyTurn || _over) return;
    final hit = geo.hit(p, loose: true);
    if (hit == null) return;
    final idx = hit[0] * _kN + hit[1];
    if (_cells[idx] != 0 || idx == _ghost) return;
    setState(() => _ghost = idx);
  }

  void _commit() {
    final idx = _ghost;
    if (idx < 0 || _cells[idx] != 0) return;
    final r = idx ~/ _kN, c = idx % _kN;
    setState(() {
      _ghost = -1;
      _place(r, c, _myId);
    });
    _drop.forward(from: 0);
    Sfx.play('step');
    _save();
    unawaited(app.gameRelay(widget.chatId, 'move', {'r': r, 'c': c}));
  }

  // ---------------------------------------------------------------- 悔棋

  bool get _canUndo =>
      _winnerUid == 0 && _moves.any((m) => m[2] == _myId) && !_undoSent;

  void _askUndo() {
    if (!_canUndo) return;
    setState(() => _undoSent = true);
    unawaited(app.gameRelay(widget.chatId, 'undo_req', {}));
    _say('已经问 TA 了，等 TA 同意');
  }

  void _answerUndo(bool ok) {
    setState(() => _undoAsk = false);
    unawaited(app.gameRelay(widget.chatId, ok ? 'undo_ok' : 'undo_no', {}));
    if (ok) _applyUndo(_peerId);
  }

  /// 撤到对方最后一次落子之前：把他自己那手连同后面的一起去掉
  void _applyUndo(int uid) {
    var at = -1;
    for (var i = _moves.length - 1; i >= 0; i--) {
      if (_moves[i][2] == uid) {
        at = i;
        break;
      }
    }
    if (at < 0) return;
    final keep = [
      for (var i = 0; i < at; i++) [_moves[i][0], _moves[i][1], _moves[i][2]],
    ];
    setState(() {
      _undoAsk = false;
      _undoSent = false;
      _ghost = -1;
      _win.value = 0;
      _applyMoves(keep);
    });
    _save();
  }

  void _resetLocal() {
    if (!mounted) return;
    setState(() {
      for (var i = 0; i < _kCells; i++) {
        _cells[i] = 0;
      }
      _moves.clear();
      _winnerUid = 0;
      _winLine = const [];
      _lastIdx = -1;
      _turnUid = _starterUid;
      _ghost = -1;
      _undoAsk = false;
      _undoSent = false;
    });
    _win.value = 0;
    _save();
  }

  void _restart({bool send = true}) {
    _resetLocal();
    if (send) unawaited(app.gameRelay(widget.chatId, 'reset', {}));
  }

  Future<void> _initBgm() async {
    try {
      final p = AudioPlayer();
      _bgm = p;
      await p.setAsset('assets/sounds/gomoku_bgm.m4a');
      await p.setLoopMode(LoopMode.one);
      await p.setVolume(0.34);
      if (!_muted) unawaited(p.play());
    } catch (_) {}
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

  /// 把邀请卡发到聊天里
  Future<void> _invite() async {
    await app.sendText(
      widget.chatId,
      inviteText('gomoku', '${widget.myName} 邀请你来一局五子棋'),
    );
    if (!mounted) return;
    setState(() => _invited = true);
    Sfx.play('good');
  }

  /// 页面内的一行小字，两秒后自己消失（不弹底部横幅）
  void _say(String text) {
    if (!mounted) return;
    _sayTimer?.cancel();
    setState(() => _note = text);
    _sayTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _note = '');
    });
  }

  // ---------------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    final bg = dark
        ? const [Color(0xFF0A1017), Color(0xFF0F1822)]
        : const [Color(0xFFF3F5F7), Color(0xFFE9EDF1)];
    return Scaffold(
      backgroundColor: bg[0],
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: bg,
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (ctx, box) {
              final boardW = min(box.maxWidth - 26, box.maxHeight * 0.56);
              return Stack(
                children: [
                  Column(
                    children: [
                      _header(dark),
                      const SizedBox(height: 6),
                      _players(dark),
                      _noteLine(),
                      const Spacer(),
                      _board(dark, boardW),
                      const SizedBox(height: 16),
                      _footer(dark),
                      const Spacer(flex: 2),
                    ],
                  ),
                  if (!_started) _startPanel(dark),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 悔棋这类回执：一行很小的小字，占固定高度，不挤动棋盘
  Widget _noteLine() {
    return SizedBox(
      height: 20,
      child: Center(
        child: AnimatedOpacity(
          opacity: _note.isEmpty ? 0 : 1,
          duration: const Duration(milliseconds: 160),
          child: Text(
            _note,
            style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
          ),
        ),
      ),
    );
  }

  /// 进来先看到的那一屏：点「开始」之后底下才出现邀请
  Widget _startPanel(bool dark) {
    return Positioned.fill(
      child: ColoredBox(
        color: (dark ? const Color(0xFF070C12) : const Color(0xFFF3F5F7))
            .withValues(alpha: 0.86),
        child: Center(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 34),
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF121C26) : Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: dark ? const Color(0xFF243140) : kLightLine,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.45 : 0.1),
                  blurRadius: 26,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: const Color(0xFF8A7BEA).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: const Icon(
                    Icons.grid_3x3_rounded,
                    size: 27,
                    color: Color(0xFF8A7BEA),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '五子棋',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: Yx.fg(context),
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  '十五路棋盘，轮流出子，五子连成一线就赢${_lastHand > 0 ? '\n上一盘下到第 $_lastHand 手，接着下' : ''}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.6,
                    color: Yx.dim(context),
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    onPressed: () => setState(() => _started = true),
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      foregroundColor: const Color(0xFF16210A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    child: const Text(
                      '开始',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Text(
                  '点开始之后，下一屏可以点「邀请好友」把卡片发到聊天里',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 10.5, color: Yx.dim(context)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(bool dark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: Row(
        children: [
          _iconBtn(
            dark,
            Icons.arrow_back_ios_new_rounded,
            () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
          Text(
            '五子棋',
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: Yx.fg(context),
            ),
          ),
          const SizedBox(width: 8),
          if (_moves.isNotEmpty)
            Text(
              '第 ${_moves.length} 手',
              style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
            ),
          const Spacer(),
          IconButton(
            onPressed: _canUndo ? _askUndo : null,
            visualDensity: VisualDensity.compact,
            tooltip: '悔棋',
            icon: Icon(
              Icons.undo_rounded,
              size: 19,
              color: _canUndo
                  ? Yx.fg(context)
                  : Yx.dim(context).withValues(alpha: 0.35),
            ),
          ),
          _iconBtn(
            dark,
            _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            _toggleMute,
          ),
          _iconBtn(dark, Icons.refresh_rounded, () => _restart()),
        ],
      ),
    );
  }

  Widget _iconBtn(bool dark, IconData ic, VoidCallback onTap) {
    return IconButton(
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      icon: Icon(ic, size: 19, color: Yx.dim(context)),
    );
  }

  Widget _players(bool dark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
      child: Row(
        children: [
          Expanded(
            child: _playerCard(
              dark,
              name: widget.myName,
              avatar: '',
              myId: _myId,
              black: _iAmBlack,
              active: _isMyTurn && !_over,
              me: true,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _playerCard(
              dark,
              name: widget.peerName,
              avatar: widget.peerAvatar,
              myId: _peerId,
              black: !_iAmBlack,
              active: _turnUid == _peerId && !_over,
              me: false,
            ),
          ),
        ],
      ),
    );
  }

  Widget _playerCard(
    bool dark, {
    required String name,
    required String avatar,
    required int myId,
    required bool black,
    required bool active,
    required bool me,
  }) {
    final card = dark ? const Color(0xFF141E28) : Colors.white;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      padding: const EdgeInsets.fromLTRB(9, 8, 10, 8),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: active
              ? kBrand
              : (dark ? const Color(0xFF1E2A36) : kLightLine),
          width: active ? 1.4 : 1,
        ),
        boxShadow: active
            ? [
                BoxShadow(
                  color: kBrand.withValues(alpha: 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Row(
        children: [
          UserAvatar(name: name, id: myId, avatar: avatar, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Yx.fg(context),
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    _miniStone(black),
                    const SizedBox(width: 4),
                    Text(
                      black ? '黑子' : '白子',
                      style: TextStyle(fontSize: 10, color: Yx.dim(context)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (active)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: kBrand.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                me ? '该你' : '该他',
                style: const TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: kBrandDeep,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _miniStone(bool black) {
    return Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          center: const Alignment(-0.4, -0.5),
          radius: 0.95,
          colors: black
              ? const [Color(0xFF6B7683), Color(0xFF14181C)]
              : const [Colors.white, Color(0xFFD3DAE2)],
        ),
        border: Border.all(
          color: black ? const Color(0xFF0A0D10) : const Color(0xFFB9C2CC),
          width: 0.6,
        ),
      ),
    );
  }

  Widget _board(bool dark, double w) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final geo = _Geo(w);
          final hit = geo.hit(d.localPosition);
          if (hit != null) _tapAt(hit[0], hit[1]);
        },
        // 选中之后可以直接拖着挪，松手停在哪儿就等第二下确认
        onPanStart: (d) {
          if (_ghost >= 0) {
            _dragging = true;
            _dragTo(d.localPosition, _Geo(w));
          }
        },
        onPanUpdate: (d) {
          if (_dragging) _dragTo(d.localPosition, _Geo(w));
        },
        onPanEnd: (_) => _dragging = false,
        child: SizedBox(
          width: w,
          height: w,
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dark ? 0.55 : 0.16,
                        ),
                        blurRadius: 26,
                        offset: const Offset(0, 14),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: Listenable.merge([_drop, _win, _pulse]),
                  builder: (ctx, _) {
                    return CustomPaint(
                      painter: _BoardPainter(
                        cells: _cells,
                        myId: _myId,
                        lastIdx: _lastIdx,
                        winLine: _winLine,
                        winUid: _winnerUid,
                        dropT: _drop.value,
                        winT: _win.value,
                        pulse: _pulse?.value ?? 0,
                        geo: _Geo(w),
                        blackUid: _iAmBlack ? _myId : _peerId,
                        ghostIdx: _ghost,
                        ghostBlack: _iAmBlack,
                        dark: dark,
                      ),
                    );
                  },
                ),
              ),
              if (_winnerUid != 0) _resultBadge(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultBadge() {
    final iWin = _winnerUid == _myId;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 16,
      child: IgnorePointer(
        child: Center(
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 300),
            opacity: (_win.value * 1.6).clamp(0.0, 1.0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xF2182029),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: kBrand.withValues(alpha: 0.4)),
              ),
              child: Text(
                iWin ? '五子连珠，你赢了' : '${widget.peerName} 连成五个了',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer(bool dark) {
    // 对方在申请悔棋，先把这条处理完
    if (_undoAsk) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(
          children: [
            Text(
              '${widget.peerName} 想悔一手',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Yx.fg(context),
              ),
            ),
            const SizedBox(height: 11),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  height: 40,
                  width: 108,
                  child: FilledButton(
                    onPressed: () => _answerUndo(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: kBrand,
                      foregroundColor: const Color(0xFF16210A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    child: const Text(
                      '同意',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  height: 40,
                  width: 108,
                  child: OutlinedButton(
                    onPressed: () => _answerUndo(false),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Yx.dim(context),
                      side: BorderSide(
                        color: dark
                            ? const Color(0xFF2A3644)
                            : const Color(0xFFD8DEE6),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    child: const Text('不用了', style: TextStyle(fontSize: 13)),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final text = _over
        ? (_draw ? '棋盘满了，和棋' : (_winnerUid == _myId ? '你赢了这局' : '这局输了，再来'))
        : (_isMyTurn ? '轮到你落子' : '等 ${widget.peerName} 落子…');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (!_peerReady && !_over) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: Color(0xFF9AA6B4),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _invited ? '邀请已发到聊天，等他点开' : '对方还没进来',
                  style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
                ),
              ] else
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _isMyTurn && !_over ? kBrand : Yx.dim(context),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_over)
            SizedBox(
              width: 168,
              height: 42,
              child: FilledButton(
                onPressed: () => _restart(),
                style: FilledButton.styleFrom(
                  backgroundColor: kBrand,
                  foregroundColor: const Color(0xFF16210A),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text(
                  '再来一局',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
              ),
            )
          else if (!_peerReady)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  height: 42,
                  width: 166,
                  child: FilledButton.icon(
                    onPressed: _invite,
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                    label: Text(
                      _invited ? '再发一张邀请' : '邀请好友',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: _invited ? Colors.white : kBrand,
                      foregroundColor: _invited
                          ? Yx.fg(context)
                          : const Color(0xFF16210A),
                      side: _invited
                          ? BorderSide(
                              color: dark
                                  ? const Color(0xFF2A3644)
                                  : const Color(0xFFDCE2E8),
                            )
                          : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else if (_undoSent)
            Text(
              '悔棋申请已发出，等 TA 回应…',
              style: TextStyle(fontSize: 11.5, color: Yx.dim(context)),
            )
          else
            Text(
              _ghost >= 0 ? '再点一下确认落子 · 也可以拖动调整' : '点一下选位置，再点一下落子',
              style: TextStyle(fontSize: 11, color: Yx.dim(context)),
            ),
        ],
      ),
    );
  }
}

/// 棋盘几何：把格子坐标换算成像素
class _Geo {
  _Geo(this.size)
    : margin = size * 0.055,
      cell = (size - size * 0.055 * 2) / (_kN - 1);

  final double size;
  final double margin;
  final double cell;

  Offset at(int r, int c) => Offset(margin + c * cell, margin + r * cell);

  /// 找手指最近的那个交叉点。loose 是拖动时用的，容差放宽到半个格，
  /// 手指不用压得特别准也能落到想要的位置。
  List<int>? hit(Offset p, {bool loose = false}) {
    final c = ((p.dx - margin) / cell).round();
    final r = ((p.dy - margin) / cell).round();
    if (r < 0 || r >= _kN || c < 0 || c >= _kN) return null;
    final near = at(r, c);
    if (!loose && (near - p).distance > cell * 0.62) return null;
    return [r, c];
  }
}

/// 画棋盘、棋子和连线
class _BoardPainter extends CustomPainter {
  _BoardPainter({
    required this.cells,
    required this.myId,
    required this.lastIdx,
    required this.winLine,
    required this.winUid,
    required this.dropT,
    required this.winT,
    required this.pulse,
    required this.geo,
    required this.blackUid,
    required this.ghostIdx,
    required this.ghostBlack,
    required this.dark,
  });

  final List<int> cells;
  final int myId;
  final int lastIdx;
  final List<int> winLine;
  final int winUid;
  final double dropT;
  final double winT;
  final double pulse;
  final _Geo geo;
  final int blackUid;
  final int ghostIdx;
  final bool ghostBlack;
  final bool dark;

  /// 黑子是先手那位
  bool _isBlack(int uid) => uid == blackUid;

  @override
  void paint(Canvas canvas, Size size) {
    _wood(canvas, size);
    _grid(canvas);
    _stones(canvas);
    _ghost(canvas);
    _winLinePaint(canvas);
  }

  // ------------------------------------------------------------- 盘面

  void _wood(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(20));

    canvas.save();
    canvas.clipRRect(rr);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF3E6C9), Color(0xFFE8D5B0), Color(0xFFDCC69F)],
          stops: [0.0, 0.55, 1.0],
        ).createShader(rect),
    );

    // 木纹：几道很淡的横向弧线
    final grain = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = const Color(0xFF8A6B41).withValues(alpha: 0.038);
    for (var i = 0; i < 9; i++) {
      final y = size.height * (0.03 + i * 0.112);
      final p = Path()..moveTo(-12, y);
      p.cubicTo(
        size.width * 0.30,
        y - 9 - (i % 3) * 6,
        size.width * 0.62,
        y + 11 + (i % 4) * 5,
        size.width + 12,
        y - 6,
      );
      canvas.drawPath(p, grain);
    }

    // 四周压暗一点，像块真木板
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          radius: 0.78,
          colors: [
            Colors.transparent,
            const Color(0xFF7A5A30).withValues(alpha: 0.16),
          ],
          stops: const [0.62, 1.0],
        ).createShader(rect),
    );
    canvas.restore();

    // 盘边高光
    canvas.drawRRect(
      rr.deflate(0.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.45),
    );
  }

  void _grid(Canvas canvas) {
    final line = Paint()
      ..color = const Color(0xFF6B5333).withValues(alpha: 0.5)
      ..strokeWidth = 1.0;
    final edge = Paint()
      ..color = const Color(0xFF5E482B).withValues(alpha: 0.72)
      ..strokeWidth = 1.6;

    final a = geo.at(0, 0);
    final b = geo.at(_kN - 1, _kN - 1);
    for (var i = 0; i < _kN; i++) {
      final p = i == 0 || i == _kN - 1;
      canvas.drawLine(
        Offset(a.dx, geo.at(i, 0).dy),
        Offset(b.dx, geo.at(i, 0).dy),
        p ? edge : line,
      );
      canvas.drawLine(
        Offset(geo.at(0, i).dx, a.dy),
        Offset(geo.at(0, i).dx, b.dy),
        p ? edge : line,
      );
    }

    // 五个星位
    final star = Paint()
      ..color = const Color(0xFF5E482B).withValues(alpha: 0.8);
    for (final p in const [
      [3, 3],
      [3, 11],
      [11, 3],
      [11, 11],
      [7, 7],
    ]) {
      canvas.drawCircle(geo.at(p[0], p[1]), geo.cell * 0.09, star);
    }
  }

  // ------------------------------------------------------------- 棋子

  void _stones(Canvas canvas) {
    final r = geo.cell * 0.45;
    for (var i = 0; i < _kCells; i++) {
      final uid = cells[i];
      if (uid == 0) continue;
      final row = i ~/ _kN, col = i % _kN;
      final c = geo.at(row, col);
      var scale = 1.0;
      if (i == lastIdx && dropT < 1) {
        // 刚落下的那颗：稍微大一点砸下来
        final t = Curves.easeOutBack.transform(dropT.clamp(0.0, 1.0));
        scale = 1.0 + (1 - t) * 0.34;
      }
      _stone(canvas, c, r * scale, _isBlack(uid), i == lastIdx, i);
    }
  }

  void _stone(
    Canvas canvas,
    Offset c,
    double r,
    bool black,
    bool isLast,
    int idx,
  ) {
    // 落在盘面上的影子
    canvas.drawCircle(
      Offset(c.dx + r * 0.16, c.dy + r * 0.24),
      r * 0.98,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.34),
    );

    final rect = Rect.fromCircle(center: c, radius: r);
    if (black) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = const RadialGradient(
            center: Alignment(-0.38, -0.45),
            radius: 1.05,
            colors: [Color(0xFF6E7A88), Color(0xFF2B333C), Color(0xFF10151B)],
            stops: [0.0, 0.45, 1.0],
          ).createShader(rect),
      );
    } else {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = const RadialGradient(
            center: Alignment(-0.36, -0.44),
            radius: 1.02,
            colors: [Color(0xFFFFFFFF), Color(0xFFF3F1EA), Color(0xFFC9CFD8)],
            stops: [0.0, 0.55, 1.0],
          ).createShader(rect),
      );
      canvas.drawCircle(
        c,
        r * 0.99,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..color = const Color(0xFFAFB8C2).withValues(alpha: 0.7),
      );
    }

    // 高光：一小块椭圆，位置固定左上
    canvas.save();
    canvas.translate(c.dx - r * 0.34, c.dy - r * 0.40);
    canvas.rotate(-0.5);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: r * 0.62, height: r * 0.40),
      Paint()
        ..color = Colors.white.withValues(alpha: black ? 0.42 : 0.85)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.12),
    );
    canvas.restore();

    // 最后一手：一圈呼吸的荧光绿
    if (isLast && winLine.isEmpty) {
      canvas.drawCircle(
        c,
        r * (1.16 + pulse * 0.10),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 0.16
          ..color = kBrand.withValues(alpha: 0.42 + pulse * 0.34),
      );
    }
  }

  /// 预览的那颗：半透明 + 一圈虚线感的描边，提醒还没落下去
  void _ghost(Canvas canvas) {
    if (ghostIdx < 0 || ghostIdx >= _kCells || cells[ghostIdx] != 0) return;
    final c = geo.at(ghostIdx ~/ _kN, ghostIdx % _kN);
    final r = geo.cell * 0.45;
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.36, -0.44),
          radius: 1.02,
          colors: ghostBlack
              ? [
                  const Color(0xFF2A323A).withValues(alpha: 0.55),
                  const Color(0xFF0C1014).withValues(alpha: 0.42),
                ]
              : [
                  Colors.white.withValues(alpha: 0.85),
                  const Color(0xFFD8DEE6).withValues(alpha: 0.55),
                ],
        ).createShader(rect),
    );
    canvas.drawCircle(
      c,
      r + 3,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = kBrand.withValues(alpha: 0.75),
    );
  }

  // ------------------------------------------------------------- 连线

  void _winLinePaint(Canvas canvas) {
    if (winLine.length < 5 || winT <= 0) return;
    final a = geo.at(winLine.first ~/ _kN, winLine.first % _kN);
    final b = geo.at(winLine.last ~/ _kN, winLine.last % _kN);
    final t = Curves.easeOutCubic.transform(winT.clamp(0.0, 1.0));
    final end = Offset.lerp(a, b, t)!;

    final glow = Paint()
      ..color = kBrand.withValues(alpha: 0.5)
      ..strokeWidth = geo.cell * 0.34
      ..strokeCap = StrokeCap.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9);
    canvas.drawLine(a, end, glow);
    canvas.drawLine(
      a,
      end,
      Paint()
        ..color = const Color(0xFFDCF98A)
        ..strokeWidth = geo.cell * 0.13
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _BoardPainter o) => true;
}
