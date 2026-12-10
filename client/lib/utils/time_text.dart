String two(int n) => n.toString().padLeft(2, '0');

/// 会话列表里的时间：今天显示 HH:mm，昨天显示"昨天"，更早显示 M月d日
String chatListTime(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '${two(d.hour)}:${two(d.minute)}';
  if (diff == 1) return '昨天';
  if (d.year == now.year) return '${d.month}月${d.day}日';
  return '${d.year}/${d.month}/${d.day}';
}

/// 气泡里的时间
String bubbleTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${two(d.hour)}:${two(d.minute)}';
}

/// 消息时间分隔条
String dayLabel(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天';
  if (diff == 1) return '昨天';
  if (diff < 7) {
    const week = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '${d.month}月${d.day}日 ${week[d.weekday - 1]}';
  }
  return '${d.year}年${d.month}月${d.day}日';
}

/// 最近在线
String lastSeenText(int ms, bool online) {
  if (online) return '在线';
  if (ms <= 0) return '离线';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return '刚刚在线';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前在线';
  if (diff.inHours < 24) return '${diff.inHours} 小时前在线';
  return '${d.month}月${d.day}日在线';
}

/// 需要显示日期分隔吗
bool needDayDivider(int prevMs, int curMs) {
  if (prevMs == 0) return true;
  final a = DateTime.fromMillisecondsSinceEpoch(prevMs);
  final b = DateTime.fromMillisecondsSinceEpoch(curMs);
  return a.year != b.year || a.month != b.month || a.day != b.day;
}