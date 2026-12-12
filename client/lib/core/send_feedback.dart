import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_bridge.dart';

/// 一种提示音：id 存偏好，asset 是试听用的资源，alsoNative 表示通知渠道也认这个 id
class SentSound {
  final String id;
  final String label;
  const SentSound(this.id, this.label);
}

/// 两套声音：自己发出去的、别人发过来的。
/// 都是很短的合成音，不打断音乐，也没有版权问题。
class SendFeedback {
  static const _kOn = 'send_feedback_on';
  static const _kSound = 'send_feedback_sound';
  static const _kIncoming = 'incoming_sound';

  /// 发送成功：短、轻，不抢注意力
  static const sounds = <SentSound>[
    SentSound('sent', '轻嗖'),
    SentSound('drop', '水滴'),
    SentSound('wood', '木鱼'),
    SentSound('pop', '气泡'),
  ];

  /// 新消息：稍长一点，能听清
  static const incomingSounds = <SentSound>[
    SentSound('bell', '铃声'),
    SentSound('drop', '水滴'),
    SentSound('wood', '木琴'),
    SentSound('pop', '气泡'),
  ];

  /// 来电铃声：8 秒左右，循环感强一点，漏接概率低
  static const callSounds = <SentSound>[
    SentSound('wave', '潮汐'),
    SentSound('marimba', '木琴'),
    SentSound('chime', '双铃'),
    SentSound('pulse', '脉冲'),
  ];

  static const _kRing = 'call_ring';

  static bool enabled = true;
  static String sound = 'sent';
  static String incoming = 'bell';
  static String callRing = 'wave';

  static AudioPlayer? _player;
  static String? _loaded;
  static bool _broken = false;

  static String get soundLabel =>
      sounds.firstWhere((s) => s.id == sound, orElse: () => sounds.first).label;

  static String get callLabel =>
      callSounds.firstWhere((s) => s.id == callRing, orElse: () => callSounds.first).label;

  static String get incomingLabel => incomingSounds
      .firstWhere((s) => s.id == incoming, orElse: () => incomingSounds.first)
      .label;

  static Future<void> init() async {
    try {
      final p = await SharedPreferences.getInstance();
      enabled = p.getBool(_kOn) ?? true;
      final s = p.getString(_kSound);
      if (s != null && sounds.any((e) => e.id == s)) sound = s;
      final i = p.getString(_kIncoming);
      if (i != null && incomingSounds.any((e) => e.id == i)) incoming = i;
      final r = p.getString(_kRing);
      if (r != null && callSounds.any((e) => e.id == r)) callRing = r;
    } catch (_) {}
  }

  static Future<void> setEnabled(bool on) async {
    enabled = on;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kOn, on);
    } catch (_) {}
  }

  static Future<void> setSound(String id) async {
    if (!sounds.any((e) => e.id == id)) return;
    sound = id;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kSound, id);
    } catch (_) {}
  }

  /// 换新消息提示音：本地记一份，同时让安卓那边的通知渠道跟着换
  static Future<void> setIncoming(String id) async {
    if (!incomingSounds.any((e) => e.id == id)) return;
    incoming = id;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kIncoming, id);
    } catch (_) {}
    await NativeBridge.setMessageSound(id);
  }

  /// 换来电铃声：通知渠道跟着重建
  static Future<void> setCallRing(String id) async {
    if (!callSounds.any((e) => e.id == id)) return;
    callRing = id;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kRing, id);
    } catch (_) {}
    await NativeBridge.setCallRing(id);
  }

  static Future<bool> _playAsset(String asset, double vol) async {
    if (_broken) return false;
    final p = _player ??= AudioPlayer();
    try {
      if (_loaded != asset) {
        await p.setAsset(asset);
        _loaded = asset;
      }
      await p.setVolume(vol);
      await p.seek(Duration.zero);
      p.play();
      return true;
    } catch (_) {
      _broken = true;
      return false;
    }
  }

  /// 提前装载好，第一次发消息就不会卡一下（只装载，不出声）
  static void warmUp() {
    if (!enabled || _broken) return;
    final asset = 'assets/sounds/$sound.wav';
    if (_loaded == asset) return;
    final p = _player ??= AudioPlayer();
    p.setAsset(asset).then((_) async {
      _loaded = asset;
      await p.setVolume(0.55);
    }).catchError((_) {
      _broken = true;
    });
  }

  /// 试听发送音
  static Future<void> preview(String id) async {
    HapticFeedback.lightImpact();
    await _playAsset('assets/sounds/$id.wav', 0.7);
  }

  /// 试听新消息音
  static Future<void> previewIncoming(String id) async {
    HapticFeedback.lightImpact();
    await _playAsset('assets/sounds/msg_$id.wav', 0.8);
  }

  /// 试听来电铃声：交给原生播 res/raw，跟真正响铃完全一致
  static Future<void> previewCall(String id) async {
    HapticFeedback.lightImpact();
    await NativeBridge.previewCallRing(id);
  }

  static Future<void> play() async {
    if (!enabled) return;
    // 震动不需要权限，毫秒级，手感比系统提示音自然
    HapticFeedback.lightImpact();
    await _playAsset('assets/sounds/$sound.wav', 0.55);
  }
}