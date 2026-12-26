import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/transaction.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'space_paint.dart';

// What the pages both looks share ask for in space (LookColors.isSpace), and
// never in the map look or Classic. A screen reader never hears it.

/// The sky behind a whole page, painted over LookColors.bg and under all of
/// the page.
CustomPainter? spaceSky(BuildContext context) => SkyPainter();

/// [category] as its planet [size] square, in place of its icon on its
/// colour. The icon goes round it where [withIcon], on a small moon.
Widget spaceCategoryPicture(
  BuildContext context,
  TxCategory category, {
  required double size,
  bool withIcon = false,
}) => CustomPaint(
  size: Size.square(size),
  painter: PlanetPainter(
    category.id,
    blockColor(category.color),
    icon: withIcon ? category.icon : null,
  ),
);

/// One day of a grid, filling its cell under the number and the amount,
/// which stay and are then in LookColors.ink. [share] is 0 for a day with
/// nothing, 1 for the one that cost most.
Widget spaceDayPicture(BuildContext context, {required double share}) =>
    CustomPaint(painter: DayStarPainter(share));

/// [words] over a day's [picture], alone without one.
Widget lookDayWords(Widget? picture, Widget words) => picture == null
    ? words
    : Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(child: picture),
          words,
        ],
      );

/// What a page is about, as a small picture beside its figure in space.
@immutable
class LookArt {
  final CustomPainter Function() painter;

  const LookArt._(this.painter);

  /// The star, or the dark one with a burning ring for a [balance] below
  /// zero.
  LookArt.star([double balance = 0])
    : painter = (() => SpacePicturePainter(balance < 0 ? 'ember' : 'star'));

  /// The star with its planets: a stretch of time.
  static const system = LookArt._(_system);
  static CustomPainter _system() => SpacePicturePainter('system');

  /// A bill on its way.
  static const comet = LookArt._(CometPainter.new);

  /// The planet of anything with an [id] and a [color].
  LookArt.planet(String id, Color color)
    : painter = (() => PlanetPainter(id, color, share: 0.86));

  LookArt.category(TxCategory c) : this.planet(c.id, blockColor(c.color));
}

/// [child], whose words are [wide] across and [tall] high from its top left
/// corner, with [art] in the room at their right: never under a word, and
/// gone where there is no room. The same widgets in every look: a field can
/// be among the words.
class LookBeside extends StatelessWidget {
  final LookArt? art;
  final double wide;
  final double tall;
  final Widget child;

  const LookBeside({
    super.key,
    required this.art,
    required this.wide,
    required this.tall,
    required this.child,
  });

  /// The pages whose picture has come up. A list builds its top anew when it
  /// is scrolled back to: the picture then stands there.
  static final _up = Expando<bool>();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final art = LookColors.of(context).isSpace ? this.art : null;
      // How much of it is past the page's right edge: nothing beside a
      // cutout or the phone's own buttons, where the page ends before that.
      final over = View.of(context).viewPadding.right > 0 ? 0.0 : 0.12;
      final side = math.min(
        math.min(120.0, tall + 2),
        (box.maxWidth - wide - 6) / (1 - over),
      );
      final shows = art != null && side >= 44;
      final page = ModalRoute.of(context) ?? context;
      final up = _up[page] ?? false;
      if (shows) _up[page] = true;
      return Stack(
        clipBehavior: Clip.none,
        fit: StackFit.passthrough,
        children: [
          Positioned(
            top: 0,
            right: -side * over,
            child: !shows
                ? const SizedBox.shrink()
                : IgnorePointer(
                    child: ExcludeSemantics(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: up ? 1 : 0, end: 1),
                        duration: motionDuration(
                          context,
                          const Duration(milliseconds: 700),
                        ),
                        curve: Curves.easeOutCubic,
                        builder: (_, t, child) => Opacity(
                          opacity: t,
                          child: Transform.scale(
                            scale: 0.86 + 0.14 * t,
                            child: child,
                          ),
                        ),
                        child: CustomPaint(
                          size: Size.square(side),
                          painter: art.painter(),
                        ),
                      ),
                    ),
                  ),
          ),
          child,
        ],
      );
    },
  );
}
