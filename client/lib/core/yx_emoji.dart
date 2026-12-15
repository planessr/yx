import 'package:flutter/material.dart';

/// 萤讯自带的表情：一只会发光的小虫，48 个。
///
/// 思路是「文本不变、渲染变」：发送时存的还是标准 emoji 字符，
/// 到了自己这边把能认出来的字符换成图片。这样做的好处是老消息、
/// 通知栏、复制出去的文字全都正常，不用做数据迁移。
class YxEmojiSpec {
  /// 标准 emoji 字符（消息里真正存的东西）
  final String char;

  /// 资源名，assets/emoji/<id>.png
  final String id;

  const YxEmojiSpec(this.char, this.id);

  String get asset => 'assets/emoji/$id.png';
}

const List<YxEmojiSpec> kYxEmojis = [
  // 第一排：日常脸
  YxEmojiSpec('😀', 'e01'),
  YxEmojiSpec('😄', 'e02'),
  YxEmojiSpec('😭', 'e03'),
  YxEmojiSpec('😡', 'e04'),
  YxEmojiSpec('😍', 'e05'),
  YxEmojiSpec('👍', 'e06'),
  YxEmojiSpec('😑', 'e07'),
  YxEmojiSpec('❓', 'e08'),
  // 第二排
  YxEmojiSpec('😅', 'e09'),
  YxEmojiSpec('😳', 'e10'),
  YxEmojiSpec('😤', 'e11'),
  YxEmojiSpec('😌', 'e12'),
  YxEmojiSpec('😂', 'e13'),
  YxEmojiSpec('🤔', 'e14'),
  YxEmojiSpec('😱', 'e15'),
  YxEmojiSpec('😛', 'e16'),
  // 第三排
  YxEmojiSpec('😘', 'e17'),
  YxEmojiSpec('🥺', 'e18'),
  YxEmojiSpec('😠', 'e19'),
  YxEmojiSpec('😶', 'e20'),
  YxEmojiSpec('😎', 'e21'),
  YxEmojiSpec('🤗', 'e22'),
  YxEmojiSpec('👏', 'e23'),
  YxEmojiSpec('✌️', 'e24'),
  // 第四排：带东西的
  YxEmojiSpec('❤️', 'e25'),
  YxEmojiSpec('💔', 'e26'),
  YxEmojiSpec('🎉', 'e27'),
  YxEmojiSpec('🎁', 'e28'),
  YxEmojiSpec('🍰', 'e29'),
  YxEmojiSpec('☕', 'e30'),
  YxEmojiSpec('🌙', 'e31'),
  YxEmojiSpec('⭐', 'e32'),
  // 第五排
  YxEmojiSpec('🔥', 'e33'),
  YxEmojiSpec('🤷', 'e34'),
  YxEmojiSpec('👋', 'e35'),
  YxEmojiSpec('🙏', 'e36'),
  YxEmojiSpec('💤', 'e37'),
  YxEmojiSpec('🍻', 'e38'),
  YxEmojiSpec('🎂', 'e39'),
  YxEmojiSpec('🌈', 'e40'),
  // 第六排
  YxEmojiSpec('☀️', 'e41'),
  YxEmojiSpec('🌧️', 'e42'),
  YxEmojiSpec('😚', 'e43'),
  YxEmojiSpec('🥳', 'e44'),
  YxEmojiSpec('😇', 'e45'),
  YxEmojiSpec('😈', 'e46'),
  YxEmojiSpec('🤝', 'e47'),
  YxEmojiSpec('💗', 'e48'),
];

final Map<String, YxEmojiSpec> _byChar = () {
  final m = <String, YxEmojiSpec>{};
  for (final e in kYxEmojis) {
    m[e.char] = e;
    // 有的输入法给带变体选择符的字符去掉 U+FE0F，两种都要认
    final bare = e.char.replaceAll('\uFE0F', '');
    if (bare != e.char) m[bare] = e;
  }
  return m;
}();

/// 按长度从长到短匹配，"❤️"（含变体选择符）不会被"❤"抢先吃掉
final List<String> _keys = _byChar.keys.toList()
  ..sort((a, b) => b.length.compareTo(a.length));

/// 这段文字里有没有能换成自家表情的字符
bool hasYxEmoji(String text) {
  for (final k in _keys) {
    if (text.contains(k)) return true;
  }
  return false;
}

/// 整条都是表情（最多 3 个）：气泡里该放大显示，别跟文字一个号
bool isOnlyYxEmoji(String text, {int maxCount = 3}) {
  final t = text.replaceAll(RegExp(r'\s'), '');
  if (t.isEmpty) return false;
  var i = 0;
  var count = 0;
  while (i < t.length) {
    String? hit;
    for (final k in _keys) {
      if (t.startsWith(k, i)) {
        hit = k;
        break;
      }
    }
    if (hit == null) return false;
    count++;
    if (count > maxCount) return false;
    i += hit.length;
  }
  return count > 0;
}

/// 一段文字切成「普通文字 / 表情图片」两种片段
List<InlineSpan> yxEmojiSpans(
  String text, {
  TextStyle? style,
  double? size,
  double opacity = 1,
}) {
  final px = size ?? (style?.fontSize ?? 15) * 1.45;
  final out = <InlineSpan>[];
  final buf = StringBuffer();

  void flush() {
    if (buf.isEmpty) return;
    out.add(TextSpan(text: buf.toString(), style: style));
    buf.clear();
  }

  var i = 0;
  while (i < text.length) {
    String? hit;
    for (final k in _keys) {
      if (text.startsWith(k, i)) {
        hit = k;
        break;
      }
    }
    if (hit == null) {
      buf.write(text[i]);
      i++;
      continue;
    }
    flush();
    out.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: px * 0.02),
          child: Image.asset(
            _byChar[hit]!.asset,
            width: px,
            height: px,
            opacity: AlwaysStoppedAnimation(opacity),
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
          ),
        ),
      ),
    );
    i += hit.length;
  }
  flush();
  return out;
}

/// 把文字渲染成「文字 + 自家表情」的一段富文本
class YxEmojiText extends StatelessWidget {
  const YxEmojiText(
    this.text, {
    super.key,
    this.style,
    this.size,
    this.maxLines,
    this.overflow,
    this.textAlign,
    this.opacity = 1,
    this.growWhenOnlyEmoji = false,
  });

  final String text;
  final TextStyle? style;
  final double? size;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  final double opacity;

  /// 整条只有表情时放大到 2.4 倍，单发一个表情看着才不寒酸
  final bool growWhenOnlyEmoji;

  @override
  Widget build(BuildContext context) {
    if (!hasYxEmoji(text)) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      );
    }
    final only = growWhenOnlyEmoji && size == null && isOnlyYxEmoji(text);
    final px = only ? (style?.fontSize ?? 15) * 2.4 : size;
    return Text.rich(
      TextSpan(children: yxEmojiSpans(text, style: style, size: px, opacity: opacity)),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }
}

/// 单个表情的图片，pick 面板、表情回应都用它
class YxEmojiImage extends StatelessWidget {
  const YxEmojiImage(this.spec, {super.key, this.size = 28});

  final YxEmojiSpec spec;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      spec.asset,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
    );
  }
}

/// 输入框专用：自己画文字时把表情换成图片，打字打出来的 emoji 也是小虫
class YxEmojiController extends TextEditingController {
  YxEmojiController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    // 输入法正在拼写的那几个字符不能换成图片，否则光标和候选词全乱
    final composing = value.composing;
    if (withComposing && composing.isValid && !composing.isCollapsed) {
      final start = composing.start.clamp(0, text.length);
      final end = composing.end.clamp(0, text.length);
      return TextSpan(
        children: [
          TextSpan(children: yxEmojiSpans(text.substring(0, start), style: style)),
          TextSpan(
            text: text.substring(start, end),
            style: (style ?? const TextStyle()).copyWith(
              decoration: TextDecoration.underline,
            ),
          ),
          TextSpan(children: yxEmojiSpans(text.substring(end), style: style)),
        ],
      );
    }
    if (!hasYxEmoji(text)) return TextSpan(text: text, style: style);
    return TextSpan(children: yxEmojiSpans(text, style: style));
  }
}