import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/format.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'space_paint.dart' show PlanetPainter;

/// Someone on the see-saw and what is open between you, above zero.
typedef SeeSawPerson = ({String name, double amount});

/// People who owe you, and people you owe.
const Color kOwesYou = Color(0xFFA7A5FF);
const Color kYouOwe = Color(0xFFF28D7B);

/// How far the beam leans, in degrees, right side down above zero: 16 for
/// everything on one side, held at 11 so that end stays off the ground.
double seeSawTilt(double left, double right) => left + right <= 0
    ? 0
    : ((right - left) / (left + right) * 16).clamp(-11.0, 11.0);

/// Money between people as a see-saw: those who owe you on the left, those
/// you owe on the right, the heavier side down. One row of square blocks
/// sized by amount; with more people, two rows of blocks as wide as their
/// amounts, the smallest ones gathered in "N more". The beam always leans
/// by everyone's money. It settles once from level and never swings. In space
/// everyone is a planet with the name and amount over it, its size by the
/// money on one measure for all of them, in one row or two.
class SeeSaw extends StatelessWidget {
  /// Largest first.
  final List<SeeSawPerson> left;
  final List<SeeSawPerson> right;
  final void Function(String name) onPerson;

  /// "N more": the people are all in the lists below.
  final VoidCallback onMore;

  const SeeSaw({
    super.key,
    required this.left,
    required this.right,
    required this.onPerson,
    required this.onMore,
  });

  static const double _gap = 5;
  static const double _least = 54;
  static const double _most = 124;
  static const double _beam = 8;

  static double _sum(List<SeeSawPerson> side) =>
      side.fold(0.0, (s, p) => s + p.amount);

  /// How many blocks stand side by side in [room].
  static int _across(double room) =>
      math.max(1, ((room + _gap) / (_least + _gap)).floor());

  /// The side of a square for an amount, its area by the money: one measure
  /// for both sides of the beam, the largest at which each fits its [room].
  /// Of [planets] each row has to fit; of blocks, those not in two rows.
  double Function(double amount) _sizes(double room, {required bool planets}) {
    final sides = [
      for (final side in [left, right])
        if (side.isNotEmpty) _rows(side, room),
    ];
    final rows = [
      for (final side in sides)
        if (planets || side.length == 1) ...side,
    ];
    final heaviest = (planets ? rows.expand((r) => r) : [...left, ...right])
        .fold(1.0, (m, p) => math.max(m, p.amount));
    double at(double most, double v) =>
        math.max(_least, most * math.sqrt(v / heaviest));
    bool fits(List<SeeSawPerson> row, double most) =>
        row.fold(-_gap, (s, p) => s + at(most, p.amount) + _gap) <= room;
    // Beside two rows of low blocks a tall square would look like more.
    var most = sides.every((s) => s.length == 1) ? _most : 80.0;
    while (most > _least && !rows.every((r) => fits(r, most))) {
      most -= 2;
    }
    return (v) => at(most, v);
  }

  /// Who stands on one side, the lowest row first: one row while they fit in
  /// [room] side by side, else two, with the smallest amounts as one nameless
  /// "more" where even those are too few.
  static List<List<SeeSawPerson>> _rows(
    List<SeeSawPerson> people,
    double room,
  ) {
    final across = _across(room);
    if (people.length <= across) return [people];
    final shown = people.length <= across * 2 ? people.length : across * 2 - 1;
    final all = [
      ...people.take(shown),
      if (shown < people.length)
        (name: '', amount: _sum(people.sublist(shown))),
    ];
    final below = (all.length / 2).ceil();
    return [all.sublist(0, below), all.sublist(below)];
  }

  /// One side's blocks, standing on the beam between [from] and
  /// [from] + [room], and how high they reach.
  ({List<Widget> blocks, double height}) _side(
    BuildContext context,
    List<SeeSawPerson> people, {
    required bool owesYou,
    required double from,
    required double room,
    required double Function(double amount) sizeOf,
    required double label,
  }) {
    if (people.isEmpty) return (blocks: const [], height: 0);
    final color = owesYou ? kOwesYou : kYouOwe;
    final rows = _rows(people, room), planets = label > 0;
    // One square each while they fit side by side; planets always are.
    final single = rows.length == 1, squares = single || planets;
    final named = rows.expand((r) => r).where((p) => p.name.isNotEmpty).length;
    String spoken(SeeSawPerson p) => p.name.isEmpty
        ? '${people.length - named} more people, in the list below'
        : owesYou
        ? '${p.name} owes you ${fmtMoneyTidy(p.amount)}'
        : 'You owe ${p.name} ${fmtMoneyTidy(p.amount)}';

    final blocks = <Widget>[];
    var up = 0.0;
    for (final row in rows) {
      final gaps = _gap * (row.length - 1);
      final List<double> widths;
      if (squares) {
        widths = [for (final p in row) sizeOf(p.amount)];
      } else {
        final total = row.fold(0.0, (s, p) => s + p.amount);
        final spare = room - gaps - _least * row.length;
        widths = [
          for (final p in row) _least + spare * p.amount / math.max(1, total),
        ];
      }
      // A planet is a little less than its place on the beam, under its words.
      double tall(double w) => planets
          ? label + w * 0.88
          : single
          ? w
          : _least;
      final height = widths.map(tall).reduce(math.max);
      // The left side stands from its outer end inwards, the right side from
      // its own. Planets in a second row lean out further: they start as much
      // further in as there is room for.
      final wide = widths.fold(gaps, (s, w) => s + w);
      final in_ = planets ? math.min(up * 0.2, room - wide) : 0.0;
      var x = owesYou ? from + in_ : from + room - in_;
      for (final (i, p) in row.indexed) {
        final w = widths[i];
        final h = tall(w);
        blocks.add(
          Positioned(
            left: owesYou ? x : x - w,
            bottom: _beam + up,
            width: w,
            height: h,
            child: _PersonBlock(
              color: color,
              name: p.name,
              amount: p.amount,
              spoken: spoken(p),
              planetUnder: label,
              onTap: p.name.isEmpty ? onMore : () => onPerson(p.name),
            ),
          ),
        );
        x += owesYou ? w + _gap : -(w + _gap);
      }
      up += height + (single ? 0 : _gap);
    }
    return (blocks: blocks, height: up);
  }

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final tilt = seeSawTilt(_sum(left), _sum(right)) * math.pi / 180;
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(box.maxWidth, 440.0);
        const edge = 4.0;
        // On the side that is down the blocks lean outwards, by a fifth of
        // their height: they start that far in.
        const lean = 18.0;
        final room = width / 2 - edge - lean - 8;
        // Two lines over a planet.
        final label = look.isSpace
            ? 34.0 *
                  (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(
                    1,
                    1.5,
                  )
            : 0.0;
        final sizeOf = _sizes(room, planets: look.isSpace);
        final l = _side(
          context,
          left,
          owesYou: true,
          from: edge + lean,
          room: room,
          sizeOf: sizeOf,
          label: label,
        );
        final r = _side(
          context,
          right,
          owesYou: false,
          from: width - edge - lean - room,
          room: room,
          sizeOf: sizeOf,
          label: label,
        );
        final high = math.max(60.0, math.max(l.height, r.height));
        // What an end of the beam rises or drops by.
        final swing = width / 2 * math.sin(11 * math.pi / 180);
        const stand = 40.0;
        // The tall side is either down, or up by the lean it is at.
        final top = math.max(
          l.height + width / 2 * math.sin(math.max(0.0, tilt)),
          r.height + width / 2 * math.sin(math.max(0.0, -tilt)),
        );
        final above = math.max(high, top) + 14;
        return Center(
          child: SizedBox(
            width: width,
            height: above + _beam + math.max(stand, swing + 6),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: width / 2 - 20,
                  top: above + _beam - 2,
                  width: 40,
                  height: stand,
                  child: CustomPaint(
                    painter: _StandPainter(
                      look.isSpace ? const Color(0xFF8FA8FF) : look.ink,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: above + _beam,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: tilt),
                    duration: motionDuration(
                      context,
                      const Duration(milliseconds: 900),
                    ),
                    // Slows into its place: no overshoot, no swing back.
                    curve: Curves.easeOutCubic,
                    builder: (_, angle, child) => Transform.rotate(
                      angle: angle,
                      alignment: Alignment.bottomCenter,
                      child: child,
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: edge,
                          right: edge,
                          bottom: 0,
                          height: _beam,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: look.isSpace
                                  ? const Color(0xFFCFDCFF)
                                  : look.ink,
                              borderRadius: BorderRadius.circular(4),
                              boxShadow: look.isSpace
                                  ? const [
                                      BoxShadow(
                                        color: Color(0xB37896FF),
                                        blurRadius: 14,
                                        spreadRadius: 1,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                        ...l.blocks,
                        ...r.blocks,
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The stand under the beam.
class _StandPainter extends CustomPainter {
  final Color color;
  const _StandPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..moveTo(size.width / 2, 0)
      ..lineTo(size.width, size.height - 2)
      ..lineTo(0, size.height - 2)
      ..close(),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_StandPainter old) => old.color != color;
}

/// "JS" for "Jo Shah", "R" for "Ravi".
String initialsOf(String name) => [
  for (final w in name.trim().split(RegExp(r'\s+')).take(2))
    if (w.isNotEmpty) w.characters.first.toUpperCase(),
].join();

/// One person on the beam: the name while it can be read at this width, else
/// the first name, else the initials, over the amount. The lists below the
/// see-saw have every name whole.
class _PersonBlock extends StatelessWidget {
  final Color color;

  /// Empty for the "more" block.
  final String name;
  final double amount;
  final String spoken;

  /// How high the words over the planet are, in space; 0 for a block.
  final double planetUnder;
  final VoidCallback onTap;

  const _PersonBlock({
    required this.color,
    required this.name,
    required this.amount,
    required this.spoken,
    required this.planetUnder,
    required this.onTap,
  });

  bool get _planet => planetUnder > 0;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: spoken,
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      color: _planet ? Colors.transparent : color,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(9),
        bottom: Radius.circular(3),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: _planet
            ? Column(
                children: [
                  SizedBox(
                    height: planetUnder,
                    width: double.infinity,
                    child: _words(context),
                  ),
                  Expanded(
                    child: CustomPaint(
                      size: Size.infinite,
                      painter: PlanetPainter(name, color),
                    ),
                  ),
                ],
              )
            : Padding(padding: const EdgeInsets.all(4), child: _words(context)),
      ),
    ),
  );

  Widget _words(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const least = 11.5;
      final scaler = MediaQuery.textScalerOf(context);
      double sized(double asked, String text, FontWeight weight) {
        final at = scaler.scale(asked);
        final wide = lookNameWidth(context, text, asked, weight: weight);
        return math.min(
          // A line's height is rounded up to a whole pixel.
          math.min(at, (box.maxHeight / 2 - 1) / kLookLine),
          at * box.maxWidth / wide * kLookHair,
        );
      }

      const bold = FontWeight.w600;
      final words = name.isEmpty
          ? ['More']
          : [name, name.trim().split(RegExp(r'\s+')).first];
      final asked = box.maxWidth > 90 ? 16.0 : 13.0;
      final shown = words
          .where((w) => sized(asked, w, FontWeight.w500) >= least)
          .firstOrNull;
      final label = shown ?? initialsOf(name);
      final figure = [fmtMoneyTidy(amount), fmtMoneyCompact(amount)];
      final money =
          figure.where((f) => sized(asked, f, bold) >= least).firstOrNull ??
          figure.last;
      Widget line(String text, FontWeight weight) => Text(
        text,
        maxLines: 1,
        softWrap: false,
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontSize: sized(asked, text, weight),
          height: kLookLine,
          fontWeight: weight,
          letterSpacing: 0,
          color: _planet ? LookColors.of(context).ink : kBlockInk,
        ),
      );
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [line(label, FontWeight.w500), line(money, bold)],
      );
    },
  );
}
