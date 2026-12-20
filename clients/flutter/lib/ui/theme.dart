import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 快享 · 视觉 token。
///
/// 沿用 Piik 的「蓝纸」气质：浅灰蓝墙面、暖白纸面、钴蓝主操作、橙色品牌点缀、
/// 细描边与大圆角。所有界面统一从这里取色，保证一套语言贯穿始终。
class AppColors {
  AppColors._();

  // 纸面 / 墙面
  static const Color wall = Color(0xFFEFF3FA);
  static const Color wall2 = Color(0xFFE2E9F4);
  static const Color paper = Color(0xFFFFFFFD);
  static const Color paperHi = Color(0xFFF5F8FD);
  static const Color paperBlue = Color(0xFFE7EFFF);

  // 文字
  static const Color ink = Color(0xFF202E46);
  static const Color inkSoft = Color(0xFF536580);
  static const Color inkFaint = Color(0xFF8394AC);

  // 描边
  static const Color line = Color(0xFFD3DDEB);
  static const Color lineSoft = Color(0xFFE6ECF5);

  // 品牌 / 状态
  static const Color primary = Color(0xFF245ED6);
  static const Color primaryInk = Color(0xFFFFFFFF);
  static const Color primarySoft = Color(0xFFE3EDFF);
  static const Color action = Color(0xFF3268DA);
  static const Color accent = Color(0xFFE77D38);
  static const Color accentSoft = Color(0xFFFFEEE2);
  static const Color mint = Color(0xFF2FA66A);
  static const Color mintSoft = Color(0xFFE4F5EC);
  static const Color amber = Color(0xFFD98E04);
  static const Color amberSoft = Color(0xFFFFF4DE);
  static const Color danger = Color(0xFFD64541);
  static const Color dangerSoft = Color(0xFFFDECE9);

  // 渐变
  static const LinearGradient brand = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF2F6DE4), Color(0xFF2454C7)],
  );

  static const LinearGradient brandVivid = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF3B7BF0), Color(0xFF245BD1)],
  );

  static const LinearGradient warm = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFFFFB06B), Color(0xFFE77D38)],
  );

  /// 深色视频舞台（房间内只在这里出现深色，让画面成为主角）
  static const Color stage = Color(0xFF131C2C);
  static const Color stageDeep = Color(0xFF0B1220);
}

class AppTheme {
  AppTheme._();

  static const double radius = 24;
  static const double radiusS = 16;

  static const List<BoxShadow> softShadow = <BoxShadow>[
    BoxShadow(color: Color(0x1424354E), blurRadius: 28, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x0D24354E), blurRadius: 4, offset: Offset(0, 1)),
  ];

  static const List<BoxShadow> blueShadow = <BoxShadow>[
    BoxShadow(color: Color(0x38245ED6), blurRadius: 24, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x1424354E), blurRadius: 4, offset: Offset(0, 1)),
  ];

  static ThemeData light() {
    final base = ThemeData(brightness: Brightness.light, useMaterial3: true);
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      brightness: Brightness.light,
    ).copyWith(
      primary: AppColors.primary,
      onPrimary: AppColors.primaryInk,
      secondary: AppColors.accent,
      onSecondary: const Color(0xFF3B1602),
      surface: AppColors.paper,
      onSurface: AppColors.ink,
      error: AppColors.danger,
      onError: Colors.white,
      outline: AppColors.line,
      surfaceContainerHighest: AppColors.paperHi,
    );

    const fallback = <String>['Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC'];
    final textTheme = base.textTheme
        .apply(bodyColor: AppColors.ink, displayColor: AppColors.ink, fontFamilyFallback: fallback)
        .copyWith(
          headlineMedium: const TextStyle(
            fontSize: 30,
            height: 1.22,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            fontFamilyFallback: fallback,
          ),
          titleLarge: const TextStyle(
            fontSize: 20,
            height: 1.3,
            fontWeight: FontWeight.w700,
            fontFamilyFallback: fallback,
          ),
          titleMedium: const TextStyle(
            fontSize: 16,
            height: 1.35,
            fontWeight: FontWeight.w700,
            fontFamilyFallback: fallback,
          ),
          bodyMedium: const TextStyle(
            fontSize: 14,
            height: 1.55,
            fontFamilyFallback: fallback,
          ),
          bodySmall: const TextStyle(
            fontSize: 12,
            height: 1.55,
            color: AppColors.inkSoft,
            fontFamilyFallback: fallback,
          ),
          labelLarge: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            fontFamilyFallback: fallback,
          ),
        );

    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.wall,
      canvasColor: AppColors.wall,
      textTheme: textTheme,
      iconTheme: const IconThemeData(color: AppColors.inkSoft),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: AppColors.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarColor: AppColors.wall,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.primaryInk,
          disabledBackgroundColor: AppColors.lineSoft,
          disabledForegroundColor: AppColors.inkFaint,
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusS)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.ink,
          backgroundColor: AppColors.paper,
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          side: const BorderSide(color: AppColors.line),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusS)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.primary,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: AppColors.ink,
          highlightColor: AppColors.primarySoft,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.paperHi,
        hintStyle: const TextStyle(color: AppColors.inkFaint, fontSize: 14),
        labelStyle: const TextStyle(color: AppColors.inkSoft),
        prefixIconColor: AppColors.inkSoft,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          borderSide: const BorderSide(color: AppColors.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          borderSide: const BorderSide(color: AppColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          borderSide: const BorderSide(color: AppColors.primary, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          borderSide: const BorderSide(color: AppColors.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.6),
        ),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.lineSoft, thickness: 1),
      sliderTheme: SliderThemeData(
        trackHeight: 6,
        activeTrackColor: AppColors.primary,
        inactiveTrackColor: AppColors.line,
        thumbColor: AppColors.primary,
        overlayColor: AppColors.primary.withValues(alpha: 0.12),
        valueIndicatorColor: AppColors.ink,
        valueIndicatorTextStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : AppColors.inkFaint,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? AppColors.primary
              : AppColors.wall2,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : AppColors.line,
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: AppColors.paper,
        selectedColor: AppColors.primary,
        side: const BorderSide(color: AppColors.line),
        labelStyle: const TextStyle(color: AppColors.ink, fontWeight: FontWeight.w600),
        secondaryLabelStyle: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
        showCheckmark: false,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.paper,
        surfaceTintColor: Colors.transparent,
        elevation: 12,
        textStyle: const TextStyle(color: AppColors.ink, fontSize: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.line),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        modalBackgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.ink,
        contentTextStyle: const TextStyle(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.primary,
        linearTrackColor: AppColors.lineSoft,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.paper,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: AppColors.line),
        ),
        titleTextStyle: const TextStyle(
          color: AppColors.ink,
          fontSize: 19,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: const TextStyle(
          color: AppColors.inkSoft,
          fontSize: 14,
          height: 1.6,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: AppColors.ink,
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: AppColors.primary,
        selectionColor: AppColors.primary.withValues(alpha: 0.24),
        selectionHandleColor: AppColors.primary,
      ),
    );
  }
}

/// 页面统一间距：手机 20px，桌面/电视更宽松。
class Insets {
  Insets._();

  static const EdgeInsets page = EdgeInsets.fromLTRB(20, 12, 20, 20);
  static const double gap = 16;
  static const double maxContentWidth = 1080;

  static EdgeInsets pageFor(double width) =>
      width >= 720 ? const EdgeInsets.fromLTRB(32, 20, 32, 24) : page;
}
