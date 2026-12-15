import 'dart:io';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// 设备身份：新设备登录验证靠它判断「这台机器我见过没有」。
/// 装应用后生成一次就在本机存着，重装会变成新设备（正好符合安全预期）。
class DeviceInfo {
  static const _kId = 'device_id';
  static String? _cachedId;

  /// 设备名：只在设备列表里给人看，能认出是哪台手机就行
  static String get name {
    final os = Platform.operatingSystemVersion;
    // Android 的版本串里带型号，例如 "Android 14 (SDK 34); sdk gphone64 x86 64"
    if (Platform.isAndroid) {
      final cut = os.split(';').first.trim();
      return cut.isEmpty ? 'Android 设备' : cut;
    }
    if (Platform.isIOS) return 'iPhone';
    return '${Platform.operatingSystem} 设备';
  }

  static Future<String> id() async {
    if (_cachedId != null) return _cachedId!;
    final prefs = await SharedPreferences.getInstance();
    var v = prefs.getString(_kId);
    if (v == null || v.isEmpty) {
      v = _random();
      await prefs.setString(_kId, v);
    }
    _cachedId = v;
    return v;
  }

  static String _random() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rnd = Random.secure();
    return List.generate(24, (_) => chars[rnd.nextInt(chars.length)]).join();
  }
}
