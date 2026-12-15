import 'package:flutter/widgets.dart';

/// 内置贴纸：素材全部打包在 App 里，发送时只传一个编号，
/// 对方用自己那份素材渲染——不过服务器、不占对象存储、不耗流量。
class Sticker {
  final String id;
  final String name;
  const Sticker(this.id, this.name);

  String get asset => 'assets/stickers/$id.png';
}

const List<Sticker> kStickers = [
  Sticker('s01', '开心'),
  Sticker('s02', '大笑'),
  Sticker('s03', '委屈'),
  Sticker('s04', '生气'),
  Sticker('s05', '震惊'),
  Sticker('s06', '困了'),
  Sticker('s07', '比心'),
  Sticker('s08', '加油'),
  Sticker('s09', '无语'),
  Sticker('s10', '害羞'),
  Sticker('s11', '好的'),
  Sticker('s12', '点赞'),
  Sticker('s13', '鼓掌'),
  Sticker('s14', '晚安'),
  Sticker('s15', '疑惑'),
];

Sticker? stickerById(String id) {
  for (final s in kStickers) {
    if (s.id == id) return s;
  }
  return null;
}

/// 渲染一张贴纸；编号不认识（比如以后加了新贴纸、对方是旧版本）就退回文字占位
Widget stickerImage(String id, {double size = 132}) {
  final s = stickerById(id);
  if (s == null) {
    return SizedBox(
      width: size,
      height: size,
      child: const Center(child: Text('[贴纸]')),
    );
  }
  return Image.asset(
    s.asset,
    width: size,
    height: size,
    gaplessPlayback: true,
    filterQuality: FilterQuality.medium,
  );
}
