import 'package:flutter/material.dart';

import '../providers/settings_provider.dart';
import '../utils/app_palettes.dart';
import '../utils/app_theme.dart';
import '../utils/figma_palette.dart';
import 'look_colors.dart';

/// The corner of a block, a box and a tile in the new look.
const double kLookRadius = 10;

/// The app's theme for [start] in [brightness]: the look picks which one.
/// Everything that themes the app goes through here, so a start-up screen
/// and the app can never wear different looks.
ThemeData appThemeFor(StartTheme start, Brightness brightness) =>
    start.look == AppLook.classic
    ? buildAppTheme(
        brightness: brightness,
        accent: start.accent,
        palette: start.palette,
      )
    : buildLookTheme(
        brightness: brightness,
        accent: start.accent,
        palette: start.palette,
      );

final Map<(int, Brightness, AppPalette?), ThemeData> _cache = {};

/// The new look's theme: flat, black and white from [LookColors], so pages
/// not redrawn yet wear its colours too. The dark theme picked in Settings
/// lends its background, panels and text. The accent colour fills the main
/// buttons, chosen chips and switches once the user picks one; the dark
/// theme's own accent (what "Theme" means in Settings) leaves them in ink.
/// Built once per input, as [buildAppTheme].
ThemeData buildLookTheme({
  required Brightness brightness,
  required Color accent,
  AppPalette palette = AppPalette.standard,
}) {
  final dark = brightness == Brightness.dark;
  return _cache[(
    accent.toARGB32(),
    brightness,
    dark ? palette : null,
  )] ??= _build(
    brightness,
    LookColors.resolve(
      brightness,
      palette: palette,
      accent: accent == palette.colors.accent ? null : accent,
    ),
  );
}

ThemeData _build(Brightness brightness, LookColors look) {
  final dark = brightness == Brightness.dark;
  final blue = dark ? FigmaPalette.blue : FigmaPaletteLight.blue;
  final purple = dark ? FigmaPalette.purple : FigmaPaletteLight.purple;
  final onBright = dark ? kBlockInk : Colors.white;
  // A step above a panel, for a fill that sits on one.
  final raised = Color.lerp(look.panel, look.ink, 0.07)!;
  Color wash(Color c) => Color.alphaBlend(c.withValues(alpha: 0.18), look.bg);

  final scheme = ColorScheme(
    brightness: brightness,
    primary: look.main,
    onPrimary: look.onMain,
    primaryContainer: raised,
    onPrimaryContainer: look.ink,
    inversePrimary: look.bg,
    // A chosen chip's own colours come from this pair.
    secondary: blue,
    onSecondary: onBright,
    secondaryContainer: look.main,
    onSecondaryContainer: look.onMain,
    tertiary: purple,
    onTertiary: onBright,
    tertiaryContainer: wash(purple),
    onTertiaryContainer: look.ink,
    error: look.out,
    onError: onBright,
    errorContainer: wash(look.out),
    onErrorContainer: look.ink,
    surface: look.bg,
    onSurface: look.ink,
    onSurfaceVariant: look.mute,
    surfaceContainerLowest: look.bg,
    surfaceContainerLow: look.panel,
    surfaceContainer: look.panel,
    surfaceContainerHigh: raised,
    surfaceContainerHighest: look.thin,
    surfaceDim: look.bg,
    surfaceBright: raised,
    outline: look.line,
    outlineVariant: look.thin,
    inverseSurface: look.ink,
    onInverseSurface: look.bg,
    surfaceTint: Colors.transparent,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  RoundedRectangleBorder round(double r, [BorderSide side = BorderSide.none]) =>
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(r),
        side: side,
      );
  WidgetStateProperty<Color?> chosen(Color on, Color off) =>
      WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? on : off,
      );
  OutlineInputBorder edge(BorderSide side) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.control),
    borderSide: side,
  );
  const strong = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    extensions: [
      look,
      AppColors(
        green: look.income,
        orange: dark ? FigmaPalette.orange : FigmaPaletteLight.orange,
        blue: blue,
        purple: purple,
        cardFill: look.panel,
      ),
    ],
    scaffoldBackgroundColor: look.bg,
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: const FadeForwardsPageTransitionsBuilder(),
      },
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: look.bg,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w600,
        color: look.ink,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: look.panel,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: round(kLookRadius),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: look.panel,
      helperMaxLines: 3,
      errorMaxLines: 2,
      border: edge(BorderSide.none),
      enabledBorder: edge(BorderSide(color: look.thin)),
      focusedBorder: edge(BorderSide(color: look.main, width: 2)),
      errorBorder: edge(BorderSide(color: look.out)),
      focusedErrorBorder: edge(BorderSide(color: look.out, width: 2)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: look.bg,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      indicatorColor: look.panel,
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: look.main,
      foregroundColor: look.onMain,
      elevation: 2,
      shape: round(AppRadius.button),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(round(AppRadius.control)),
        side: const WidgetStatePropertyAll(BorderSide.none),
        backgroundColor: chosen(look.main, look.panel),
        foregroundColor: chosen(look.onMain, look.ink),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: round(AppRadius.control),
      side: BorderSide.none,
      color: chosen(look.main, raised),
      checkmarkColor: look.onMain,
      labelStyle: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: WidgetStateColor.resolveWith(
          (s) => s.contains(WidgetState.selected) ? look.onMain : look.ink,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: look.main,
        foregroundColor: look.onMain,
        disabledBackgroundColor: look.panel,
        disabledForegroundColor: look.mute,
        textStyle: strong,
        shape: round(AppRadius.control),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: look.ink, textStyle: strong),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: look.ink,
        textStyle: strong,
        side: BorderSide(color: look.line),
        shape: round(AppRadius.control),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: chosen(look.onMain, look.mute),
      trackColor: chosen(look.main, look.panel),
      trackOutlineColor: chosen(Colors.transparent, look.mute),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: look.bg,
      surfaceTintColor: Colors.transparent,
      // The page behind has the same colour, dimmed.
      shape: round(18, BorderSide(color: look.thin)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: look.bg,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: look.line,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: raised,
      surfaceTintColor: Colors.transparent,
      shape: round(AppRadius.control),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(raised),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(round(AppRadius.control)),
      ),
    ),
    // Flutter's own track is secondaryContainer, here the bar's own colour: a
    // bar at a tenth looked full.
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: look.main,
      linearTrackColor: look.thin,
    ),
    dividerTheme: DividerThemeData(color: look.thin),
    listTileTheme: ListTileThemeData(iconColor: look.mute),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.fixed,
      backgroundColor: look.ink,
      contentTextStyle: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: look.bg,
      ),
      actionTextColor: look.bg,
      shape: round(AppRadius.control),
      elevation: 0,
      dismissDirection: DismissDirection.horizontal,
    ),
  );
  final text = base.textTheme.apply(
    bodyColor: look.ink,
    displayColor: look.ink,
  );
  return base.copyWith(
    // In the font named as the rest of the text is: the month's name on the
    // map is measured before it is drawn.
    appBarTheme: base.appBarTheme.copyWith(
      titleTextStyle: base.appBarTheme.titleTextStyle?.copyWith(
        fontFamily: text.titleLarge?.fontFamily,
      ),
    ),
    textTheme: text.copyWith(
      bodySmall: text.bodySmall?.copyWith(color: look.mute),
    ),
  );
}
