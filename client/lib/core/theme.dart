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