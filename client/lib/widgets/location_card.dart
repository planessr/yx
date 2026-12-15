import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 「我在哪」卡片：坐标、离对方上次位置多远、两个按钮。
/// 气泡底色由外面提供，这里只管里面的内容。
class LocationCard extends StatelessWidget {
  const LocationCard({
    super.key,
    required this.lat,
    required this.lng,
    required this.label,
    required this.mine,
    this.distKm,
    required this.onOpen,
    required this.onCopy,
  });

  final double lat;
  final double lng;
  final String label;
  final bool mine;
  final double? distKm;
  final VoidCallback onOpen;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    // 自己的气泡是深色的，字也得跟着走浅色，不然暗底暗字看不见
    final fg = mine ? Yx.fg(context) : kBrandInk;
    final sub = fg.withValues(alpha: 0.62);

    return SizedBox(
      width: 210,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.location_on_rounded, size: 18, color: fg),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label.trim().isEmpty ? '我的位置' : label.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
            style: TextStyle(fontSize: 11.5, color: sub),
          ),
          if (distKm != null) ...[
            const SizedBox(height: 2),
            Text(
              distKm! < 1
                  ? '离上一个位置 ${(distKm! * 1000).round()} 米'
                  : '离上一个位置 ${distKm!.toStringAsFixed(1)} 公里',
              style: TextStyle(fontSize: 11.5, color: sub),
            ),
          ],
          const SizedBox(height: 9),
          Row(
            children: [
              _btn(fg, '打开地图', false, onOpen),
              const SizedBox(width: 8),
              _btn(fg, '复制坐标', true, onCopy),
            ],
          ),
        ],
      ),
    );
  }

  Widget _btn(Color fg, String label, bool quiet, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: fg.withValues(alpha: quiet ? 0.08 : 0.16),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: fg,
            fontWeight: quiet ? FontWeight.w500 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}