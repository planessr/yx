import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../core/theme.dart';
import '../widgets/yx_toast.dart';
import '../widgets/game_invite.dart';
import '../widgets/user_avatar.dart';

/// 双人「掷骰子大冒险」：一局 30 格的礼盒棋盘。
///
/// 每局开局随机铺礼盒：前进、后退、回起点、陷阱、互动任务。
/// 走到哪一格，那只礼盒就晃一下，然后开盒、出内容。
class DiceGamePage extends StatefulWidget {
  const DiceGamePage({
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
  State<DiceGamePage> createState() => _DiceGamePageState();
}

/// 格子类型
class _T {
  static const none = 0;
  static const forward = 1;
  static const back = 2;
  static const restart = 3;
  static const trap = 4;
  static const task = 5;
  static const end = 8;
  static const start = 9;
}

const int _kEnd = 29;

/// 互动任务池：每次踩到任务格随机抽一条
const List<String> _kTasks = [
  '让对方叫你一声老公',
  '让对方叫你一声老婆',
  '亲对方一下',
  '夸对方三句，要具体',
  '说一句情话，不许重复上次的',
  '给对方发一个爱心表情',
  '下次见面给对方一个拥抱',
  '给对方唱一句歌',
  '把手机壁纸换成对方的照片',
  '讲一件今天最想和对方说的事',
  '让对方点一份想吃的，你请',
  '互相说一句「我喜欢你哪里」',
  '给对方揉肩 60 秒',
  '发一张此刻的自拍',
  '在聊天里发一句语音「想你了」',
  '十指相扣保持一分钟',
];

class _DiceGamePageState extends State<DiceGamePage>
    with SingleTickerProviderStateMixin {
  final Random _rnd = Random();

  /// 本局棋盘：30 个格子类型，开局随机
  List<int> _layout = const [];

  int _myPos = 0;
  int _peerPos = 0;
  int _turnUid = 0;
  int _dice = 0;

  bool _peerReady = false;
  bool _readyReplied = false;
  bool _busy = false;
  bool _invited = false;
  bool _rolling = false;
  bool _over = false;
  bool _iWon = false;
  bool _muted = false;

  final Map<int, bool> _skip = {};

  /// 正在晃的那只礼盒
  int _shakeIdx = -1;

  int _eventType = 0;
  int _eventDelta = 0;
  int _eventUid = 0;
  String _eventText = '';
  bool _eventOpen = false;

  String _banner = '';
  Timer? _bannerTimer;
  Timer? _diceTimer;

  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  );

  AudioPlayer? _bgm;
  bool _disposed = false;

  AppState get app => widget.app;
  int get _myId => app.me?.id ?? 0;
  int get _peerId => widget.peerId;
  bool get _isMyTurn => _turnUid == _myId;
  bool get _isStarter => _starterUid == _myId;
  int get _starterUid => (_peerId > 0 && _peerId < _myId) ? _peerId : _myId;

  @override
  void initState() {
    super.initState();
    _layout = _genLayout();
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
    _shake.dispose();
    try {
      _bgm?.dispose();
    } catch (_) {}
    Sfx.mute(false);
    super.dispose();
  }

  /// 往聊天里发一张邀请卡，对方点开就进这一局
  Future<void> _invitePeer() async {
    await app.sendText(
      widget.chatId,
      inviteText('dice', '${widget.myName} 邀请你来一局掷骰子大冒险'),
    );
    if (!mounted) return;
    setState(() => _invited = true);
    yxToast(context, '邀请已发到聊天，等对方点开');
  }

  Future<void> _initBgm() async {
    try {
      final p = AudioPlayer();
      _bgm = p;
      await p.setAsset('assets/sounds/dice_bgm.m4a');
      await p.setLoopMode(LoopMode.one);
      await p.setVolume(0.36);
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

  // ---------------------------------------------------------------- 棋盘生成

  /// 每局随机铺一遍礼盒：起点终点固定，其余随机撒
  List<int> _genLayout() {
    final types = List<int>.filled(30, _T.none);
    types[0] = _T.start;
    types[_kEnd] = _T.end;
    final slots = [for (var i = 1; i < _kEnd; i++) i]..shuffle(_rnd);
    var k = 0;
    int take() => slots[k++];
    for (var i = 0; i < 6; i++) {
      types[take()] = _T.task;
    }
    for (var i = 0; i < 3; i++) {
      types[take()] = _T.forward;
    }
    for (var i = 0; i < 3; i++) {
      types[take()] = _T.back;
    }
    for (var i = 0; i < 2; i++) {
      types[take()] = _T.trap;
    }
    types[take()] = _T.restart;
    return types;
  }

  int _typeAt(int idx) {
    if (idx < 0 || idx >= _layout.length) return _T.none;
    return _layout[idx];
  }

  /// 前进/后退的步数：2 或 3，按格子固定，两边一致
  int _deltaAt(int idx) => 2 + (idx % 2);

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
      case 'layout':
        _adoptLayout(p);
        break;
      case 'roll':
        _onRemoteRoll(p);
        break;
      case 'reset':
        _adoptLayout(p);
        _resetLocal();
        break;
    }
  }

  void _adoptLayout(Map<String, dynamic> p) {
    final raw = p['tiles'];
    if (raw is! List || raw.length != 30) return;
    final next = [for (final e in raw) (e as num).toInt()];
    if (!mounted) return;
    setState(() => _layout = next);
  }

  void _onPeerReady() {
    if (!mounted) return;
    setState(() => _peerReady = true);
    if (!_readyReplied) {
      _readyReplied = true;
      unawaited(app.gameRelay(widget.chatId, 'ready', {}));
    }
    // 发起方把这一局的棋盘推给对方，保证两边礼盒位置一样
    if (_isStarter) {
      unawaited(app.gameRelay(widget.chatId, 'layout', {'tiles': _layout}));
    }
    if (_over) _restart(send: true);
  }

  void _onRemoteRoll(Map<String, dynamic> p) {
    if (_over || _busy || _rolling) return;
    _adoptLayout(p);
    final uid = (p['uid'] as num?)?.toInt() ?? 0;
    if (uid != _peerId) return;
    setState(() => _busy = true);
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
      _eventType = 0;
      _eventText = '';
      _eventOpen = false;
      _diceTimer?.cancel();
    });
    Sfx.play('dice');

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
    int type = _T.none;
    int delta = 0;
    String text = '';
    bool skip = false;

    if (base >= _kEnd) {
      to = _kEnd;
    } else {
      final t = _typeAt(base);
      switch (t) {
        case _T.forward:
          type = _T.forward;
          delta = _deltaAt(base);
          to = min(_kEnd, base + delta);
          break;
        case _T.back:
          type = _T.back;
          delta = _deltaAt(base);
          to = max(0, base - delta);
          break;
        case _T.restart:
          type = _T.restart;
          to = 0;
          break;
        case _T.trap:
          type = _T.trap;
          skip = true;
          break;
        case _T.task:
          type = _T.task;
          text = _kTasks[_rnd.nextInt(_kTasks.length)];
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
      'tiles': _layout,
    };
  }

  Future<void> _playTurn(Map<String, dynamic> p) async {
    final uid = (p['uid'] as num?)?.toInt() ?? 0;
    final v = (p['v'] as num?)?.toInt() ?? 1;
    final from = (p['from'] as num?)?.toInt() ?? 0;
    final to = (p['to'] as num?)?.toInt() ?? 0;
    final type = (p['type'] as num?)?.toInt() ?? _T.none;
    final delta = (p['delta'] as num?)?.toInt() ?? 0;
    final text = p['text'] as String? ?? '';
    final skip = p['skip'] == true;

    if (!mounted) return;
    setState(() {
      _dice = v;
      _rolling = false;
      _eventType = 0;
      _eventText = '';
      _eventOpen = false;
    });
    await Future.delayed(const Duration(milliseconds: 300));
    if (_disposed || !mounted) return;

    _setPos(uid, from);

    if (type == _T.restart) {
      _shakeBox(from);
      await Future.delayed(const Duration(milliseconds: 620));
      if (_disposed || !mounted) return;
      Sfx.play('restart');
      var cur = from;
      while (cur > 0) {
        cur = max(0, cur - 2);
        _setPos(uid, cur);
        await Future.delayed(const Duration(milliseconds: 85));
        if (_disposed || !mounted) return;
      }
      _setPos(uid, 0);
      await Future.delayed(const Duration(milliseconds: 260));
    } else {
      final dir = to > from ? 1 : (to < from ? -1 : 0);
      var cur = from;
      while (cur != to) {
        cur += dir;
        _setPos(uid, cur);
        Sfx.play('step');
        await Future.delayed(const Duration(milliseconds: 160));
        if (_disposed || !mounted) return;
      }
    }

    // 落在礼盒上：晃一晃，再开盒
    if (type != _T.none) {
      _shakeBox(to);
      await Future.delayed(const Duration(milliseconds: 560));
      if (_disposed || !mounted) return;
      switch (type) {
        case _T.forward:
          Sfx.play('good');
          break;
        case _T.back:
          Sfx.play('bad');
          break;
        case _T.trap:
          Sfx.play('trap');
          break;
        case _T.task:
          Sfx.play('task');
          break;
      }
      setState(() {
        _eventType = type;
        _eventDelta = delta;
        _eventUid = uid;
        _eventText = text;
        _eventOpen = true;
      });
      await Future.delayed(const Duration(milliseconds: 200));
      if (_disposed || !mounted) return;
    }

    if (skip) _skip[uid] = true;

    if (to >= _kEnd) {
      if (!mounted) return;
      setState(() {
        _over = true;
        _iWon = uid == _myId;
        _busy = false;
        _rolling = false;
        _eventOpen = false;
      });
      Sfx.play('win');
      return;
    }

    await _finishTurn(uid);
  }

  /// 手指点在哪只礼盒上，就用哪只开奖（效果等同掷骰子）
  void _tapBox(int idx) {
    if (_over) return;
    if (!_peerReady) {
      yxToast(context, '等对方也进来，两边连上才能开局');
      return;
    }
    if (!_isMyTurn) {
      yxToast(context, '轮到对方了，等他掷完');
      return;
    }
    if (_busy || _rolling) return;
    Sfx.play('step');
    _shakeBox(idx);
    _roll();
  }

  void _shakeBox(int idx) {
    _shakeIdx = idx;
    _shake.forward(from: 0);
  }

  Future<void> _finishTurn(int mover) async {
    final next = mover == _myId ? _peerId : _myId;
    if (_skip[next] == true) {
      _skip[next] = false;
      if (!mounted) return;
      _showBanner('${next == _myId ? '你' : '对方'} 掉进陷阱，暂停一回合');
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
    if (!mounted) return;
    setState(() => _layout = _genLayout());
    if (send) {
      unawaited(app.gameRelay(widget.chatId, 'reset', {'tiles': _layout}));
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
      _eventType = 0;
      _eventText = '';
      _eventOpen = false;
      _banner = '';
      _shakeIdx = -1;
      _turnUid = _starterUid;
    });
  }

  // ---------------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final dark = Yx.dark(context);
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0B1E30) : const Color(0xFFDFF3FF),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          '掷骰子大冒险',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            onPressed: _invitePeer,
            tooltip: '邀请对方',
            icon: Icon(Icons.person_add_alt_1_rounded, color: Yx.dim(context)),
          ),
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
        top: false,
        child: Stack(
          children: [
            Positioned.fill(child: _backdrop(dark)),
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 14, 4),
                  child: _playersRow(dark),
                ),
                Expanded(child: _board(dark)),
                if (_banner.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
                    child: _bannerBox(dark),
                  ),
                if (_eventOpen) _eventCard(dark),
                _controls(dark),
              ],
            ),
            if (_over) _winOverlay(dark),
          ],
        ),
      ),
    );
  }

  /// 背景：天蓝渐变 + 几团柔光，让棋盘浮起来
  Widget _backdrop(bool dark) {
    return Stack(
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: dark
                    ? const [
                        Color(0xFF16344E),
                        Color(0xFF0D2337),
                        Color(0xFF081826),
                      ]
                    : const [
                        Color(0xFFC9EBFF),
                        Color(0xFFE6F5FF),
                        Color(0xFFF3FBF2),
                      ],
              ),
            ),
          ),
        ),
        Positioned(
          left: -40,
          top: 40,
          child: _blob(const Color(0xFFFFE9A8), dark ? 0.16 : 0.55, 190),
        ),
        Positioned(
          right: -50,
          top: 180,
          child: _blob(const Color(0xFFB6F0D0), dark ? 0.14 : 0.5, 210),
        ),
        Positioned(
          left: 30,
          bottom: -30,
          child: _blob(const Color(0xFFFFC7DE), dark ? 0.12 : 0.45, 200),
        ),
      ],
    );
  }

  Widget _blob(Color color, double alpha, double size) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: 0),
            ],
          ),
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
            pos: _myPos,
            uid: _myId,
            avatar: app.me?.avatar ?? '',
            isMe: true,
            active: myActive,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _playerCard(
            dark,
            name: widget.peerName,
            pos: _peerPos,
            uid: _peerId,
            avatar: widget.peerAvatar,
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
    required int uid,
    required String avatar,
    required bool isMe,
    required bool active,
  }) {
    final accent = isMe ? const Color(0xFF5FD16A) : const Color(0xFF57A9F5);
    final progress = (pos / _kEnd).clamp(0.0, 1.0);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF14304A) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: active
              ? accent
              : (dark ? const Color(0xFF23496B) : Colors.white),
          width: active ? 2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.3 : 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          _RingAvatar(
            name: name,
            id: uid,
            avatar: avatar,
            size: 34,
            ring: accent,
            active: active,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Yx.fg(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$pos/$_kEnd',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Yx.dim(context),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: dark
                        ? const Color(0xFF1E3D5A)
                        : const Color(0xFFEDF1F5),
                    valueColor: AlwaysStoppedAnimation(accent),
                  ),
                ),
              ],
            ),
          ),
          if (active)
            Padding(
              padding: const EdgeInsets.only(left: 5),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '该你',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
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
        const cols = 6;
        const rows = 5;
        const gap = 7.0;
        const pad = 11.0;

        // 整块地图铺满玩家栏和底部按钮之间的所有空间：
        // 宽按屏幕分，高按剩下的高度分，格子是竖着的长条，不是小方块
        final boardW = c.maxWidth - 16;
        final boardH = c.maxHeight - 6;
        final cw = (boardW - pad * 2 - gap * (cols - 1)) / cols;
        final ch = min((boardH - pad * 2 - gap * (rows - 1)) / rows, cw * 2.15);
        final realW = cw * cols + gap * (cols - 1) + pad * 2;
        final realH = ch * rows + gap * (rows - 1) + pad * 2;

        return Center(
          child: Stack(
            children: [
              // 底板：比面板大一点、往下错一点，做出棋盘的厚度
              Positioned(
                left: 3,
                right: 3,
                top: 9,
                bottom: -9,
                child: Container(
                  decoration: BoxDecoration(
                    color: dark
                        ? const Color(0xFF08182A)
                        : const Color(0xFFB9D2E4),
                    borderRadius: BorderRadius.circular(26),
                  ),
                ),
              ),
              Container(
                width: realW,
                height: realH,
                padding: const EdgeInsets.all(pad),
                decoration: BoxDecoration(
                  color: dark
                      ? const Color(0xFF0D2235)
                      : const Color(0xFFFFFDF4),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(
                    color: dark ? const Color(0xFF2C5877) : Colors.white,
                    width: 3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? 0.45 : 0.14),
                      blurRadius: 26,
                      offset: const Offset(0, 14),
                    ),
                  ],
                ),
                child: Stack(
                  children: [
                    // 格子底下串一条走路的小径，蛇形一格格连过去
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _TrackPainter(
                            cols: cols,
                            rows: rows,
                            cw: cw,
                            ch: ch,
                            gap: gap,
                            color: dark
                                ? Colors.white.withValues(alpha: 0.10)
                                : const Color(0xFF8FB2C8)
                                      .withValues(alpha: 0.22),
                          ),
                        ),
                      ),
                    ),
                    Column(
                      children: [
                        for (var row = 0; row < rows; row++) ...[
                          if (row > 0) const SizedBox(height: gap),
                          SizedBox(
                            height: ch,
                            child: Row(
                              children: [
                                for (var i = 0; i < cols; i++) ...[
                                  if (i > 0) const SizedBox(width: gap),
                                  _cell(
                                    dark,
                                    row.isEven
                                        ? row * cols + i
                                        : row * cols + (cols - 1 - i),
                                    cw,
                                    ch,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _cell(bool dark, int idx, double w, double h) {
    final type = _typeAt(idx);
    final empty = type == _T.none;
    final color = _typeColor(type);
    final showMe = _myPos == idx;
    final showPeer = _peerPos == idx;
    final hasToken = showMe || showPeer;
    final size = min(w, h);
    final both = showMe && showPeer;

    Widget content = Stack(
      children: [
        Positioned.fill(
          child: CustomPaint(
            painter: _GiftPainter(
              fill: color,
              dark: dark,
              empty: empty,
              bright: !empty,
            ),
          ),
        ),
        // 序号
        Positioned(
          left: 5,
          top: 3,
          child: Text(
            idx == 0 ? '起' : '$idx',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: empty
                  ? (dark ? const Color(0xFF6E8AA3) : const Color(0xFFA7B6C4))
                  : Colors.white.withValues(alpha: 0.95),
              shadows: empty
                  ? null
                  : const [Shadow(color: Color(0x66000000), blurRadius: 2)],
            ),
          ),
        ),
        // 图标 + 名字，竖着排在格子里，塔一样把它们撑起来
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.fromLTRB(4, h * 0.16, 4, hasToken ? 26 : 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  _typeEmoji(type),
                  style: TextStyle(fontSize: size * 0.34, height: 1.05),
                ),
                if (!empty) ...[
                  SizedBox(height: h * 0.03),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _typeLabel(idx, type),
                      style: const TextStyle(
                        fontSize: 9.5,
                        height: 1.1,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        shadows: [
                          Shadow(color: Color(0x77000000), blurRadius: 3),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (hasToken)
          Positioned(
            left: 0,
            right: 0,
            bottom: 3,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (showMe)
                  _RingAvatar(
                    name: widget.myName,
                    id: _myId,
                    avatar: app.me?.avatar ?? '',
                    size: both ? 22 : 30,
                    ring: const Color(0xFF5FD16A),
                    active: false,
                  ),
                if (both) const SizedBox(width: 3),
                if (showPeer)
                  _RingAvatar(
                    name: widget.peerName,
                    id: _peerId,
                    avatar: widget.peerAvatar,
                    size: both ? 22 : 30,
                    ring: const Color(0xFF57A9F5),
                    active: false,
                  ),
              ],
            ),
          ),
      ],
    );

    if (idx == _shakeIdx) {
      content = AnimatedBuilder(
        animation: _shake,
        builder: (_, child) {
          final v = _shake.value;
          final decay = 1 - v;
          final angle = sin(v * pi * 7) * 0.13 * decay;
          final scale = 1 + 0.09 * sin(pi * v);
          return Transform.rotate(
            angle: angle,
            child: Transform.scale(scale: scale, child: child),
          );
        },
        child: content,
      );
    }

    return SizedBox(
      width: w,
      height: h,
      child: GestureDetector(
        onTap: () => _tapBox(idx),
        behavior: HitTestBehavior.opaque,
        child: content,
      ),
    );
  }

  Color _typeColor(int type) {
    switch (type) {
      case _T.start:
        return const Color(0xFF48CE6B);
      case _T.end:
        return const Color(0xFFFFC12E);
      case _T.forward:
        return const Color(0xFF33BE9A);
      case _T.back:
        return const Color(0xFFFF9A4D);
      case _T.restart:
        return const Color(0xFF9B7BF0);
      case _T.trap:
        return const Color(0xFFFF6B78);
      case _T.task:
        return const Color(0xFFFF8FBE);
      default:
        return const Color(0xFFE3EDF6);
    }
  }

  String _typeEmoji(int type) {
    switch (type) {
      case _T.start:
        return '🚩';
      case _T.end:
        return '🏆';
      case _T.forward:
        return '🚀';
      case _T.back:
        return '💧';
      case _T.restart:
        return '🕳️';
      case _T.trap:
        return '🪤';
      case _T.task:
        return '💝';
      default:
        return '🎁';
    }
  }

  String _typeLabel(int idx, int type) {
    switch (type) {
      case _T.start:
        return '起点';
      case _T.end:
        return '终点';
      case _T.forward:
        return '+${_deltaAt(idx)}';
      case _T.back:
        return '-${_deltaAt(idx)}';
      case _T.restart:
        return '回起点';
      case _T.trap:
        return '暂停';
      case _T.task:
        return '任务';
      default:
        return '';
    }
  }

  Widget _bannerBox(bool dark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1B3A55) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.25 : 0.06),
            blurRadius: 10,
          ),
        ],
      ),
      child: Text(
        _banner,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: Yx.fg(context),
        ),
      ),
    );
  }

  Widget _eventCard(bool dark) {
    final mine = _eventUid == _myId;
    final color = _typeColor(_eventType);
    String title;
    String desc;
    String icon;
    switch (_eventType) {
      case _T.forward:
        title = mine ? '开出一张顺风车' : '对方开出一张顺风车';
        desc = '前进 $_eventDelta 步';
        icon = '🚀';
        break;
      case _T.back:
        title = mine ? '哎呀，是个水坑' : '对方踩到了水坑';
        desc = '后退 $_eventDelta 步';
        icon = '💧';
        break;
      case _T.restart:
        title = mine ? '大坑！' : '对方掉进大坑';
        desc = '回到起点，从头再来';
        icon = '🕳️';
        break;
      case _T.trap:
        title = mine ? '掉进陷阱' : '对方掉进陷阱';
        desc = '下一回合暂停一次';
        icon = '🪤';
        break;
      case _T.task:
        title = mine ? '抽到一个互动任务' : '对方抽到一个互动任务';
        desc = _eventText;
        icon = '💝';
        break;
      default:
        title = '';
        desc = '';
        icon = '🎁';
        break;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF16324B) : Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.75), width: 2),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.28),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color.withValues(alpha: dark ? 0.3 : 0.18),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Text(icon, style: const TextStyle(fontSize: 22)),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Yx.dim(context),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    desc.isEmpty ? ' ' : desc,
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.3,
                      fontWeight: FontWeight.w800,
                      color: Yx.fg(context),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: () => setState(() => _eventOpen = false),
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
      hint = _invited ? '邀请已发到聊天，等对方点开就能开局' : '让对方也点进这个游戏，两边连上就能开局';
    } else if (_over) {
      hint = _iWon ? '你赢了！' : '对方先到终点了';
    } else if (_isMyTurn && !_busy) {
      hint = '轮到你了，点任意一只礼盒开奖';
    } else {
      hint = '等对方掷骰子…';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        children: [
          Text(
            hint,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Yx.dim(context),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _DiceBox(value: _dice, dark: dark, rolling: _rolling),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 58,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: canRoll
                          ? [
                              BoxShadow(
                                color: const Color(0xFF48CE6B)
                                    .withValues(alpha: 0.45),
                                blurRadius: 16,
                                offset: const Offset(0, 6),
                              ),
                            ]
                          : null,
                    ),
                    child: FilledButton(
                      onPressed: canRoll ? _roll : null,
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: canRoll
                            ? null
                            : (dark ? const Color(0xFF1B3A55) : Colors.white),
                        disabledBackgroundColor: dark
                            ? const Color(0xFF1B3A55)
                            : Colors.white,
                        foregroundColor: Colors.white,
                        disabledForegroundColor: Yx.dim(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                        ),
                      ),
                      child: Ink(
                        decoration: BoxDecoration(
                          gradient: canRoll
                              ? const LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0xFF66DE7C),
                                    Color(0xFF3BB955),
                                  ],
                                )
                              : null,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Center(
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: canRoll ? Colors.white : Yx.dim(context),
                            ),
                          ),
                        ),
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
        color: Colors.black.withValues(alpha: 0.55),
        alignment: Alignment.center,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 32),
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF14304A) : Colors.white,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(
              color: const Color(0xFFFFC12E).withValues(alpha: 0.8),
              width: 3,
            ),
            boxShadow: const [
              BoxShadow(color: Color(0x66000000), blurRadius: 30),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_iWon ? '🏆' : '💫', style: const TextStyle(fontSize: 48)),
              const SizedBox(height: 10),
              Text(
                _iWon ? '你赢了！' : '对方赢了',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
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
                    backgroundColor: const Color(0xFF48CE6B),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: const Text(
                    '再来一局（重新铺礼盒）',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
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
        backgroundColor: dark ? const Color(0xFF14304A) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(
          '怎么玩',
          style: TextStyle(color: Yx.fg(context), fontWeight: FontWeight.w800),
        ),
        content: SingleChildScrollView(
          child: Text(
            '1. 棋盘 30 格，每局开局礼盒位置和内容都随机重铺。\n'
            '2. 两个人轮流掷骰子（1–6），先到第 29 格终点的人赢。\n'
            '3. 走到礼盒上，盒子会晃一晃然后开盒：\n'
            '   🚀 顺风车：额外前进 2–3 步\n'
            '   💧 水坑：后退 2–3 步\n'
            '   🕳️ 大坑：退回起点\n'
            '   🪤 陷阱：下一回合暂停一次\n'
            '   💝 互动任务：随机抽一条情侣任务\n'
            '4. 中途退出会结束本局，再进来重新铺一盘。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.65,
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

/// 带彩色描边的圆头像，棋子和玩家卡都用它
class _RingAvatar extends StatelessWidget {
  const _RingAvatar({
    required this.name,
    required this.id,
    required this.avatar,
    required this.size,
    required this.ring,
    required this.active,
  });

  final String name;
  final int id;
  final String avatar;
  final double size;
  final Color ring;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: size,
      height: size,
      padding: EdgeInsets.all(size * 0.07),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white,
        border: Border.all(color: ring, width: size * 0.09),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: active ? 0.3 : 0.18),
            blurRadius: active ? 8 : 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipOval(
        child: UserAvatar(name: name, id: id, avatar: avatar, size: size),
      ),
    );
  }
}

/// 礼盒本体：盒身渐变、盖子、十字丝带、蝴蝶结，全是画出来的
/// 棋盘底下那条蛇形小径：每个格子的中心连起来，只在缝隙里露出来
class _TrackPainter extends CustomPainter {
  _TrackPainter({
    required this.cols,
    required this.rows,
    required this.cw,
    required this.ch,
    required this.gap,
    required this.color,
  });

  final int cols;
  final int rows;
  final double cw;
  final double ch;
  final double gap;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (var idx = 0; idx < cols * rows; idx++) {
      final row = idx ~/ cols;
      final i = idx % cols;
      final col = row.isEven ? i : cols - 1 - i;
      final cx = col * (cw + gap) + cw / 2;
      final cy = row * (ch + gap) + ch / 2;
      if (idx == 0) {
        path.moveTo(cx, cy);
      } else {
        path.lineTo(cx, cy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 9
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _TrackPainter o) =>
      o.cw != cw || o.ch != ch || o.color != color;
}

class _GiftPainter extends CustomPainter {
  _GiftPainter({
    required this.fill,
    required this.dark,
    required this.empty,
    required this.bright,
  });

  final Color fill;
  final bool dark;
  final bool empty;
  final bool bright;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 半 3D：每格都是一个有厚度的小方块。
    // 下面那截是侧壁（更暗），上面那张是盖子，错开一点就有立体感
    final dep = (h * 0.10).clamp(5.0, 11.0);
    final faceH = h - dep;
    final rad = Radius.circular(min(w, faceH) * 0.22);
    final face = Rect.fromLTWH(0, 0, w, faceH);

    // 落在板面上的影子
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.02, dep + faceH * 0.06, w * 0.96, faceH * 0.98),
        rad,
      ),
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.38 : 0.13)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );

    // 侧壁：整块往下挪 dep 画一遍，暗一档
    final sideC = empty
        ? (dark ? const Color(0xFF0D1F2F) : const Color(0xFFC8D8E4))
        : Color.lerp(fill, Colors.black, dark ? 0.52 : 0.3)!;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, dep, w, faceH), rad),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [sideC, Color.lerp(sideC, Colors.black, 0.25)!],
        ).createShader(Rect.fromLTWH(0, dep, w, faceH)),
    );

    // 顶面
    final topC = empty
        ? (dark ? const Color(0xFF1A354D) : const Color(0xFFF2F7FB))
        : Color.lerp(fill, Colors.white, 0.20)!;
    final botC = empty
        ? (dark ? const Color(0xFF13293C) : const Color(0xFFE4EDF5))
        : Color.lerp(fill, Colors.black, dark ? 0.34 : 0.14)!;
    canvas.drawRRect(
      RRect.fromRectAndRadius(face, rad),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topC, botC],
        ).createShader(face),
    );

    // 盖子
    final lidH = faceH * 0.30;
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(0, 0, w, lidH),
        topLeft: rad,
        topRight: rad,
      ),
      Paint()
        ..color = empty
            ? (dark ? const Color(0xFF23425C) : const Color(0xFFF8FBFF))
            : Color.lerp(fill, Colors.white, 0.36)!,
    );
    canvas.drawRect(
      Rect.fromLTWH(0, lidH - 1, w, 1),
      Paint()..color = Colors.black.withValues(alpha: dark ? 0.3 : 0.08),
    );

    // 丝带
    final ribbonColor = empty
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.white.withValues(alpha: 0.84);
    final ribbon = Paint()..color = ribbonColor;
    final rw = w * 0.15;
    canvas.drawRect(
      Rect.fromLTWH(w / 2 - rw / 2, lidH * 0.5, rw, faceH - lidH * 0.5),
      ribbon,
    );
    canvas.drawRect(Rect.fromLTWH(0, lidH * 0.52, w, faceH * 0.055), ribbon);

    // 蝴蝶结
    final bowC = Offset(w / 2, lidH * 0.42);
    final bowR = w * 0.095;
    final bowPaint = Paint()
      ..color = empty
          ? Colors.white.withValues(alpha: 0.07)
          : Colors.white.withValues(alpha: 0.95);
    for (final s in [-1.0, 1.0]) {
      canvas.save();
      canvas.translate(bowC.dx + s * bowR * 0.95, bowC.dy - bowR * 0.3);
      canvas.rotate(s * 0.62);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset.zero,
          width: bowR * 2.0,
          height: bowR * 1.3,
        ),
        bowPaint,
      );
      canvas.restore();
    }
    canvas.drawCircle(bowC, bowR * 0.45, bowPaint);

    // 顶面高光：一条斜着擦过去的光，塑料盒子的感觉
    if (bright) {
      canvas.drawOval(
        Rect.fromLTWH(w * 0.06, faceH * 0.34, w * 0.36, faceH * 0.30),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.20)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawPath(
        Path()
          ..moveTo(w * 0.06, faceH * 0.06)
          ..lineTo(w * 0.42, faceH * 0.06)
          ..lineTo(w * 0.06, faceH * 0.30)
          ..close(),
        Paint()..color = Colors.white.withValues(alpha: 0.10),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GiftPainter o) =>
      o.fill != fill ||
      o.dark != dark ||
      o.empty != empty ||
      o.bright != bright;
}

/// 骰子：白底圆角、圆点骰面，掷的时候描边发光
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
    final bg = dark ? const Color(0xFF17334C) : Colors.white;
    final fg = dark ? const Color(0xFFE9EEF4) : const Color(0xFF20313F);
    final border = rolling ? const Color(0xFF48CE6B) : Colors.white;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 66,
      height: 66,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: border, width: rolling ? 3 : 2),
        boxShadow: [
          BoxShadow(
            color: rolling
                ? const Color(0xFF48CE6B).withValues(alpha: 0.4)
                : Colors.black.withValues(alpha: dark ? 0.35 : 0.12),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: value <= 0
          ? const Center(child: Text('🎲', style: TextStyle(fontSize: 30)))
          : Padding(
              padding: const EdgeInsets.all(12),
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
    final r = min(cellW, cellH) * 0.23;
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
