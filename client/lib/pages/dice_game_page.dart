import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';

/// 双人「掷骰子大冒险」：情侣蛇形棋盘。
///
/// 30 格，轮流掷 1–6 走格；踩到前进/后退/回起点/陷阱/指令格会触发对应事件。
/// 对局不落库，动作通过现有的 gameRelay 长连接同步给对方，进页面先握手 ready。
class DiceGamePage extends StatefulWidget {
  const DiceGamePage({
    super.key,
    required this.app,
    required this.chatId,
    required this.peerId,
    required this.myName,
    required this.peerName,
  });

  final AppState app;
  final int chatId;
  final int peerId;
  final String myName;
  final String peerName;

  @override
  State<DiceGamePage> createState() => _DiceGamePageState();
}

enum _TileKind { start, end, none, forward, back, restart, trap, task }

class _Tile {
  const _Tile(
    this.kind, {
    this.delta = 0,
    this.label = '',
    this.emoji = '',
    this.task = '',
  });

  final _TileKind kind;
  final int delta;
  final String label;
  final String emoji;
  final String task;
}

const int _kEnd = 29;
const int _kCols = 6;
const int _kRows = 5;

const List<_Tile> _kTiles = [
  _Tile(_TileKind.start, label: '起点', emoji: '🚩'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.forward, delta: 2, label: '前进+2', emoji: '🚀'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '让对方叫你一声老公'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.back, delta: 2, label: '后退-2', emoji: '💧'),
  _Tile(_TileKind.trap, label: '陷阱', emoji: '🪤'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.forward, delta: 3, label: '前进+3', emoji: '🚀'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '让对方叫你一声老婆'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.none),
  _Tile(_TileKind.restart, label: '回起点', emoji: '🕳️'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '亲对方一下'),
  _Tile(_TileKind.back, delta: 3, label: '后退-3', emoji: '💧'),
  _Tile(_TileKind.trap, label: '陷阱', emoji: '🪤'),
  _Tile(_TileKind.forward, delta: 2, label: '前进+2', emoji: '🚀'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '夸对方三句'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.back, delta: 2, label: '后退-2', emoji: '💧'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '说一句情话'),
  _Tile(_TileKind.trap, label: '陷阱', emoji: '🪤'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.forward, delta: 2, label: '前进+2', emoji: '🚀'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '给对方发一个爱心'),
  _Tile(_TileKind.none),
  _Tile(_TileKind.back, delta: 2, label: '后退-2', emoji: '💧'),
  _Tile(_TileKind.task, label: '指令', emoji: '💌', task: '下次见面给对方一个拥抱'),
  _Tile(_TileKind.end, label: '终点', emoji: '🏆'),
];

class _DiceGamePageState extends State<DiceGamePage> {
  final Random _rnd = Random();

  int _myPos = 0;
  int _peerPos = 0;
  int _turnUid = 0;
  int _dice = 0;

  bool _peerReady = false;
  bool _readyReplied = false;
  bool _busy = false;
  bool _rolling = false;
  bool _over = false;
  bool _iWon = false;
  bool _muted = false;

  final Map<int, bool> _skip = {};

  _Tile? _eventTile;
  int _eventUid = 0;
  String _eventText = '';
  String _banner = '';
  Timer? _bannerTimer;
  Timer? _diceTimer;

  AudioPlayer? _bgm;
  bool _disposed = false;

  AppState get app => widget.app;
  int get _myId => app.me?.id ?? 0;
  int get _peerId => widget.peerId;
  bool get _isMyTurn => _turnUid == _myId;
  int get _starterUid => (_peerId > 0 && _peerId < _myId) ? _peerId : _myId;
  int get _myPosNow => _myPos;
  int get _peerPosNow => _peerPos;

  @override
  void initState() {
    super.initState();
    _turnUid = _starterUid;
    app.onGameEvent = _onEvent;
    Sfx.warm();
    _initBgm();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(app.gameRelay(widget.chatId, 'ready', {}));
    });
  }

  @override
  void dispose() {
    _disposed = true;
    app.onGameEvent = null;
    _bannerTimer?.cancel();
    _diceTimer?.cancel();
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
      await p.setVolume(0.38);
      if (!_muted && !_disposed) {
        unawaited(p.play());
      }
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
      case 'roll':
        _onRemoteRoll(p);
        break;
      case 'reset':
        _resetLocal();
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
    // 对方后进来/重进了：把对局拉回起点，保证两边棋盘一致
    if (_myPos != 0 || _peerPos != 0 || _over) {
      _restart(send: true);
    }
  }

  void _onRemoteRoll(Map<String, dynamic> p) {
    if (_over) return;
    final uid = (p['uid'] as num?)?.toInt() ?? 0;
    if (uid != _peerId) return;
    if (_busy || _rolling) return;
    setState(() {
      _busy = true;
      _rolling = false;
    });
    Sfx.play('dice');
    unawaited(_playTurn(p));
  }

  void _setPos(int uid, int pos) {
    if (!mounted) return;
    setState(() {
      if (uid == _myId) {
        _myPos = pos;
      } else {
        _peerPos = pos;
      }
    });
  }

  // ---------------------------------------------------------------- 回合

  Future<void> _roll() async {
    if (_busy || _over || !_peerReady || !_isMyTurn) return;
    setState(() {
      _busy = true;
      _rolling = true;
      _eventTile = null;
      _eventText = '';
      _diceTimer?.cancel();
    });
    Sfx.play('dice');

    // 骰子滚一会儿再停
    _diceTimer = Timer.periodic(const Duration(milliseconds: 65), (_) {
      if (!mounted) return;
      setState(() => _dice = 1 + _rnd.nextInt(6));
    });
    await Future.delayed(const Duration(milliseconds: 620));
    _diceTimer?.cancel();
    if (_disposed || !mounted) return;

    final v = 1 + _rnd.nextInt(6);
    final payload = _buildPayload(v);
    setState(() => _dice = v);
    unawaited(app.gameRelay(widget.chatId, 'roll', payload));
    await _playTurn(payload);
  }

  Map<String, dynamic> _buildPayload(int v) {
    final uid = _turnUid;
    final from = uid == _myId ? _myPos : _peerPos;
    final raw = from + v;
    final base = min(_kEnd, raw);
    int to = base;
    String type = 'none';
    int delta = 0;
    String text = '';
    bool skip = false;

    if (base >= _kEnd) {
      to = _kEnd;
    } else {
      final t = _kTiles[base];
      switch (t.kind) {
        case _TileKind.forward:
          type = 'forward';
          delta = t.delta;
          to = min(_kEnd, base + t.delta);
          break;
        case _TileKind.back:
          type = 'back';
          delta = t.delta;
          to = max(0, base - t.delta);
          break;
        case _TileKind.restart:
          type = 'restart';
          to = 0;
          break;
        case _TileKind.trap:
          type = 'trap';
          skip = true;
          break;
        case _TileKind.task:
          type = 'task';
          text = t.task;
          break;
        default:
          type = 'none';
          break;
      }
    }

    return {
      'uid': uid,
      'v': v,
      'from': from,
      'to': to,
      'land': base,
      'type': type,
      'delta': delta,
      'text': text,
      'skip': skip,
    };
  }

  Future<void> _playTurn(Map<String, dynamic> p) async {
    final uid = (p['uid'] as num?)?.toInt() ?? 0;
    final v = (p['v'] as num?)?.toInt() ?? 1;
    final from = (p['from'] as num?)?.toInt() ?? 0;
    final to = (p['to'] as num?)?.toInt() ?? 0;
    final land = (p['land'] as num?)?.toInt() ?? to;
    final type = p['type'] as String? ?? 'none';
    final text = p['text'] as String? ?? '';
    final skip = p['skip'] == true;

    if (!mounted) return;
    setState(() {
      _dice = v;
      _rolling = false;
      _eventTile = null;
      _eventText = '';
    });
    await Future.delayed(const Duration(milliseconds: 320));
    if (_disposed || !mounted) return;

    _setPos(uid, from);

    if (type == 'restart') {
      await Future.delayed(const Duration(milliseconds: 260));
      if (_disposed || !mounted) return;
      Sfx.play('restart');
      // 掉回起点的小动画：先弹一下再归零
      _setPos(uid, from);
      await Future.delayed(const Duration(milliseconds: 220));
      if (_disposed || !mounted) return;
      _setPos(uid, 0);
      await Future.delayed(const Duration(milliseconds: 260));
    } else {
      final dir = to > from ? 1 : (to < from ? -1 : 0);
      var cur = from;
      while (cur != to) {
        cur += dir;
        _setPos(uid, cur);
        Sfx.play('step');
        await Future.delayed(const Duration(milliseconds: 175));
        if (_disposed || !mounted) return;
      }
      await Future.delayed(const Duration(milliseconds: 200));
    }
    if (_disposed || !mounted) return;

    // 触发落点事件（只触发一次，不连锁）
    if (type != 'none') {
      final t = _kTiles[land.clamp(0, _kEnd)];
      if (t.kind == _TileKind.forward ||
          t.kind == _TileKind.back ||
          t.kind == _TileKind.restart ||
          t.kind == _TileKind.trap ||
          t.kind == _TileKind.task) {
        setState(() {
          _eventTile = t;
          _eventUid = uid;
          _eventText = text;
        });
        switch (type) {
          case 'forward':
            Sfx.play('good');
            break;
          case 'back':
            Sfx.play('bad');
            break;
          case 'restart':
            Sfx.play('restart');
            break;
          case 'trap':
            Sfx.play('trap');
            break;
          case 'task':
            Sfx.play('task');
            break;
        }
        await Future.delayed(const Duration(milliseconds: 420));
        if (_disposed || !mounted) return;
      }
    }

    if (skip) {
      _skip[uid] = true;
    }

    // 到终点：赢了
    if (to >= _kEnd) {
      if (!mounted) return;
      setState(() {
        _over = true;
        _iWon = uid == _myId;
        _busy = false;
        _rolling = false;
      });
      Sfx.play('win');
      return;
    }

    await _finishTurn(uid);
  }

  Future<void> _finishTurn(int mover) async {
    int next = mover == _myId ? _peerId : _myId;
    if (_skip[next] == true) {
      _skip[next] = false;
      if (!mounted) return;
      final who = next == _myId ? '你' : '对方';
      _showBanner('$who 掉进陷阱，暂停一回合');
      Sfx.play('bad');
      await Future.delayed(const Duration(milliseconds: 1500));
      if (_disposed || !mounted) return;
      setState(() {
        _turnUid = mover;
        _busy = false;
      });
    } else {
      if (!mounted) return;
      setState(() {
        _turnUid = next;
        _busy = false;
      });
    }
  }

  void _showBanner(String text) {
    _bannerTimer?.cancel();
    if (mounted) setState(() => _banner = text);
    _bannerTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _banner = '');
    });
  }

  void _restart({bool send = true}) {
    if (send) {
      unawaited(app.gameRelay(widget.chatId, 'reset', {}));
    }
    _resetLocal();
  }

  void _resetLocal() {
    if (!mounted) return;
    _bannerTimer?.cancel();
    setState(() {
      _myPos = 0;
      _peerPos = 0;
      _skip.clear();
      _over = false;
      _iWon = false;
      _busy = false;
      _rolling = false;
      _dice = 0;
      _eventTile = null;
      _eventText = '';
      _banner = '';
      _turnUid = _starterUid;
    });
  }

  // ---------------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0A111A) : kLightBg,
      appBar: AppBar(
        backgroundColor: dark ? const Color(0xFF0A111A) : kLightBg,
        title: const Text('掷骰子大冒险'),
        actions: [
          IconButton(
            onPressed: () => _showRules(dark),
            tooltip: '规则',
            icon: Icon(Icons.info_outline_rounded, color: Yx.dim(context)),
          ),
          IconButton(
            onPressed: _toggleMute,
            tooltip: _muted ? '打开声音' : '静音',
            icon: Icon(
              _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Yx.dim(context),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                  child: _playersRow(dark),
                ),
                Expanded(child: _board(dark)),
                if (_banner.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: _bannerBox(dark),
                  ),
                if (_eventTile != null) _eventCard(dark),
                _controls(dark),
              ],
            ),
            if (_over) _winOverlay(dark),
          ],
        ),
      ),
    );
  }

  Widget _playersRow(bool dark) {
    final myActive = !_over && _isMyTurn && !_busy;
    final peerActive = !_over && !_isMyTurn && !_busy;
    return Row(
      children: [
        Expanded(
          child: _playerCard(
            dark,
            name: widget.myName,
            pos: _myPosNow,
            isMe: true,
            active: myActive,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _playerCard(
            dark,
            name: widget.peerName,
            pos: _peerPosNow,
            isMe: false,
            active: peerActive,
          ),
        ),
      ],
    );
  }

  Widget _playerCard(
    bool dark, {
    required String name,
    required int pos,
    required bool isMe,
    required bool active,
  }) {
    final accent = isMe ? kBrand : const Color(0xFF6BB8FF);
    final textColor = isMe ? const Color(0xFF0E1621) : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: Yx.card(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active ? accent : Yx.line(context),
          width: active ? 1.6 : 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            child: Text(
              isMe ? '我' : 'TA',
              style: TextStyle(
                fontSize: isMe ? 12 : 10,
                fontWeight: FontWeight.w700,
                color: textColor,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Yx.fg(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  pos == 0 ? '在起点' : '第 $pos 格',
                  style: TextStyle(fontSize: 11, color: Yx.dim(context)),
                ),
              ],
            ),
          ),
          if (active)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '该你了',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                  color: isMe && !dark ? kBrandDeep : accent,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _board(bool dark) {
    return LayoutBuilder(
      builder: (ctx, c) {
        const gap = 5.0;
        final maxW = c.maxWidth - 24;
        final maxH = c.maxHeight - 8;
        final cellW = (maxW - gap * (_kCols - 1)) / _kCols;
        final cellH = (maxH - gap * (_kRows - 1)) / _kRows;
        final cell = max(30.0, min(cellW, cellH));
        final boardW = cell * _kCols + gap * (_kCols - 1);
        final boardH = cell * _kRows + gap * (_kRows - 1);
        return Center(
          child: SizedBox(
            width: boardW,
            height: boardH,
            child: Column(
              children: [
                for (var row = 0; row < _kRows; row++) ...[
                  if (row > 0) SizedBox(height: gap),
                  SizedBox(
                    height: cell,
                    child: Row(
                      children: [
                        for (var i = 0; i < _kCols; i++) ...[
                          if (i > 0) const SizedBox(width: gap),
                          _cell(
                            dark,
                            row.isEven
                                ? row * _kCols + i
                                : row * _kCols + (_kCols - 1 - i),
                            cell,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _cell(bool dark, int idx, double size) {
    final tile = _kTiles[idx];
    final color = _kindColor(tile.kind);
    final solid = tile.kind == _TileKind.start || tile.kind == _TileKind.end;

    Color bg;
    Color fg;
    if (solid) {
      bg = color.withValues(alpha: dark ? 0.85 : 0.9);
      fg = const Color(0xFF0E1621);
    } else if (tile.kind == _TileKind.none) {
      bg = dark ? const Color(0xFF131E2B) : kLightCard;
      fg = Yx.dim(context);
    } else {
      bg = color.withValues(alpha: dark ? 0.24 : 0.18);
      fg = dark
          ? Color.lerp(color, Colors.white, 0.45)!
          : Color.lerp(color, Colors.black, 0.35)!;
    }

    final showMe = _myPosNow == idx;
    final showPeer = _peerPosNow == idx;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: tile.kind == _TileKind.none
              ? Yx.line(context)
              : color.withValues(alpha: dark ? 0.55 : 0.45),
          width: 1,
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            left: 4,
            top: 2,
            child: Text(
              '${idx == 0 ? '起' : idx}',
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w600,
                color: fg.withValues(alpha: 0.75),
              ),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tile.emoji.isNotEmpty)
                  Text(tile.emoji, style: TextStyle(fontSize: size * 0.24)),
                if (tile.label.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        tile.label,
                        style: TextStyle(
                          fontSize: 8.5,
                          height: 1.1,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (showMe || showPeer)
            Positioned(
              left: 1,
              right: 1,
              bottom: 2,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (showMe) _token(isMe: true, small: showMe && showPeer),
                  if (showMe && showPeer) const SizedBox(width: 2),
                  if (showPeer) _token(isMe: false, small: showMe && showPeer),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _token({required bool isMe, required bool small}) {
    final d = small ? 13.0 : 17.0;
    final color = isMe ? kBrand : const Color(0xFF6BB8FF);
    return Container(
      width: d,
      height: d,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFF0E1621), width: 1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 2,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Text(
        isMe ? '我' : 'TA',
        style: TextStyle(
          fontSize: small ? 6.5 : 8,
          height: 1,
          fontWeight: FontWeight.w800,
          color: isMe ? const Color(0xFF0E1621) : Colors.white,
        ),
      ),
    );
  }

  Color _kindColor(_TileKind kind) {
    switch (kind) {
      case _TileKind.start:
        return kBrand;
      case _TileKind.end:
        return const Color(0xFFF2C14E);
      case _TileKind.forward:
        return const Color(0xFF56C596);
      case _TileKind.back:
        return const Color(0xFFF0A45B);
      case _TileKind.restart:
        return const Color(0xFFA98BF0);
      case _TileKind.trap:
        return const Color(0xFFE06969);
      case _TileKind.task:
        return const Color(0xFFF48FB1);
      case _TileKind.none:
        return Colors.grey;
    }
  }

  Widget _bannerBox(bool dark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1D2A38) : kLightChip,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        _banner,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: Yx.fg(context),
        ),
      ),
    );
  }

  Widget _eventCard(bool dark) {
    final tile = _eventTile!;
    final mine = _eventUid == _myId;
    final color = _kindColor(tile.kind);
    String title = '';
    String desc = '';
    String icon = tile.emoji;
    switch (tile.kind) {
      case _TileKind.forward:
        title = mine ? '好运！' : '对方踩到了顺风车';
        desc = mine ? '前进 ${tile.delta} 步' : '前进 ${tile.delta} 步';
        break;
      case _TileKind.back:
        title = mine ? '哎呀…' : '对方踩到水坑';
        desc = '后退 ${tile.delta} 步';
        break;
      case _TileKind.restart:
        title = mine ? '大坑！' : '对方掉进大坑';
        desc = '回到起点，从头再来';
        break;
      case _TileKind.trap:
        title = mine ? '掉进陷阱' : '对方掉进陷阱';
        desc = '下一回合暂停一次';
        break;
      case _TileKind.task:
        title = mine ? '互动任务（你来完成）' : '互动任务（让TA完成）';
        desc = _eventText.isNotEmpty ? _eventText : tile.task;
        icon = '💌';
        break;
      default:
        title = '';
        desc = '';
        break;
    }
    final fg = dark
        ? Color.lerp(color, Colors.white, 0.55)!
        : Color.lerp(color, Colors.black, 0.35)!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: dark ? 0.22 : 0.14),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(
          children: [
            Text(icon, style: const TextStyle(fontSize: 24)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Yx.fg(context),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: () => setState(() {
                _eventTile = null;
                _eventText = '';
              }),
              icon: Icon(Icons.close_rounded, size: 18, color: Yx.dim(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls(bool dark) {
    final canRoll = _peerReady && _isMyTurn && !_busy && !_over;
    String label;
    if (!_peerReady) {
      label = '等对方进入游戏…';
    } else if (_over) {
      label = '本局结束';
    } else if (_rolling) {
      label = '掷骰中…';
    } else if (_busy) {
      label = _isMyTurn ? '行动中…' : '等对方掷骰子…';
    } else if (_isMyTurn) {
      label = '掷骰子';
    } else {
      label = '等对方掷…';
    }

    String hint;
    if (!_peerReady) {
      hint = '让对方也点进这个游戏，两边连上就能开局';
    } else if (_over) {
      hint = _iWon ? '你赢了！' : '对方先到终点了';
    } else if (_isMyTurn && !_busy) {
      hint = '轮到你了，掷骰子吧';
    } else {
      hint = '等对方掷骰子…';
    }

    final btnColor = canRoll
        ? kBrand
        : (dark ? const Color(0xFF223041) : kLightChip);
    final btnFg = canRoll ? const Color(0xFF0E1621) : Yx.dim(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        children: [
          Text(hint, style: TextStyle(fontSize: 12, color: Yx.dim(context))),
          const SizedBox(height: 8),
          Row(
            children: [
              _DiceBox(value: _dice, dark: dark, rolling: _rolling),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 54,
                  child: FilledButton(
                    onPressed: canRoll ? _roll : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: btnColor,
                      disabledBackgroundColor: btnColor,
                      foregroundColor: btnFg,
                      disabledForegroundColor: btnFg,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _winOverlay(bool dark) {
    return Positioned.fill(
      child: Container(
        color: const Color(0xAA000000),
        alignment: Alignment.center,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 32),
          padding: const EdgeInsets.fromLTRB(22, 26, 22, 20),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF16222F) : kLightCard,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: const Color(0xFFF2C14E).withValues(alpha: 0.55),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_iWon ? '🏆' : '💫', style: const TextStyle(fontSize: 46)),
              const SizedBox(height: 10),
              Text(
                _iWon ? '你赢了！' : '对方赢了',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: Yx.fg(context),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _iWon
                    ? '先到终点，接受 ${widget.peerName} 的夸奖吧'
                    : '${widget.peerName} 先到了终点，下一局赢回来',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Yx.dim(context)),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: () => _restart(send: true),
                  style: FilledButton.styleFrom(
                    backgroundColor: kBrand,
                    foregroundColor: const Color(0xFF0E1621),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text(
                    '再来一局',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showRules(bool dark) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: dark ? const Color(0xFF16222F) : kLightCard,
        title: Text('怎么玩', style: TextStyle(color: Yx.fg(context))),
        content: SingleChildScrollView(
          child: Text(
            '1. 两个人轮流掷骰子（1–6），棋子按点数往前走。\n'
            '2. 先到第 29 格终点的人赢。\n'
            '3. 踩到特殊格子立即触发：\n'
            '   🚀 前进格：额外前进 2–3 步\n'
            '   💧 后退格：后退 2–3 步\n'
            '   🕳️ 回起点：从头再来\n'
            '   🪤 陷阱：下一回合暂停一次\n'
            '   💌 指令格：弹出情侣互动任务，不用移动\n'
            '4. 中途退出会结束本局，再进来重新开始。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.6,
              color: Yx.fg(context),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}

/// 骰子面：圆点画出来，没掷时显示一个淡淡的问号
class _DiceBox extends StatelessWidget {
  const _DiceBox({
    required this.value,
    required this.dark,
    required this.rolling,
  });

  final int value;
  final bool dark;
  final bool rolling;

  @override
  Widget build(BuildContext context) {
    final bg = dark ? const Color(0xFF16222F) : kLightCard;
    final fg = dark ? const Color(0xFFE9EEF4) : const Color(0xFF0E1621);
    final border = rolling ? kBrand : Yx.line(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 62,
      height: 62,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border, width: rolling ? 2 : 1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: value <= 0
          ? Center(child: Text('🎲', style: TextStyle(fontSize: 28)))
          : Padding(
              padding: const EdgeInsets.all(11),
              child: CustomPaint(
                painter: _DicePips(value: value, color: fg),
              ),
            ),
    );
  }
}

class _DicePips extends CustomPainter {
  _DicePips({required this.value, required this.color});

  final int value;
  final Color color;

  static const Map<int, List<int>> _pips = {
    1: [4],
    2: [0, 8],
    3: [0, 4, 8],
    4: [0, 2, 6, 8],
    5: [0, 2, 4, 6, 8],
    6: [0, 2, 3, 5, 6, 8],
  };

  @override
  void paint(Canvas canvas, Size size) {
    final list = _pips[value] ?? _pips[1]!;
    final cellW = size.width / 3;
    final cellH = size.height / 3;
    final r = min(cellW, cellH) * 0.22;
    final paint = Paint()..color = color;
    for (final p in list) {
      final row = p ~/ 3;
      final col = p % 3;
      canvas.drawCircle(
        Offset(cellW * (col + 0.5), cellH * (row + 0.5)),
        r,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DicePips old) =>
      old.value != value || old.color != color;
}
