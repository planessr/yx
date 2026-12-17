/// 富卡片的通用文本标记：[[kind:value]]
///
/// 卡片内容塞在文本里，是为了让还不认识这张卡的老客户端至少能看到一句人话；
/// 万一它连 kind 都不认识，就说明对方客户端比这台手机新，该提示升级而不是
/// 把一串方括号乱码糊在聊天里。
library;

final RegExp _markRe = RegExp(r'\[\[([a-z][a-z0-9_]*):([^\]]*)\]\]');

/// 这台手机认识的卡片种类。以后加新卡就往这里加
const Set<String> kKnownCardKinds = {'game'};

/// 文本里第一张卡的种类，没有标记返回 null
String? cardKindOf(String text) {
  final m = _markRe.firstMatch(text);
  if (m == null) return null;
  return m.group(1);
}

/// 是不是一张这台手机不认识的卡
bool hasUnknownCard(String text) {
  final kind = cardKindOf(text);
  return kind != null && !kKnownCardKinds.contains(kind);
}

/// 把标记抹掉，只留人话
String stripCardMarks(String text) => text.replaceAll(_markRe, '').trim();
