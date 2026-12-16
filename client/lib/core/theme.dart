import 'package:flutter/material.dart';

/// 品牌主色：萤火的青柠绿
const Color kBrand = Color(0xFFC6F04D);

/// 压在品牌色上的文字/图标，用 Logo 的夜色深蓝黑，保证对比度
const Color kBrandInk = Color(0xFF0E1621);

/// 品牌色放在浅色底上太淡，用它做文字和图标
const Color kBrandDeep = Color(0xFF6E9A12);

/// Logo 的夜色底
const Color kNight = Color(0xFF0E1621);

/// 深色模式下的面板层（比底色亮一档）
const Color kNightCard = Color(0xFF131E2B);

/// 浅色模式（雾灰白）：页面底 / 卡片与导航 / 槽位 / 分割线
const Color kLightBg = Color(0xFFECEEF0);
const Color kLightCard = Color(0xFFF7F8FA);
const Color kLightChip = Color(0xFFE2E6EB);
const Color kLightLine = Color(0xFFDDE1E6);

/// 聊天页浅色背景（灰白体系下用浅雾灰，突出气泡）
const Color kChatBg = Color(0xFFE7EAEE);

class AppTheme {
  static ColorScheme _scheme(Brightness b) {
    final base = ColorScheme.fromSeed(seedColor: kBrand, brightness: b);
    if (b == Brightness.dark) {
      return base.copyWith(
        primary: kBrand,
        onPrimary: kBrandInk,
        primaryContainer: const Color(0xFF27351A),
        onPrimaryContainer: kBrand,
        secondary: kBrand,
        onSecondary: kBrandInk,
        surface: kNight,
        onSurface: const Color(0xFFE9EEF4),
        surfaceContainerHighest: const Color(0xFF1D2A38),
      );
    }
    return base.copyWith(
      primary: kBrand,
      onPrimary: kBrandInk,
      primaryContainer: const Color(0xFFE9F7C1),
      onPrimaryContainer: const Color(0xFF2B3E05),
      secondary: kBrandDeep,
      onSecondary: Colors.white,
      surface: kLightCard,
      onSurface: kBrandInk,
    );
  }

  static ThemeData light() {
    final scheme = _scheme(Brightness.light);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: kLightBg,
      appBarTheme: const AppBarTheme(
        backgroundColor: kLightBg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: kBrandInk,
        elevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: kBrandInk,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: kLightCard,
        selectedItemColor: kBrandDeep,
        unselectedItemColor: Color(0xFF8A939F),
        selectedLabelStyle: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: TextStyle(fontSize: 11),
        type: BottomNavigationBarType.fixed,
        elevation: 8,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: kBrandDeep,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? kBrandInk : null,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? kBrand : null,
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: kLightLine,
        thickness: 0.7,
        space: 0.7,
      ),
      dialogTheme: DialogThemeData(backgroundColor: kLightCard),
      bottomSheetTheme: const BottomSheetThemeData(backgroundColor: kLightCard),
    );
  }

  static ThemeData dark() {
    final scheme = _scheme(Brightness.dark);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: kNight,
      appBarTheme: const AppBarTheme(
        backgroundColor: kNightCard,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Color(0xFFE9EEF4),
        elevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: Color(0xFFE9EEF4),
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: kNightCard,
        selectedItemColor: kBrand,
        unselectedItemColor: Color(0xFF8695A6),
        type: BottomNavigationBarType.fixed,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: kBrand),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? kBrandInk : null,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? kBrand : null,
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: Color(0xFF23303F),
        thickness: 0.7,
        space: 0.7,
      ),
    );
  }
}

/// 根据用户 id 稳定生成头像底色（与夜色底协调的一组低饱和色）
Color avatarColor(int id) {
  const palette = [
    Color(0xFF5B8DEF),
    Color(0xFF4FB286),
    Color(0xFFC08A3E),
    Color(0xFFA07CD6),
    Color(0xFF3FA9A0),
    Color(0xFFD2707A),
    Color(0xFF6E7FC7),
    Color(0xFF8A7A6A),
  ];
  return palette[id.abs() % palette.length];
}

/// 深浅色切换用的取色器，页面里别再写死白底黑字
class Yx {
  static bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

  /// 强调色：深色模式用品牌青柠绿，浅色模式用可读的深绿
  static Color accent(BuildContext c) => dark(c) ? kBrand : kBrandDeep;

  /// 卡片、气泡、输入栏这类面板底色
  static Color card(BuildContext c) =>
      dark(c) ? const Color(0xFF131E2B) : kLightCard;

  /// 比卡片再深一层的槽位（搜索框、输入框）
  static Color chip(BuildContext c) =>
      dark(c) ? const Color(0xFF1D2A38) : kLightChip;

  /// 正文字色
  static Color fg(BuildContext c) =>
      dark(c) ? const Color(0xFFE9EEF4) : kBrandInk;

  /// 次要说明文字
  static Color dim(BuildContext c) =>
      dark(c) ? const Color(0xFF8695A6) : const Color(0xFF6E7B8A);

  /// 别人发来的气泡
  static Color bubbleIn(BuildContext c) =>
      dark(c) ? const Color(0xFF17222F) : kLightCard;

  /// 分割线
  static Color line(BuildContext c) =>
      dark(c) ? const Color(0xFF23303F) : kLightLine;
}
