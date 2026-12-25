import 'package:flutter/material.dart';

import '../utils/contrast.dart';

/// Text on a category block: near-black in light and dark mode alike, since
/// [blockColor] makes every block light.
const Color kBlockInk = Color(0xFF141414);

/// The new look's own colours, one set for dark mode and one for light.
@immutable
class LookColors {
  final Color bg;

  /// Tiles and buttons on [bg].
  final Color panel;
  final Color ink;
  final Color mute;

  /// The edge around the striped block, and [hatch] its stripes.
  final Color line;
  final Color hatch;

  /// Money over the budget or a balance below zero, and money in.
  final Color out;
  final Color income;

  const LookColors({
    required this.bg,
    required this.panel,
    required this.ink,
    required this.mute,
    required this.line,
    required this.hatch,
    required this.out,
    required this.income,
  });

  static const dark = LookColors(
    bg: Color(0xFF0F0F10),
    panel: Color(0xFF1F1F21),
    ink: Color(0xFFFBFBFA),
    mute: Color(0xFFBDBDBA),
    line: Color(0xFF5C5C5A),
    hatch: Color(0xFF232325),
    out: Color(0xFFFF9A86),
    income: Color(0xFF74DEB0),
  );

  static const light = LookColors(
    bg: Color(0xFFFFFFFF),
    panel: Color(0xFFF0F0EE),
    ink: Color(0xFF141414),
    mute: Color(0xFF51514F),
    line: Color(0xFF8B8B88),
    hatch: Color(0xFFECECEA),
    out: Color(0xFFA62A17),
    income: Color(0xFF0A6847),
  );

  static LookColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;
}

/// A category's own colour, lightened until [kBlockInk] on it reads at 7
/// to 1. One that already does stays as it is.
Color blockColor(Color category) => lightenForContrast(category, kBlockInk, 7);
