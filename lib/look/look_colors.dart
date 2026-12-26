import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../utils/app_palettes.dart';
import '../utils/contrast.dart';

/// Whether the new look is on, for a tap or a route. Classic where no
/// settings are above [context].
bool isNewLook(BuildContext context) =>
    context.read<SettingsProvider?>()?.isNewLook ?? false;

/// [isNewLook] for a build: it runs again when the look changes.
bool watchNewLook(BuildContext context) =>
    context.select<SettingsProvider?, bool>((s) => s?.isNewLook ?? false);

/// Text on a category block: near-black in light and dark mode alike, since
/// [blockColor] makes every block light.
const Color kBlockInk = Color(0xFF141414);

/// The new look's own colours, one set for dark mode and one for light. The
/// new look's theme carries them; under any other theme [of] picks the set
/// by brightness.
@immutable
class LookColors extends ThemeExtension<LookColors> {
  final Color bg;

  /// Tiles and buttons on [bg].
  final Color panel;
  final Color ink;
  final Color mute;

  /// The edge around the striped block, and [hatch] its stripes.
  final Color line;
  final Color hatch;

  /// The hairline under a row.
  final Color thin;

  /// Money over the budget or a balance below zero, and money in.
  final Color out;
  final Color income;

  /// The main button, the chosen chip and a switch that is on: [ink], or
  /// the accent colour when one was picked in Settings.
  final Color main;
  final Color onMain;

  /// The blue of the star, in space.
  final Color star;

  /// Whether this is space: the one thing to ask before drawing its sky,
  /// planets or glow. True in the Space look, and in Map while the planets
  /// show.
  final bool isSpace;

  /// What a part that covers its whole page paints: [bg], or nothing where
  /// the sky behind the page must show through.
  Color get page => isSpace ? Colors.transparent : bg;

  const LookColors({
    required this.bg,
    required this.panel,
    required this.ink,
    required this.mute,
    required this.line,
    required this.hatch,
    required this.thin,
    required this.out,
    required this.income,
    required this.main,
    required this.onMain,
    this.star = const Color(0xFF9DB4FF),
    this.isSpace = false,
  });

  static const dark = LookColors(
    bg: Color(0xFF0F0F10),
    panel: Color(0xFF1F1F21),
    ink: Color(0xFFFBFBFA),
    mute: Color(0xFFBDBDBA),
    line: Color(0xFF5C5C5A),
    hatch: Color(0xFF232325),
    thin: Color(0xFF303032),
    out: Color(0xFFFF9A86),
    income: Color(0xFF74DEB0),
    main: Color(0xFFFBFBFA),
    onMain: Color(0xFF0F0F10),
  );

  static const light = LookColors(
    bg: Color(0xFFFFFFFF),
    panel: Color(0xFFF0F0EE),
    ink: Color(0xFF141414),
    mute: Color(0xFF51514F),
    line: Color(0xFF8B8B88),
    hatch: Color(0xFFECECEA),
    thin: Color(0xFFDCDCD9),
    out: Color(0xFFA62A17),
    income: Color(0xFF0A6847),
    main: Color(0xFF141414),
    onMain: Color(0xFFFFFFFF),
  );

  /// Space, always dark.
  static const space = LookColors(
    bg: Color(0xFF05060C),
    panel: Color(0xFF1B1F33),
    ink: Color(0xFFFBFBFA),
    mute: Color(0xFFC0C6DD),
    line: Color(0xFF5B678F),
    hatch: Color(0xFF0C1020),
    thin: Color(0xFF232842),
    out: Color(0xFFFF9A86),
    income: Color(0xFF74DEB0),
    main: Color(0xFFFBFBFA),
    onMain: Color(0xFF05060C),
    isSpace: true,
  );

  /// The set for [brightness] with the user's dark theme and accent colour.
  /// The default dark theme is [dark]; any other lends its background,
  /// panels and text. [accent] null leaves [main] in ink. In [space] there is
  /// one set, whatever the brightness and the dark theme.
  factory LookColors.resolve(
    Brightness brightness, {
    AppPalette palette = AppPalette.standard,
    Color? accent,
    bool space = false,
  }) {
    final p = palette.colors;
    final base = space
        ? LookColors.space
        : brightness == Brightness.light
        ? light
        : palette == AppPalette.standard
        ? dark
        : dark.copyWith(
            bg: p.bg,
            panel: p.surface2,
            ink: p.textPrimary,
            mute: p.textSecondary,
            line: p.textMuted,
            hatch: p.surface,
            thin: p.border,
            main: p.textPrimary,
            onMain: p.bg,
          );
    if (accent == null) return base;
    // Pages not redrawn yet write small text in it, on the page or a panel.
    final main = !space && brightness == Brightness.light
        ? darkenForContrast(accent, base.panel, 4.5)
        : lightenForContrast(accent, base.panel, 4.5);
    return base.copyWith(
      main: main,
      onMain:
          contrastRatio(main, kBlockInk) >= contrastRatio(main, Colors.white)
          ? kBlockInk
          : Colors.white,
    );
  }

  static LookColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<LookColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  @override
  LookColors copyWith({
    Color? bg,
    Color? panel,
    Color? ink,
    Color? mute,
    Color? line,
    Color? hatch,
    Color? thin,
    Color? out,
    Color? income,
    Color? main,
    Color? onMain,
    Color? star,
  }) => LookColors(
    bg: bg ?? this.bg,
    panel: panel ?? this.panel,
    ink: ink ?? this.ink,
    mute: mute ?? this.mute,
    line: line ?? this.line,
    hatch: hatch ?? this.hatch,
    thin: thin ?? this.thin,
    out: out ?? this.out,
    income: income ?? this.income,
    main: main ?? this.main,
    onMain: onMain ?? this.onMain,
    star: star ?? this.star,
    isSpace: isSpace,
  );

  @override
  LookColors lerp(LookColors? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return LookColors(
      bg: mix(bg, other.bg),
      panel: mix(panel, other.panel),
      ink: mix(ink, other.ink),
      mute: mix(mute, other.mute),
      line: mix(line, other.line),
      hatch: mix(hatch, other.hatch),
      thin: mix(thin, other.thin),
      out: mix(out, other.out),
      income: mix(income, other.income),
      main: mix(main, other.main),
      onMain: mix(onMain, other.onMain),
      star: mix(star, other.star),
      isSpace: t < 0.5 ? isSpace : other.isSpace,
    );
  }

  List<Color> get _all => [
    bg, panel, ink, mute, line, hatch, thin, out, income, main, onMain, star, //
  ];

  // By value, as AppColors: a theme rebuilt with equal colours must equal
  // the one before.
  @override
  bool operator ==(Object other) =>
      other is LookColors &&
      other.isSpace == isSpace &&
      Iterable<int>.generate(
        _all.length,
      ).every((i) => _all[i] == other._all[i]);

  @override
  int get hashCode => Object.hashAll([..._all, isSpace]);
}

/// A category's own colour, lightened until [kBlockInk] on it reads at 7
/// to 1. One that already does stays as it is.
Color blockColor(Color category) => lightenForContrast(category, kBlockInk, 7);
