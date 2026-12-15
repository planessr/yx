import 'dart:convert';

/// 通话记录消息：服务端在挂断/拒接/取消/超时后往聊天里塞一条
/// type=call，text 是 {"state":"ended","duration":125,"by":12}
/// 客户端按"谁触发的"决定文案，像微信那样居中显示。
class CallRecord {
  final String state;
  final int duration;
  final int by;

  /// audio / video：老记录没有这个字段，按语音算
  final String media;

  const CallRecord({
    required this.state,
    required this.duration,
    required this.by,
    this.media = 'audio',
  });

  bool get isVideo => media == 'video';
  String get kind => isVideo ? '视频通话' : '语音通话';

  static CallRecord? parse(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      return CallRecord(
        state: (j['state'] ?? '') as String,
        duration: ((j['duration'] ?? 0) as num).toInt(),
        by: ((j['by'] ?? 0) as num).toInt(),
        media: (j['media'] as String?)?.isNotEmpty == true
            ? j['media'] as String
            : 'audio',
      );
    } catch (_) {
      return null;
    }
  }

  static String _mmss(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 聊天页文案。meId 是自己，callerId 是发起人（消息的 sender_id）
  String line({required int meId, required int callerId}) {
    switch (state) {
      case 'ended':
        return duration > 0 ? '$kind ${_mmss(duration)}' : '$kind 未接通';
      case 'canceled':
        return by == meId ? '已取消' : '对方已取消';
      case 'rejected':
        return by == meId ? '已拒绝' : '对方已拒绝';
      case 'timeout':
        return callerId == meId ? '未接听' : '未接来电';
      default:
        return kind;
    }
  }

  /// 会话列表里的一行预览（不分视角，简洁为主）
  static String previewOf(String text) {
    final r = parse(text);
    if (r == null) return '[语音通话]';
    final t = r.isVideo ? '[视频通话]' : '[语音通话]';
    switch (r.state) {
      case 'ended':
        return r.duration > 0 ? '$t ${_mmss(r.duration)}' : t;
      case 'canceled':
        return '$t 已取消';
      case 'rejected':
        return '$t 已拒绝';
      case 'timeout':
        return '$t 无人接听';
      default:
        return t;
    }
  }
}