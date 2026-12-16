import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 与 Android 原生层通信：启停前台服务、查询权限、接收原生推送的事件。
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('com.yingxun.im/service');
  static const EventChannel _eventChannel = EventChannel(
    'com.yingxun.im/events',
  );

  /// 目前只有 Android 有原生常驻服务，其它平台走 Dart 侧长连接
  static bool get supported => !kIsWeb && Platform.isAndroid;

  static Stream<Map<String, dynamic>> get events => _eventChannel
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));

  static Future<bool> startService({
    required String baseUrl,
    required String token,
    required int userId,
  }) async {
    if (!supported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('startService', {
        'baseUrl': baseUrl,
        'token': token,
        'userId': userId,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 切换桌面图标为节日版：key 为空串恢复默认图标
  static Future<void> setFestivalIcon(String key) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('setFestivalIcon', {'mode': key});
    } catch (_) {}
  }

  static Future<void> stopService() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('stopService');
    } catch (_) {}
  }

  /// 原生服务当前是否已经连上服务器（事件发给得太早时靠它补一次）
  static Future<bool> isConnected() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('isConnected') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isRunning() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('isRunning') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 告诉原生现在是否在通话：决定离开界面时能不能自动缩成小窗。
  /// [ringing] 表示界面还停在"来电响铃"这一步——这时候绝不能停铃，
  /// 只有真正接通（connecting/active）才让原生闭嘴。
  static Future<void> setCallActive(
    bool active, {
    bool ringing = false,
    String? callId,
  }) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('setCallActive', {
        'active': active,
        'ringing': ringing,
        'callId': callId ?? '',
      });
    } catch (_) {}
  }

  /// 只撤掉顶部的来电横幅通知（全屏来电界面已经顶上来了）
  static Future<void> dismissCallBanner() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('dismissCallBanner');
    } catch (_) {}
  }

  /// 主动缩成通话小窗，和微信一样挂着继续通话
  /// 通话结束必须让原生把铃声停掉：来电铃声是原生 MediaPlayer 起的，
  /// Dart 这边结束通话不会自己碰它，漏一次就一直响。
  static Future<void> stopCallRing([String? callId]) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('stopCallRing', {'callId': callId ?? ''});
    } catch (_) {}
  }

  /// 系统真实的声音状态：通知音量、铃声模式、勿扰、渠道是否哑
  static Future<Map<String, dynamic>?> diagAudio() async {
    if (!supported) return null;
    try {
      final raw = await _channel.invokeMethod<String>('diagAudio');
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> hasNotificationPermission() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('hasNotificationPermission') ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> requestNotificationPermission() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'requestNotificationPermission',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> requestIgnoreBatteryOptimizations() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  static Future<bool> openAutoStartSettings() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('openAutoStartSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 消息通知总开关：关掉之后后台收到消息不再弹任何东西
  static Future<void> setMessageVibrate(bool enabled) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('setMessageVibrate', {'enabled': enabled});
    } catch (_) {}
  }

  static Future<bool> getMessageVibrate() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('getMessageVibrate') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> setMessageNotify(bool enabled) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('setMessageNotify', {'enabled': enabled});
    } catch (_) {}
  }

  static Future<bool> getMessageNotify() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('getMessageNotify') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 跳到系统的本应用通知设置页
  static Future<bool> openNotificationSettings() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('openNotificationSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 清掉所有消息通知
  /// 通话结束后放开"盖在锁屏上"，恢复正常行为
  static Future<void> clearLockScreenFlag() async {
    try {
      await _channel.invokeMethod('clearLockScreenFlag');
    } catch (_) {}
  }

  /// 安卓 14 起，"全屏通知"是单独一项权限，没开的话来电只会是一条横幅
  static Future<bool> canUseFullScreenIntent() async {
    try {
      return await _channel.invokeMethod<bool>('canUseFullScreenIntent') ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> openFullScreenIntentSetting() async {
    try {
      return await _channel.invokeMethod<bool>('openFullScreenIntentSetting') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 打电话前必须确认能开麦，否则会一直卡在"正在接通"却没有任何提示
  static Future<bool> hasMicPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasMicPermission') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 视频通话要用相机：没有就当场申请，别让用户自己去设置里翻
  static Future<bool> hasCameraPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasCameraPermission') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> requestCameraPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestCameraPermission') ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> requestMicPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestMicPermission') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// 有没有"安装未知应用"权限：没有的话 App 内更新点了装不上，还什么都不提示
  static Future<bool> canInstallPackages() async {
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> openInstallSetting() async {
    try {
      return await _channel.invokeMethod<bool>('openInstallSetting') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 有没有"显示在其他应用上层"：有了这个，来电界面才能直接顶到桌面和别的 App 前面
  static Future<bool> canDrawOverlays() async {
    try {
      return await _channel.invokeMethod<bool>('canDrawOverlays') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> openOverlaySetting() async {
    try {
      return await _channel.invokeMethod<bool>('openOverlaySetting') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 取一次当前位置：只在点「位置」时调用，不跟踪、不常驻
  static Future<({double lat, double lng, double acc})> locate() async {
    if (!supported) {
      throw Exception('这台设备不支持定位');
    }
    try {
      final r = await _channel.invokeMethod<Map>('locate');
      final m = Map<String, dynamic>.from(r as Map);
      return (
        lat: (m['lat'] as num).toDouble(),
        lng: (m['lng'] as num).toDouble(),
        acc: (m['acc'] as num?)?.toDouble() ?? 0,
      );
    } on PlatformException catch (e) {
      throw Exception(e.message ?? '定位失败');
    }
  }

  /// 用系统地图打开坐标，没装地图 App 会走网页版
  static Future<bool> openMap(double lat, double lng, String label) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('openMap', {
            'lat': lat,
            'lng': lng,
            'label': label,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 设置来电铃声（wave / marimba / chime / pulse）
  static Future<void> setCallRing(String id) async {
    try {
      await _channel.invokeMethod('setCallRing', {'id': id});
    } catch (_) {}
  }

  /// 试听来电铃声（播的是通知里真正会响的那个文件）
  static Future<void> previewCallRing(String id) async {
    try {
      await _channel.invokeMethod('previewCallRing', {'id': id});
    } catch (_) {}
  }

  /// 停掉正在试听的铃声：退出设置页时调用，别让它在后台接着响
  static Future<void> stopPreviewCallRing() async {
    try {
      await _channel.invokeMethod('stopPreviewCallRing');
    } catch (_) {}
  }

  /// 设置新消息通知的声音（bell / drop / wood / pop）
  static Future<void> setMessageSound(String id) async {
    try {
      await _channel.invokeMethod('setMessageSound', {'id': id});
    } catch (_) {}
  }

  static Future<void> cancelAllNotifications() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('cancelAllNotifications');
    } catch (_) {}
  }

  static Future<void> cancelNotification(int chatId) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('cancelNotification', {'chatId': chatId});
    } catch (_) {}
  }

  /// 通过原生长连接发送指令（已读回执、正在输入等）
  static Future<void> sendCommand(Map<String, dynamic> command) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('sendCommand', {
        'payload': jsonEncode(command),
      });
    } catch (_) {}
  }

  /// 把文件存到手机的下载目录，返回是否成功
  /// 用系统应用打开本地文件（APK 走安装器，PDF 走阅读器，没有应用就返回 false）
  static Future<bool> openFile(String path, String mime) async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('openFile', {
            'path': path,
            'mime': mime,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 保存到手机「下载」目录。成功时返回落地的位置，失败返回 null
  static Future<String?> saveToDownloads(String path, String name) async {
    if (!supported) return null;
    try {
      final r = await _channel.invokeMethod<String>('saveFileToDownloads', {
        'path': path,
        'name': name,
      });
      if (r == null || r.isEmpty) return null;
      return r;
    } catch (_) {
      return null;
    }
  }
}

/// 小游戏音效：安卓侧现合成、SoundPool 播放，其它平台静默跳过。
class Sfx {
  static const MethodChannel _channel = MethodChannel('com.yingxun.im/service');

  static bool get _ok => NativeBridge.supported;

  /// 进游戏页面先热一下，避免第一下点击没声音
  static Future<void> warm() async {
    if (!_ok) return;
    try {
      await _channel.invokeMethod('sfxWarm');
    } catch (_) {}
  }

  static Future<void> play(String name) async {
    if (!_ok) return;
    try {
      await _channel.invokeMethod('sfxPlay', {'name': name});
    } catch (_) {}
  }

  static Future<void> mute(bool v) async {
    if (!_ok) return;
    try {
      await _channel.invokeMethod('sfxMute', {'muted': v});
    } catch (_) {}
  }
}
