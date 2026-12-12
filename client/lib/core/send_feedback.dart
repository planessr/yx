import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 消息真正发出去之后给一点反馈：一声轻响 + 一下微震。
/// 声音资源在 assets/sounds/sent.wav，很短，不打断音乐。
class SendFeedback {
  static const _kOn = 'send_feedback_on';
  static bool enabled = true;

  static AudioPlayer? _player;
  static Future<void>? _loading;
  static bool _broken = false;

  static Future<void> init() async {
    try {
      final p = await SharedPreferences.getInstance();
      enabled = p.getBool(_kOn) ?? true;
    } catch (_) {}
  }

  static Future<void> setEnabled(bool on) async {
    enabled = on;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kOn, on);
    } catch (_) {}
  }

  static Future<void> _prepare() async {
    if (_broken) return;
    if (_player != null) return;
    _loading ??= () async {
      try {
        final p = AudioPlayer();
        await p.setAsset('assets/sounds/sent.wav');
        await p.setVolume(0.55);
        _player = p;
      } catch (_) {
        _broken = true;
      }
    }();
    await _loading;
  }

  /// 列表页外也先备好，第一次发消息就不会卡一下
  static void warmUp() {
    if (!enabled) return;
    _prepare();
  }

  static Future<void> play() async {
    if (!enabled) return;
    // 震动不需要权限，毫秒级，手感比系统提示音自然
    HapticFeedback.lightImpact();
    await _prepare();
    final p = _player;
    if (p == null) return;
    try {
      await p.seek(Duration.zero);
      unawaited(p.play());
    } catch (_) {}
  }
}

void unawaited(Future<void> f) {}