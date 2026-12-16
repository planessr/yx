import 'package:flutter/foundation.dart';

import 'native_bridge.dart';

/// 一个节日挂件的预设：头像上的贴纸素材 + 贴在哪一角
class FestivalPreset {
  /// 与服务端、原生层约定的 key（App 图标 alias 名也用它）
  final String key;
  final String label;
  final String asset;

  /// true = 贴在头像左上角；false = 右上角
  final bool left;

  /// 贴纸宽度占头像边长的比例
  final double scale;

  /// 水平向外探出的比例（贴纸一部分探出头像外）
  final double offX;

  /// 垂直方向偏移比例（负数 = 往上探出头像）
  final double offY;

  const FestivalPreset({
    required this.key,
    required this.label,
    required this.asset,
    required this.left,
    required this.scale,
    required this.offX,
    required this.offY,
  });
}

/// 节日挂件全局状态：后台一键切换，在线通过长连接 festival 事件即时生效。
class Festival {
  Festival._();

  static const List<FestivalPreset> presets = [
    FestivalPreset(
      key: 'xmas',
      label: '圣诞节',
      asset: 'assets/decor/xmas.png',
      left: false,
      scale: 0.60,
      offX: 0.02,
      offY: -0.30,
    ),
    FestivalPreset(
      key: 'national',
      label: '国庆节',
      asset: 'assets/decor/national.png',
      left: true,
      scale: 0.52,
      offX: 0.09,
      offY: -0.12,
    ),
    FestivalPreset(
      key: 'spring',
      label: '春节',
      asset: 'assets/decor/spring.png',
      left: false,
      scale: 0.56,
      offX: 0.03,
      offY: -0.32,
    ),
    FestivalPreset(
      key: 'newyear',
      label: '元旦跨年',
      asset: 'assets/decor/newyear.png',
      left: false,
      scale: 0.62,
      offX: 0.02,
      offY: -0.26,
    ),
    FestivalPreset(
      key: 'midautumn',
      label: '中秋节',
      asset: 'assets/decor/midautumn.png',
      left: false,
      scale: 0.62,
      offX: 0.02,
      offY: -0.30,
    ),
    FestivalPreset(
      key: 'dragonboat',
      label: '端午节',
      asset: 'assets/decor/dragonboat.png',
      left: true,
      scale: 0.56,
      offX: 0.02,
      offY: -0.22,
    ),
    FestivalPreset(
      key: 'halloween',
      label: '万圣节',
      asset: 'assets/decor/halloween.png',
      left: false,
      scale: 0.60,
      offX: 0.02,
      offY: -0.26,
    ),
    FestivalPreset(
      key: 'valentine',
      label: '七夕情人节',
      asset: 'assets/decor/valentine.png',
      left: true,
      scale: 0.56,
      offX: 0.04,
      offY: -0.30,
    ),
    FestivalPreset(
      key: 'children',
      label: '儿童节',
      asset: 'assets/decor/children.png',
      left: true,
      scale: 0.54,
      offX: 0.06,
      offY: -0.28,
    ),
    FestivalPreset(
      key: 'yuanxiao',
      label: '元宵节',
      asset: 'assets/decor/yuanxiao.png',
      left: false,
      scale: 0.58,
      offX: 0.04,
      offY: -0.28,
    ),
  ];

  /// 当前节日 key，空串表示关闭 / 原始样式。头像组件监听它重建。
  static final ValueNotifier<String> mode = ValueNotifier<String>('');

  static FestivalPreset? presetOf(String key) {
    for (final p in presets) {
      if (p.key == key) return p;
    }
    return null;
  }

  static FestivalPreset? get current => presetOf(mode.value);

  /// 只用本地缓存的值（冷启动还没连上服务器时先按上次的显示，不碰桌面图标）
  static void setLocal(String key) {
    final k = presetOf(key)?.key ?? '';
    if (mode.value != k) mode.value = k;
  }

  /// 应用服务端下发的模式：更新头像挂件 + 同步切换桌面图标
  static void apply(String key) {
    final k = presetOf(key)?.key ?? '';
    if (mode.value != k) mode.value = k;
    NativeBridge.setFestivalIcon(k);
  }
}
