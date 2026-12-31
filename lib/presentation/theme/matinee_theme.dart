import 'package:downloader/domain/i_settings_store.dart';
import 'package:flutter/material.dart';

/// Matinee visual tokens and theme builders.
///
/// Colors and font pairings follow the "الشكل" section of the Matinee design
/// spec: warm dark coral by default, with a matching light palette.
class MatineeTheme {
  const MatineeTheme._();

  /// Body font family bundled from google/fonts (`Barlow`).
  static const String bodyFont = 'Barlow';

  /// Heading font family bundled from google/fonts (`BarlowCondensed`).
  static const String displayFont = 'BarlowCondensed';

  /// Corner radius for video image cards.
  static const double cardRadius = 22;

  /// Minimum interactive tap target size.
  static const double minTapTarget = 44;

  // Dark palette.
  static const Color darkAccent = Color(0xFFFF8A75);
  static const Color darkBackground = Color(0xFF1B1719);
  static const Color darkCard = Color(0xFF2B2427);
  static const Color darkText = Color(0xFFFBF3F1);
  static const Color darkSecondaryText = Color(0xFFB3A5A5);
  static const Color darkOnAccent = Color(0xFF35100A);

  // Light palette.
  static const Color lightAccent = Color(0xFFC23F2C);
  static const Color lightBackground = Color(0xFFF7F3F3);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightText = Color(0xFF251B1D);
  static const Color lightSecondaryText = Color(0xFF6D5E60);
  static const Color lightOnAccent = Color(0xFFFFFFFF);

  /// Maps the stored [AppTheme] preference to Flutter's [ThemeMode].
  static ThemeMode themeModeFor(AppTheme theme) => switch (theme) {
    AppTheme.dark => ThemeMode.dark,
    AppTheme.light => ThemeMode.light,
    AppTheme.auto => ThemeMode.system,
  };

  /// The default dark theme.
  static ThemeData dark() => _build(
    brightness: Brightness.dark,
    accent: darkAccent,
    onAccent: darkOnAccent,
    background: darkBackground,
    card: darkCard,
    text: darkText,
    secondaryText: darkSecondaryText,
  );

  /// The light theme.
  static ThemeData light() => _build(
    brightness: Brightness.light,
    accent: lightAccent,
    onAccent: lightOnAccent,
    background: lightBackground,
    card: lightCard,
    text: lightText,
    secondaryText: lightSecondaryText,
  );

  static ThemeData _build({
    required Brightness brightness,
    required Color accent,
    required Color onAccent,
    required Color background,
    required Color card,
    required Color text,
    required Color secondaryText,
  }) {
    final bool isDark = brightness == Brightness.dark;
    final ColorScheme colorScheme = ColorScheme(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: card,
      onPrimaryContainer: text,
      secondary: accent,
      onSecondary: onAccent,
      secondaryContainer: card,
      onSecondaryContainer: text,
      error: isDark ? const Color(0xFFFFB4AB) : const Color(0xFFB3261E),
      onError: isDark ? const Color(0xFF690005) : const Color(0xFFFFFFFF),
      errorContainer: isDark ? const Color(0xFF5A1D24) : const Color(0xFFF9DEDC),
      onErrorContainer: isDark ? const Color(0xFFFFDAD6) : const Color(0xFF410E0B),
      surface: background,
      onSurface: text,
      onSurfaceVariant: secondaryText,
      surfaceContainerLowest: background,
      surfaceContainerLow: card,
      surfaceContainer: card,
      surfaceContainerHigh: card,
      surfaceContainerHighest: card,
      outline: secondaryText.withValues(alpha: 0.35),
      outlineVariant: secondaryText.withValues(alpha: 0.2),
    );

    final TextTheme base = isDark
        ? ThemeData.dark(useMaterial3: true).textTheme
        : ThemeData.light(useMaterial3: true).textTheme;

    final TextTheme textTheme = base.copyWith(
      displayLarge: base.displayLarge?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      displayMedium: base.displayMedium?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      displaySmall: base.displaySmall?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      headlineLarge: base.headlineLarge?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      headlineMedium: base.headlineMedium?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      headlineSmall: base.headlineSmall?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w700,
        color: text,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontFamily: displayFont,
        fontWeight: FontWeight.w600,
        color: text,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w600,
        color: text,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w400,
        color: text,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w400,
        color: text,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w400,
        color: secondaryText,
      ),
      labelLarge: base.labelLarge?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w600,
        color: text,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w500,
        color: text,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontFamily: bodyFont,
        fontWeight: FontWeight.w500,
        color: secondaryText,
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      fontFamily: bodyFont,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      cardColor: card,
      textTheme: textTheme,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(cardRadius)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: card,
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: text),
        actionTextColor: accent,
        behavior: SnackBarBehavior.floating,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: onAccent,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(minTapTarget, minTapTarget),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(minTapTarget, minTapTarget),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(minTapTarget, minTapTarget),
        ),
      ),
    );
  }
}
