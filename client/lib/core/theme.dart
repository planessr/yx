import 'package:flutter/material.dart';

/// 品牌色，取 Telegram 的蓝
const Color kBrand = Color(0xFF2AABEE);
const Color kBrandDark = Color(0xFF1E96D4);
const Color kChatBg = Color(0xFFF2F4F7);

class AppTheme {
  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: kBrand,
      brightness: Brightness.light,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: Colors.white,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Color(0xFF14181F),
        elevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Color(0xFF14181F),
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Colors.white,
        selectedItemColor: kBrand,
        unselectedItemColor: Color(0xFF8A939F),
        selectedLabelStyle: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        unselectedLabelStyle: TextStyle(fontSize: 11),
        type: BottomNavigationBarType.fixed,
        elevation: 8,
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0xFFEDEFF2),
        thickness: 0.7,
        space: 0.7,
      ),
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: kBrand,
      brightness: Brightness.dark,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFF16181C),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF1C1F24),
        surfaceTintColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Color(0xFF1C1F24),
        selectedItemColor: kBrand,
        unselectedItemColor: Color(0xFF8A939F),
        type: BottomNavigationBarType.fixed,
      ),
    );
  }
}

/// 根据用户 id 稳定生成头像底色
Color avatarColor(int id) {
  const palette = [
    Color(0xFF64B5F6),
    Color(0xFF81C784),
    Color(0xFFFFB74D),
    Color(0xFFBA68C8),
    Color(0xFF4DB6AC),
    Color(0xFFE57373),
    Color(0xFF7986CB),
    Color(0xFFA1887F),
  ];
  return palette[id.abs() % palette.length];
}

/// 深浅色切换用的取色器，页面里别再写死白底黑字
class Yx {
  static bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

  /// 卡片、气泡、输入栏这类面板底色
  static Color card(BuildContext c) => dark(c) ? const Color(0xFF1E2126) : Colors.white;

  /// 比卡片再深一层的槽位（搜索框、输入框）
  static Color chip(BuildContext c) => dark(c) ? const Color(0xFF2A2F36) : const Color(0xFFF2F4F7);

  /// 正文字色
  static Color fg(BuildContext c) => dark(c) ? const Color(0xFFEDEFF2) : const Color(0xFF14181F);

  /// 次要说明文字
  static Color dim(BuildContext c) => dark(c) ? const Color(0xFF9AA3AF) : const Color(0xFF8A939F);

  /// 别人发来的气泡
  static Color bubbleIn(BuildContext c) => dark(c) ? const Color(0xFF23272D) : Colors.white;

  /// 分割线
  static Color line(BuildContext c) => dark(c) ? const Color(0xFF2C3138) : const Color(0xFFEDEFF2);
}
