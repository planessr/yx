import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'call_manager.dart' show CallState;

export 'call_manager.dart' show CallState;
import 'native_bridge.dart';

/// 视频通话管理：独立于语音通话的一套状态机与媒体通道。
///
/// 语音那套已经调稳了，这里不复用它、也不去改它：两边各有一条
/// PeerConnection、各自的 call_id，靠 media 字段和 call_id 分流。
class VideoCallManager extends ChangeNotifier {
  /// 发信令的出口，由 AppState 注入
  final void Function(String type, Map<String, dynamic> data) sendSignal;

  /// 拉取连麦配置（STUN / TURN）
  final Future<List<Map<String, dynamic>>> Function() fetchIceServers;

  /// 把通话每一步报给服务端，接不通时能直接从服务器日志看出卡点
  final void Function(String callId, String step)? onDiag;

  VideoCallManager({
    required this.sendSignal,
    required this.fetchIceServers,
    this.onDiag,
  });

  CallState state = CallState.idle;
  String? callId;
  int peerId = 0;
  String peerName = '';
  bool muted = false;
  bool speaker = true;
  String endReason = '';

  /// 自己的画面、对方的画面
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  bool _renderersReady = false;

  /// 摄像头开着没、用的哪一面
  bool cameraOn = true;
  bool frontCamera = true;

  /// 被缩成了 App 内小窗
  bool minimized = false;

  Future<void> _ensureRenderers() async {
    if (_renderersReady) return;
    _renderersReady = true;
    try {
      await localRenderer.initialize();
    } catch (_) {}
    try {
      await remoteRenderer.initialize();
    } catch (_) {}
  }

  void minimize() {
    if (!inCall) return;
    minimized = true;
    notifyListeners();
  }

  void restore() {
    if (!minimized) return;
    minimized = false;
    notifyListeners();
  }

  Future<void> toggleCamera() async {
    cameraOn = !cameraOn;
    for (final t in _local?.getVideoTracks() ?? const <MediaStreamTrack>[]) {
      try {
        t.enabled = cameraOn;
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> switchCamera() async {
    final tracks = _local?.getVideoTracks() ?? const <MediaStreamTrack>[];
    if (tracks.isEmpty) return;
    try {
      await Helper.switchCamera(tracks.first);
      frontCamera = !frontCamera;
      notifyListeners();
    } catch (_) {}
  }

  /// 接通了却收不到对方语音时的提示，界面直接显示
  String audioHint = '';

  /// 摄像头没起来时的提示：别让人对着黑屏猜
  String videoHint = '';

  /// 计时起点（毫秒），接通过才有值
  int connectedAt = 0;
  Duration get duration {
    if (connectedAt == 0) return Duration.zero;
    return Duration(
      milliseconds: DateTime.now().millisecondsSinceEpoch - connectedAt,
    );
  }

  RTCPeerConnection? _pc;
  MediaStream? _local;
  MediaStream? _remote;
  List<Map<String, dynamic>>? _iceCache;
  Timer? _ticker;
  Timer? _localTimer;
  Timer? _connectTimer;
  Timer? _offerTimer;
  Timer? _acceptTimer;
  bool _answerReceived = false;
  bool _remoteSet = false;
  String _lastError = '';

  /// 通话过程的诊断记录：接不通时界面直接显示，方便一眼看出卡在哪一步
  final List<String> diag = [];
  void _log(String m) {
    diag.add(m);
    try {
      onDiag?.call(callId ?? '', m);
    } catch (_) {}
    if (diag.length > 30) diag.removeAt(0);
    notifyListeners();
  }

  String get lastDiag => diag.isEmpty ? '' : diag.last;
  String? _earlyOffer; // 响铃时就先到的 offer，接听时直接拿来用
  String? _orphanOffer; // 连"来电"都还没通知到就先到的 offer，等来电信息到了再认领
  bool _answerSent = false;
  bool _localOnly = false;
  bool _offerSent = false;

  /// 最近一次发出去的 offer。重试时原样再发一份，
  /// 不重新 createOffer——同一连接上再设一次 local offer 会因为
  /// 「m-line 顺序和上一轮对不上」直接报错，整通电话当场失败
  String? _offerSdp;
  bool _dialing = false;
  bool _restarting = false;

  bool get hasRemoteAudio => _remote != null;
  bool get inCall => state != CallState.idle;

  /// 拿不到服务端配置时的兜底，只放国内能访问到的探测地址
  static const List<Map<String, dynamic>> _fallbackIce = [
    {
      'urls': ['stun:stun.miwifi.com:3478', 'stun:stun.chat.bilibili.com:3478'],
    },
  ];

  Future<List<Map<String, dynamic>>> _ice() async {
    if (_iceCache != null) return _iceCache!;
    try {
      // 拿中转配置不许拖太久，超时就用兜底地址，别把整通电话卡在这里
      final list = await fetchIceServers().timeout(
        const Duration(seconds: 4),
        onTimeout: () => const [],
      );
      _iceCache = list.isEmpty ? _fallbackIce : list;
    } catch (_) {
      _iceCache = _fallbackIce;
    }
    return _iceCache!;
  }

  // ---------------- 发起与接听 ----------------

  /// 主动拨打
  Future<void> start(int toUserId, String name) async {
    if (inCall) return;
    // 主叫也得有麦克风，不然对方接了也是哑的
    if (!await NativeBridge.hasMicPermission()) {
      final ok = await NativeBridge.requestMicPermission();
      if (!ok) {
        endReason = '没有麦克风权限，请在系统设置里允许「萤讯」使用麦克风';
        return;
      }
    }
    _reset();
    peerId = toUserId;
    peerName = name;
    state = CallState.outgoing;
    notifyListeners();

    await _ensureRenderers();
    // 主叫也要先把相机权限拿到手：等对方接了才弹权限框，
    // 用户一犹豫，offer 就生成不出来，对面看着就是"连不上"
    if (!await NativeBridge.hasCameraPermission()) {
      await NativeBridge.requestCameraPermission();
    }
    cameraOn = await NativeBridge.hasCameraPermission();
    if (!cameraOn) _log('没有相机权限，这通先只用声音');
    sendSignal('call_invite', {'to': toUserId, 'media': 'video'});
    _startTimeout();
  }

  /// 收到来电
  void onIncoming(Map<String, dynamic> d) {
    final id = d['call_id'] as String? ?? '';
    // 同一通电话被推了两次（App 回到前台时服务端会把正在响的来电补推一次）。
    // 这里必须直接吞掉：以前会当成"已有通话"自动回绝，对方就会看到你什么都没做却已拒接。
    if (id.isNotEmpty && id == callId) {
      _localOnly = false;
      _localTimer?.cancel();
      return;
    }
    if (state != CallState.idle && state != CallState.ended) {
      // 真的在忙别的通话就不理会，服务端同一时间只放一通电话进来。
      // 但这通自己的补推必须顺手把铃声掐掉：App 回前台服务端会补推正在响的来电，
      // 原生那边会重新起铃，而这里状态已经不是"响铃中"，以前直接 return，铃声就一直响。
      if (id.isNotEmpty && id == callId) {
        NativeBridge.stopCallRing(callId);
      }
      return;
    }
    _reset();
    callId = d['call_id'] as String? ?? '';
    peerId = (d['from'] as num?)?.toInt() ?? 0;
    peerName = d['from_name'] as String? ?? '对方';
    state = CallState.incoming;
    // 之前留着的那份"早到的连接请求"，现在知道它属于这通了
    final orphan = _orphanOffer;
    if (orphan != null && orphan.isNotEmpty && _earlyOffer == null) {
      _earlyOffer = orphan;
    }
    _orphanOffer = null;
    _log('收到来电（${d['from_name'] ?? '对方'}）');
    notifyListeners();
    _startTimeout();
  }

  /// 从通知/锁屏拉起来时，先在本地把来电界面顶上，等真实事件到了再由 confirmIncoming 收编
  void localIncoming(String id, int from, String name) {
    if (id.isEmpty) return;
    if (callId == id && state != CallState.idle) return;
    if (state != CallState.idle && state != CallState.ended) return;
    _reset();
    callId = id;
    peerId = from;
    peerName = name.isEmpty ? '对方' : name;
    state = CallState.incoming;
    final orphan = _orphanOffer;
    if (orphan != null && orphan.isNotEmpty && _earlyOffer == null) {
      _earlyOffer = orphan;
    }
    _orphanOffer = null;
    _localOnly = true;
    notifyListeners();
    _startTimeout();
    _localTimer?.cancel();
    // 六秒内服务端没确认这通电话还在，就当已经结束了，别让它一直挂着响
    _localTimer = Timer(const Duration(seconds: 6), () {
      if (_localOnly && state == CallState.incoming) {
        _finish('这通电话已经结束');
      }
    });
  }

  /// 接听
  Future<void> accept() async {
    if (state != CallState.incoming || callId == null) return;
    _localOnly = false;
    _localTimer?.cancel();

    // 先告诉对方"我接了"，再去要麦克风权限：反过来会让对方一直等，
    // 等不到就超时挂断，表现就是怎么点都接不上
    // 接了就把铃声停掉、通知撤掉。以前只有挂断才停，接听后铃声还在响，
    // 一边响铃一边通话，声音全被盖住了。
    _silenceRing();
    state = CallState.connecting;
    notifyListeners();
    sendSignal('call_accept', {'call_id': callId});
    _log('已应答，等对方发连接请求');
    _watchConnect();

    if (!await NativeBridge.hasMicPermission()) {
      final ok = await NativeBridge.requestMicPermission();
      if (!ok) {
        _fail('没有麦克风权限，请在系统设置里允许「萤讯」使用麦克风');
        return;
      }
    }

    await _ensureRenderers();
    if (!await NativeBridge.hasCameraPermission()) {
      // 没给相机就退成"只看对方"，通话别废掉
      await NativeBridge.requestCameraPermission();
    }
    cameraOn = await NativeBridge.hasCameraPermission();

    try {
      await _preparePeer();
      await _openMic();
      // 响铃期间就先到的 offer，直接拿来应答，不用干等
      final early = _earlyOffer;
      if (early != null && early.isNotEmpty) {
        _earlyOffer = null;
        await _applyOffer(early);
      }
    } catch (e) {
      _fail('接听失败：$e');
    }
  }

  Timer? _ringKiller;

  /// 把铃声掐死。原生那一路不一定一次就停掉：
  /// 服务端在 App 回前台时会补推一次 call_incoming，原生会重新起铃；
  /// 而这时 Flutter 的状态已经过了"响铃中"，没人再去停它 —— 表现就是接通了铃声还在响。
  /// 所以这里连着补几枪（幂等），一直到真正进入通话中。
  void _silenceRing() {
    _log('接听，先把铃声掐掉');
    NativeBridge.stopCallRing(callId);
    _ringKiller?.cancel();
    var n = 0;
    // 一直守到通话结束：服务端在 App 回前台时可能补推一次来电，
    // 原生那边会重新起铃，而这时 Dart 已经不在"响铃中"，没人去停它。
    // 所以这里持续补枪，只要还在通话就每 700ms 停一次（幂等，几乎不耗电）。
    _ringKiller = Timer.periodic(const Duration(milliseconds: 700), (t) {
      n++;
      if (state == CallState.ended || state == CallState.idle) {
        NativeBridge.stopCallRing(callId);
        t.cancel();
        _ringKiller = null;
        return;
      }
      NativeBridge.stopCallRing(callId);
      // 通话中顺手确认一次：原生那边到底还有没有铃声挂着
      if (n % 6 == 0 && state == CallState.active) _checkRingGone();
    });
  }

  Future<void> _checkRingGone() async {
    final d = await NativeBridge.diagAudio();
    if (d == null) return;
    final ringing = d['ringing'] == true;
    if (ringing) {
      _log('铃声还挂在原生（已反复停铃）');
      NativeBridge.stopCallRing(callId);
    }
  }

  /// 接听后迟迟连不上：先补发接听，再喊对方重发，最后自己主动发起
  void _watchConnect() {
    _connectTimer?.cancel();
    _acceptTimer?.cancel();

    // 前后台切换时 WS 会短暂断开，接听这条信令很容易丢。
    // 丢了的后果是主叫一直以为没人接，干等到超时——所以这里补一次。
    _acceptTimer = Timer(const Duration(seconds: 2), () {
      if (state != CallState.connecting || _remoteSet || _answerSent) return;
      sendSignal('call_accept', {'call_id': callId});
      _log('还没等到连接请求，重发一次接听');
    });

    _connectTimer = Timer(const Duration(seconds: 6), () {
      if (state != CallState.connecting) return;
      if (!_answerSent && !_remoteSet) {
        sendSignal('call_accept', {'call_id': callId});
        sendSignal('webrtc_need_offer', {'call_id': callId});
        _log('没等到对方请求，改成我主动发起');
        _dialerFlow();
        _connectTimer = Timer(const Duration(seconds: 18), () {
          if (state == CallState.connecting) {
            _fail('网络打不通，一直没连上对方（跨网通话要在服务器上配好通话中转）');
          }
        });
      }
    });
  }

  /// 拒接
  void reject() {
    if (callId != null) sendSignal('call_reject', {'call_id': callId});
    _finish('已拒接');
  }

  /// 呼出后反悔
  void cancel() {
    if (callId != null) {
      sendSignal('call_cancel', {'call_id': callId});
    } else {
      // 还没拿到通话编号，服务端按发起人清理
      sendSignal('call_cancel', {'call_id': ''});
    }
    _finish('已取消');
  }

  /// 挂断
  void hangup() {
    if (callId != null) sendSignal('call_end', {'call_id': callId});
    _finish('通话结束');
  }

  void toggleMute() {
    muted = !muted;
    _local?.getAudioTracks().forEach((t) => t.enabled = !muted);
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    speaker = !speaker;
    await Helper.setSpeakerphoneOn(speaker);
    notifyListeners();
  }

  // ---------------- 服务端事件 ----------------

  void handleEvent(String type, Map<String, dynamic> d) {
    if (type != 'call_ringing') {
      _localOnly = false;
      _localTimer?.cancel();
    }
    switch (type) {
      case 'call_ringing':
        // 服务端分配的通话编号，主叫在这时才知道
        callId = d['call_id'] as String? ?? callId;
        notifyListeners();
        break;

      case 'call_incoming':
        onIncoming(d);
        break;

      case 'call_accepted':
        if (state != CallState.outgoing && state != CallState.connecting)
          return;
        state = CallState.connecting;
        notifyListeners();
        _dialerFlow();
        break;

      case 'call_rejected':
        _finish('对方已拒绝');
        break;

      case 'call_canceled':
        _finish('对方已取消');
        break;

      case 'call_ended':
        final reason = d['reason'] as String? ?? '';
        _finish(reason == 'timeout' ? '对方未接通' : '对方已挂断');
        break;

      case 'call_failed':
        _finish(d['reason'] as String? ?? '呼叫失败');
        break;

      case 'webrtc_offer':
        // 还响着铃就先收着：这时候直接建连会跟"接听"打架，导致点了接听却一直转圈
        if (state == CallState.incoming) {
          _earlyOffer = d['sdp'] as String? ?? '';
          break;
        }
        _onOffer(d);
        break;

      case 'webrtc_need_offer':
        // 对方没收到我的 offer：重新开一轮
        if (state == CallState.connecting || state == CallState.active) {
          _restartOffer();
        }
        break;

      case 'webrtc_answer':
        _onAnswer(d);
        break;

      case 'webrtc_ice':
        _onCandidate(d);
        break;
    }
  }

  // 主叫：建连接 + 开麦 + 发 offer
  /// 主叫：发出 offer 后隔几秒没等到应答就再发一次，最多四轮
  void _offerRetry() {
    _offerTimer?.cancel();
    var n = 0;
    _offerTimer = Timer.periodic(const Duration(milliseconds: 2500), (t) {
      if (state != CallState.connecting && state != CallState.outgoing) {
        t.cancel();
        return;
      }
      if (_answerReceived) {
        t.cancel();
        return;
      }
      n++;
      if (n > 3) {
        t.cancel();
        return;
      }
      // 优先原样重发；没有可重发的才重建连接
      final sdp = _offerSdp;
      if (sdp != null && _pc != null && !_answerSent) {
        sendSignal('webrtc_offer', {
          'call_id': callId,
          'sdp': sdp,
          'sdp_type': 'offer',
        });
        _log('第 $n 次重发连接请求');
      } else {
        _restartOffer();
      }
    });
  }

  Future<void> _dialerFlow({bool fatal = true}) async {
    if (_dialing) return;
    // 这一轮已经发过 offer 了（比如对端把 call_accept 补发了一次）：
    // 只把同一份 SDP 再发一遍，绝不重新 createOffer
    if (_offerSent && _offerSdp != null && _pc != null && !_answerSent) {
      sendSignal('webrtc_offer', {
        'call_id': callId,
        'sdp': _offerSdp,
        'sdp_type': 'offer',
      });
      _log('重发同一份连接请求');
      _offerRetry();
      return;
    }
    _dialing = true;
    try {
      // 这条连接已经应答过（我原本是被叫），还要再发起必须换一条新连接，
      // 在老连接上重新 offer 一样会撞 m-line 顺序
      if (_answerSent) await _closePeer();
      await _preparePeer();
      await _openMic();
      var offer = await _pc!.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': true,
      });
      // 兜底：万一拿到的是没有任何媒体段的空 offer，补挂一次轨道再来
      if (!(offer.sdp ?? '').contains('m=audio')) {
        await _openMic();
        offer = await _pc!.createOffer({
          'offerToReceiveAudio': true,
          'offerToReceiveVideo': true,
        });
      }
      if (!(offer.sdp ?? '').contains('m=audio')) {
        _fail('麦克风没就绪，发起不了通话，请重新打一次');
        return;
      }
      await _pc!.setLocalDescription(offer);
      final sdp = offer.sdp ?? '';
      final mAudio = sdp.contains('m=audio');
      final mVideo = sdp.contains('m=video');
      _log('连接请求已生成（声音 ${mAudio ? '有' : '无'}，画面 ${mVideo ? '有' : '无'}）');
      _offerSent = true;
      _offerSdp = offer.sdp;
      sendSignal('webrtc_offer', {
        'call_id': callId,
        'sdp': offer.sdp,
        'sdp_type': 'offer',
      });
      _log('已发出连接请求');
      _offerRetry();
    } catch (e) {
      // 重试轮次里出错不该把整通电话打死，交给连接超时统一判死
      if (fatal) {
        _fail('建立连接失败：$e');
      } else {
        _lastError = '协商重试中：$e';
      }
    } finally {
      _dialing = false;
    }
  }

  Future<void> _onOffer(Map<String, dynamic> d) async {
    final sdp = d['sdp'] as String? ?? '';
    // 界面才刚被拉起来时，"连接请求"可能比"来电通知"先到（原生层补发的顺序）。
    // 这时还没有通话编号，以前会直接丢掉，对方就只能一直等，表现就是卡在"正在接通"。
    // 先把它留着，等来电信息到了再接上。
    if (callId == null) {
      if (sdp.isNotEmpty) _orphanOffer = sdp;
      _log('连接请求早到了，先留着等来电信息');
      return;
    }
    try {
      // 对方已经接了并且在发 offer，说明接听信令可能丢了，别让界面还停在"正在呼叫"
      if (state == CallState.outgoing) {
        state = CallState.connecting;
        notifyListeners();
      }
      // 两边都主动发起了（对方没等到我的请求就自己发），以对方那份为准：
      // 换一条干净的新连接来应答，别在已经发过 offer 的连接上再设一份远端描述
      if (_offerSent || _answerSent) {
        await _closePeer();
      }
      if (_pc == null) {
        await _preparePeer();
        await _openMic();
      }
      _log('收到对方连接请求，正在应答');
      await _applyOffer(d['sdp'] as String? ?? '');
      _log('已回复对方，等待通道建立');
    } catch (e) {
      // 偶发的状态错误（比如对方刚重发了一次）不该把整通电话判死，
      // 真正的连不上由连接超时那一关统一处理
      _lastError = '协商重试中：$e';
    }
  }

  Future<void> _applyOffer(String sdp) async {
    if (sdp.isEmpty) return;
    // 对方重发 offer 时，本地已经设过远端描述，直接再设会报"状态不对"，
    // 这种情况下把连接重建一遍再接，比直接失败好
    if (_remoteSet) {
      if (state == CallState.active) return;
      try {
        await _pc?.close();
      } catch (_) {}
      _pc = null;
      _remoteSet = false;
      _answerSent = false;
      await _preparePeer();
      if (_local == null) await _openMic();
    }
    if (_pc == null) return;
    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    _remoteSet = true;
    await _flushCands();
    final answer = await _pc!.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': true,
    });
    await _pc!.setLocalDescription(answer);
    _answerSent = true;
    sendSignal('webrtc_answer', {
      'call_id': callId,
      'sdp': answer.sdp,
      'sdp_type': 'answer',
    });
  }

  /// 重开一轮协商（对方没收到 offer 时用）
  Future<void> _restartOffer() async {
    if (_restarting) return;
    _restarting = true;
    try {
      await _closePeer();
      await _dialerFlow(fatal: false);
    } catch (e) {
      _lastError = '重新协商失败：$e';
    } finally {
      _restarting = false;
    }
  }

  /// 关掉当前连接并清掉协商状态（麦克风流保留，稍后重新挂上）
  Future<void> _closePeer() async {
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    _offerSent = false;
    _offerSdp = null;
    _answerSent = false;
    _remoteSet = false;
    _answerReceived = false;
    _pendingCands.clear();
    _offerTimer?.cancel();
    _offerTimer = null;
  }

  Future<void> _onAnswer(Map<String, dynamic> d) async {
    final sdp = d['sdp'] as String? ?? '';
    if (sdp.isEmpty || _pc == null) return;
    _answerReceived = true;
    _offerTimer?.cancel();
    _log('对方已应答，等待通道建立');
    try {
      await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      _remoteSet = true;
      await _flushCands();
    } catch (_) {}
  }

  /// 还没设远端描述时先到的候选。
  /// 以前这种直接 addCandidate 会抛异常然后被吞掉，候选就永久丢了：
  /// 手机网络慢的时候一口气丢光，表现就是"一直正在接通"、最后超时。
  final List<RTCIceCandidate> _pendingCands = [];

  Future<void> _onCandidate(Map<String, dynamic> d) async {
    final cand = d['candidate'] as String? ?? '';
    if (cand.isEmpty) return;
    final pc = _pc;
    if (pc == null) return;
    final c = RTCIceCandidate(
      cand,
      d['sdp_mid'] as String? ?? '',
      (d['sdp_mline_index'] as num?)?.toInt() ?? 0,
    );
    // 远端描述还没设：先攒着，设完立刻补进去
    if (!_remoteSet) {
      if (_pendingCands.length < 60) _pendingCands.add(c);
      return;
    }
    try {
      await pc.addCandidate(c);
    } catch (_) {
      if (_pendingCands.length < 60) _pendingCands.add(c);
    }
  }

  /// 远端描述设好之后，把攒下的候选补进连接
  Future<void> _flushCands() async {
    final pc = _pc;
    if (pc == null || _pendingCands.isEmpty) return;
    final list = List<RTCIceCandidate>.from(_pendingCands);
    _pendingCands.clear();
    for (final c in list) {
      try {
        await pc.addCandidate(c);
      } catch (_) {}
    }
    _log('补上了 ${list.length} 条先到的候选');
  }

  // ---------------- 媒体 ----------------

  Future<void> _preparePeer() async {
    if (_pc != null) return;
    final servers = await _ice();
    final pc = await createPeerConnection({
      'iceServers': servers,
      'sdpSemantics': 'unified-plan',
      'bundlePolicy': 'max-bundle',
      'rtcpMuxPolicy': 'require',
    });

    pc.onIceCandidate = (cand) {
      if (cand.candidate == null) return;
      sendSignal('webrtc_ice', {
        'call_id': callId,
        'candidate': cand.candidate,
        'sdp_mid': cand.sdpMid,
        'sdp_mline_index': cand.sdpMLineIndex,
      });
    };

    pc.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        _remote = event.streams.first;
        // 注意：收到对方的轨道只说明协商好了，通道可能还没通。
        // 以前在这里就把状态打成"通话中"，结果界面显示接通、实际一点声音都没有。
        final n = _remote!.getAudioTracks().length;
        final vn = _remote!.getVideoTracks().length;
        if (vn > 0) {
          try {
            remoteRenderer.srcObject = _remote;
          } catch (_) {}
        }
        _log('收到对方的音轨 $n 条、视频 $vn 条，等通道打通');
      }
    };

    pc.onConnectionState = (s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _markConnected();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _fail('网络不通，连不上对方');
      }
    };

    // ICE 打通（含中转）才算真的连上，这条比上面那条更早也更可靠
    pc.onIceConnectionState = (s) {
      if (s == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          s == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _markConnected();
      }
    };

    _pc = pc;
    // 一眼看出这通有没有中转可用：没有 turn: 就只能靠直连
    final hasTurn = servers.any(
      (m) => (m['urls']?.toString() ?? '').toLowerCase().contains('turn:'),
    );
    _log(hasTurn ? '连接配置：已带通话中转' : '连接配置：只有 STUN，跨网可能连不上');
    // 连接重建时 _local 还留着，但新连接是空的。必须把已有的音轨重新挂上，
    // 否则 createOffer 出来的 SDP 一个媒体段都没有，setLocalDescription 会报
    // "max-bundle configured but session description has no BUNDLE group"
    final local = _local;
    if (local != null) {
      for (final t in local.getTracks()) {
        try {
          await pc.addTrack(t, local);
        } catch (_) {}
      }
    }
  }

  Future<void> _openMic() async {
    if (_local == null) {
      _local = await _openLocalStream();
    }
    final local = _local;
    final pc = _pc;
    // 音轨、视频轨都要挂上：以前只挂了 audio，offer 里根本没有画面，
    // 对方接起来就是一片黑，看着像"连不上"
    if (local != null && pc != null) {
      await _attachTracks(pc, local);
    }
    if (local != null) {
      try {
        localRenderer.srcObject = local;
      } catch (_) {}
    }
    // 视频通话走免提：不然只听声音看不到画面
    await Helper.setSpeakerphoneOn(true);
    speaker = true;
  }

  /// 取本地音视频。摄像头拿不到就退成只用声音，别让整通电话死掉
  Future<MediaStream> _openLocalStream() async {
    Future<MediaStream> grab(bool withVideo) {
      return navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        if (withVideo)
          'video': {
            'facingMode': frontCamera ? 'user' : 'environment',
            'width': {'ideal': 640},
            'height': {'ideal': 480},
            'frameRate': {'ideal': 24},
          },
      });
    }

    if (cameraOn) {
      try {
        return await grab(true);
      } catch (e) {
        cameraOn = false;
        videoHint = '摄像头没打开，现在只有声音';
        _log('摄像头打不开（$e），先只用声音');
      }
    }
    return grab(false);
  }

  /// 把本地流里的轨道补挂到当前连接上（音轨、视频轨都算）
  Future<void> _attachTracks(RTCPeerConnection pc, MediaStream local) async {
    Set<String> mine = {};
    try {
      final senders = await pc.getSenders();
      mine = senders.map((s) => s.track?.id).whereType<String>().toSet();
    } catch (_) {}
    for (final t in local.getTracks()) {
      if (mine.contains(t.id)) continue;
      try {
        await pc.addTrack(t, local);
      } catch (_) {}
    }
  }

  /// 通道真通了之后要做的几件事：把远端音轨打开、声音改走扬声器、开始查有没有声音
  Future<void> _afterConnected() async {
    final remote = _remote;
    if (remote != null) {
      for (final t in remote.getAudioTracks()) {
        t.enabled = true;
      }
    }
    // 听筒在某些机型上会把通话声音整个吞掉，先走扬声器保证听得见，用户可手动切回
    speaker = true;
    try {
      await Helper.setSpeakerphoneOn(true);
    } catch (_) {}
    notifyListeners();
    _startAudioWatch();
  }

  Timer? _audioTimer;
  int _audioChecks = 0;

  /// 接通后每 3 秒看一眼有没有收到对方的语音包：
  /// 一包都没有说明通道其实没传声音，直接告诉用户，别再让他对着手机猜。
  void _startAudioWatch() {
    _audioTimer?.cancel();
    _audioChecks = 0;
    audioHint = '';
    _audioTimer = Timer.periodic(const Duration(seconds: 3), (t) async {
      if (state != CallState.active) {
        t.cancel();
        return;
      }
      _audioChecks++;
      final st = await _audioStats();
      final rx = st['rx'] as int;
      final tx = st['tx'] as int;
      // 把收发包数和走的通路都记下来：接不通时用户截个屏就能看出是没协商上、
      // 只发不收（对方没声音），还是中继没生效
      _log('声音自检第 $_audioChecks 次：收 $rx 包 / 发 $tx 包，通路 ${st['path']}');
      if (rx > 0) {
        if (audioHint.isNotEmpty) {
          audioHint = '';
          notifyListeners();
        }
        t.cancel();
        return;
      }
      if (_audioChecks >= 3) {
        audioHint = tx == 0 ? '已接通，但两边都没在传声音' : '已接通，但收不到对方的声音';
        t.cancel();
        notifyListeners();
      }
    });
  }

  Future<Map<String, Object>> _audioStats() async {
    final pc = _pc;
    if (pc == null) return {'rx': 0, 'tx': 0, 'path': '无连接'};
    try {
      final stats = await pc.getStats();
      var rx = 0;
      var tx = 0;
      String? pairId;
      final localIds = <String>{};
      final remoteIds = <String>{};
      final candType = <String, String>{};
      // 注意：getStats 返回的是 StatsReport 列表，不是 Map。
      // 以前按 Map 强转，一转就抛异常、全被 catch 吃成
      // "通路 取不到、收 0 包 / 发 0 包"——电话其实通着，日志却像没声音。
      for (final rep in stats) {
        final m = Map<dynamic, dynamic>.from(rep.values);
        final type = (m['type'] ?? rep.type ?? '').toString();
        final kind = (m['kind'] ?? m['mediaType'] ?? '').toString();
        final id = (m['id'] ?? rep.id ?? '').toString();
        if (type == 'inbound-rtp' && kind == 'audio') {
          final v = m['packetsReceived'];
          if (v is num) rx += v.toInt();
        } else if (type == 'outbound-rtp' && kind == 'audio') {
          final v = m['packetsSent'];
          if (v is num) tx += v.toInt();
        } else if (type == 'transport') {
          final p = m['selectedCandidatePairId'];
          if (p is String && p.isNotEmpty) pairId = p;
        } else if (type == 'candidate-pair') {
          final sel = m['selected'];
          if (sel == true && pairId == null) pairId = id;
          final l = m['localCandidateId'];
          final r = m['remoteCandidateId'];
          if (l is String) localIds.add(l);
          if (r is String) remoteIds.add(r);
        } else if (type == 'local-candidate' || type == 'remote-candidate') {
          final ct = (m['candidateType'] ?? '').toString();
          if (ct.isNotEmpty) candType[id] = ct;
        }
      }
      var path = '未知';
      if (pairId != null) {
        final types = <String>{};
        for (final id in [...localIds, ...remoteIds]) {
          final t = candType[id];
          if (t != null) types.add(t);
        }
        path = types.isEmpty
            ? '已选中'
            : types.contains('relay')
            ? '中继 relay'
            : types.contains('srflx')
            ? '打洞 srflx'
            : '直连 host';
      }
      return {'rx': rx, 'tx': tx, 'path': path};
    } catch (_) {
      return {'rx': 0, 'tx': 0, 'path': '取不到'};
    }
  }

  void _markConnected() {
    _connectTimer?.cancel();
    _connectTimer = null;
    if (state == CallState.active) return;
    if (state != CallState.connecting && state != CallState.outgoing) return;
    state = CallState.active;
    // 通道一通，铃声必须已经没了；原生那层收不到就靠这一枪
    NativeBridge.stopCallRing(callId);
    _log('通道已连通');
    connectedAt = DateTime.now().millisecondsSinceEpoch;
    _ticker?.cancel();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => notifyListeners(),
    );
    notifyListeners();
    _afterConnected();
  }

  // ---------------- 收尾 ----------------

  Timer? _timeoutTimer;

  void _startTimeout() {
    _timeoutTimer?.cancel();
    // 服务端 60 秒会判定超时，这里稍长一点兜底
    _timeoutTimer = Timer(const Duration(seconds: 70), () {
      if (state == CallState.outgoing || state == CallState.incoming) {
        _finish('无人接听');
      }
    });
  }

  void _fail(String reason) {
    _log('失败：$reason');
    if (callId != null) {
      sendSignal('call_end', {'call_id': callId, 'reason': 'error'});
    }
    _finish(reason);
  }

  void _finish(String reason) {
    endReason = reason;
    _ringKiller?.cancel();
    _ringKiller = null;
    // 先把原生铃声掐了：拒接、挂断、对方取消、超时，全走这里
    NativeBridge.stopCallRing(callId);
    if (state == CallState.idle) return;
    state = CallState.ended;
    _stopMedia();
    notifyListeners();
    // 让界面把结果展示两秒，再回到空闲
    Timer(const Duration(seconds: 2), () {
      if (state == CallState.ended) {
        state = CallState.idle;
        notifyListeners();
      }
    });
  }

  void _stopMedia() {
    _earlyOffer = null;
    _orphanOffer = null;
    _ticker?.cancel();
    _ticker = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _local?.getTracks().forEach((t) => t.stop());
    _local = null;
    _remote = null;
    try {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    } catch (_) {}
    _pc?.close();
    _pc = null;
    _offerSent = false;
    _offerSdp = null;
    _offerTimer?.cancel();
    _offerTimer = null;
    _answerReceived = false;
    _answerSent = false;
    _remoteSet = false;
    _earlyOffer = null;
    _pendingCands.clear();
    _connectTimer?.cancel();
    _connectTimer = null;
    _acceptTimer?.cancel();
    _acceptTimer = null;
    connectedAt = 0;
    _audioTimer?.cancel();
    _audioTimer = null;
    _audioChecks = 0;
    audioHint = '';
    Helper.setSpeakerphoneOn(false);
  }

  void _reset() {
    _stopMedia();
    // 每通电话重新拉一次连麦配置：服务器上刚加了中转服（TURN）能立刻生效，
    // 也不会因为某次拉取超时就永久退回到只有 STUN 的兜底
    _iceCache = null;
    _localOnly = false;
    _localTimer?.cancel();
    _localTimer = null;
    callId = null;
    peerId = 0;
    peerName = '';
    muted = false;
    speaker = true;
    endReason = '';
    audioHint = '';
    minimized = false;
    cameraOn = true;
    frontCamera = true;
    _offerSent = false;
    _offerSdp = null;
    videoHint = '';
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }
}
