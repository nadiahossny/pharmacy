import 'package:flutter/material.dart';
import 'constants.dart';

class AppTheme {
  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final primary = dark ? AppColors.primaryLight : AppColors.primary;
    final ink = dark ? AppColors.textLight : AppColors.textDark;
    final muted = dark ? AppColors.textMutedDark : AppColors.textMutedLight;
    final surface = dark ? AppColors.surfaceDark : AppColors.surfaceLight;
    final border = dark
        ? AppColors.controlBorderDark
        : AppColors.controlBorderLight;
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      brightness: brightness,
      primary: primary,
      onPrimary: dark ? const Color(0xFF13232D) : Colors.white,
      primaryContainer: dark
          ? const Color(0xFF263F4F)
          : AppColors.primaryBgLight,
      onPrimaryContainer: dark ? const Color(0xFFD4EAF7) : AppColors.primary,
      secondary: primary,
      onSecondary: dark ? const Color(0xFF13232D) : Colors.white,
      secondaryContainer: dark
          ? AppColors.orangeSurfaceDark
          : AppColors.orangeSurface,
      onSecondaryContainer: dark
          ? AppColors.orangeTextDark
          : AppColors.orangeText,
      tertiary: dark ? AppColors.orangeTextDark : AppColors.orangeText,
      onTertiary: dark ? AppColors.orangeSurfaceDark : Colors.white,
      tertiaryContainer: dark
          ? AppColors.orangeSurfaceDark
          : AppColors.orangeSurface,
      onTertiaryContainer: dark
          ? AppColors.orangeTextDark
          : AppColors.orangeText,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: muted,
      surfaceContainerHighest: dark
          ? AppColors.surfaceDarkElevated
          : const Color(0xFFEDF1F2),
      surfaceContainerLow: dark ? AppColors.bgDark : AppColors.bgLight,
      surfaceContainer: surface,
      surfaceContainerHigh: dark
          ? AppColors.surfaceDarkElevated
          : const Color(0xFFEDF1F2),
      surfaceTint: Colors.transparent,
      outline: border,
      outlineVariant: dark ? AppColors.borderDark : AppColors.borderLight,
      error: dark
          ? StatusColors.errorDark.foreground
          : StatusColors.error.foreground,
      onError: dark ? StatusColors.errorDark.background : Colors.white,
      errorContainer: dark
          ? StatusColors.errorDark.background
          : StatusColors.error.background,
      onErrorContainer: dark
          ? StatusColors.errorDark.foreground
          : StatusColors.error.foreground,
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    final disabledBackground = dark
        ? const Color(0xFF303E46)
        : const Color(0xFFE6EBEE);
    Color actionBackground(Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) return disabledBackground;
      if (states.contains(WidgetState.pressed)) {
        return dark ? const Color(0xFF7DB4D5) : const Color(0xFF173F59);
      }
      if (states.contains(WidgetState.hovered)) {
        return dark ? const Color(0xFFAED7EE) : AppColors.primaryDark;
      }
      return scheme.primary;
    }

    Color quietBackground(Set<WidgetState> states) {
      if (states.contains(WidgetState.pressed)) {
        return dark ? const Color(0xFF304D60) : const Color(0xFFD5E6F1);
      }
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused)) {
        return scheme.primaryContainer;
      }
      return Colors.transparent;
    }

    final base = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      ),
      shape: WidgetStatePropertyAll(shape),
      iconSize: const WidgetStatePropertyAll(20),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(
          fontFamily: 'Cairo',
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ),
      visualDensity: VisualDensity.standard,
      tapTargetSize: MaterialTapTargetSize.padded,
      foregroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? muted : primary,
      ),
      backgroundColor: WidgetStateProperty.resolveWith(quietBackground),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? BorderSide(color: primary, width: 3)
            : BorderSide.none,
      ),
    );
    final outlined = base.copyWith(
      side: WidgetStateProperty.resolveWith(
        (states) => BorderSide(
          color: states.contains(WidgetState.disabled) ? border : primary,
          width: states.contains(WidgetState.focused) ? 3 : 1,
        ),
      ),
    );
    final filled = base.copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(actionBackground),
      foregroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? muted : scheme.onPrimary,
      ),
      side: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.focused)
            ? BorderSide(color: scheme.onPrimary, width: 3)
            : BorderSide.none,
      ),
      elevation: const WidgetStatePropertyAll(0),
    );
    // 1.5px borders everywhere so cards, inputs and rows stay separated on
    // older low-contrast monitors.
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: border, width: 1.5),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? AppColors.bgDark : AppColors.bgLight,
      fontFamily: 'Cairo',
      // Minimum ~15-16px Arabic text, tabular digits for prices/quantities.
      textTheme:
          (dark
                  ? Typography.material2021().white
                  : Typography.material2021().black)
              .merge(Typography.englishLike2021)
              .apply(fontFamily: 'Cairo', bodyColor: ink, displayColor: ink)
              .copyWith(
                bodyMedium: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 15.5,
                  color: ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                bodyLarge: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 16,
                  color: ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                bodySmall: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 14,
                  color: ink,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
      appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: ink,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: filled),
      elevatedButtonTheme: ElevatedButtonThemeData(style: filled),
      outlinedButtonTheme: OutlinedButtonThemeData(style: outlined),
      textButtonTheme: TextButtonThemeData(style: base),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
          foregroundColor: base.foregroundColor,
          backgroundColor: base.backgroundColor,
          shape: WidgetStatePropertyAll(shape),
          side: base.side,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: outline,
        enabledBorder: outline,
        focusedBorder: outline.copyWith(
          borderSide: BorderSide(color: primary, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        labelStyle: TextStyle(color: muted),
        helperStyle: TextStyle(color: muted),
        prefixIconColor: muted,
        suffixIconColor: muted,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        actionsPadding: const EdgeInsets.all(24),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: primary,
        unselectedLabelColor: muted,
        indicatorColor: primary,
        labelPadding: const EdgeInsets.symmetric(horizontal: 16),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: scheme.primaryContainer,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: primary,
        selectionColor: scheme.primaryContainer,
        selectionHandleColor: primary,
      ),
      // One table look everywhere: a solid dark header the eye finds first,
      // lighter regular-weight rows underneath (see widgets/table_style.dart).
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(
          dark ? const Color(0xFF263F4F) : AppColors.primary,
        ),
        horizontalMargin: 24,
        columnSpacing: 24,
        headingTextStyle: TextStyle(
          fontFamily: 'Cairo',
          color: dark ? const Color(0xFFE6F2FA) : Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w800,
        ),
        dataTextStyle: TextStyle(
          fontFamily: 'Cairo',
          color: dark ? AppColors.textLight : AppColors.textMutedLight,
          fontWeight: FontWeight.w400,
          fontSize: 15,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        dividerThickness: 1.5,
        dataRowColor: WidgetStateProperty.resolveWith(
          (s) =>
              s.contains(WidgetState.selected) ? scheme.primaryContainer : null,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        space: 24,
        thickness: 1.5,
      ),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: AppColors.textDark,
        contentTextStyle: TextStyle(
          fontFamily: 'Cairo',
          color: Colors.white,
          fontSize: 14,
        ),
        actionTextColor: AppColors.primaryLight,
        closeIconColor: Colors.white,
      ),
      chipTheme: ChipThemeData(
        labelStyle: TextStyle(fontFamily: 'Cairo', color: ink),
        side: BorderSide(color: border),
        backgroundColor: surface,
        selectedColor: scheme.primaryContainer,
        checkmarkColor: scheme.onPrimaryContainer,
        disabledColor: disabledBackground,
      ),
    );
  }
}
