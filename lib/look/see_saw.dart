import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/format.dart';
import '../widgets/motion.dart';
import 'look_colors.dart';
import 'look_parts.dart';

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
/// by everyone's money. It settles once from level and never swings.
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
  double Function(double amount) _sizes(double room) {
    final heaviest = [
      ...left,
      ...right,
    ].fold(1.0, (m, p) => math.max(m, p.amount));
    double at(double most, double v) =>
        math.max(_least, most * math.sqrt(v / heaviest));
    bool fits(List<SeeSawPerson> side, double most) =>
        side.fold(-_gap, (s, p) => s + at(most, p.amount) + _gap) <= room;
    final singles = [
      for (final side in [left, right])
        if (side.length <= _across(room)) side,
    ];
    // Beside two rows of low blocks a tall square would look like more.
    var most = singles.length < 2 ? 80.0 : _most;
    while (most > _least && !singles.every((s) => fits(s, most))) {
      most -= 2;
    }
    return (v) => at(most, v);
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
  }) {
    if (people.isEmpty) return (blocks: const [], height: 0);
    final color = owesYou ? kOwesYou : kYouOwe;
    final across = _across(room);
    // One square each while they fit side by side.
    final single = people.length <= across;
    final rows = <List<({String label, String spoken, double amount})>>[];
    ({String label, String spoken, double amount}) of(SeeSawPerson p) => (
      label: p.name,
      spoken: owesYou
          ? '${p.name} owes you ${fmtMoneyTidy(p.amount)}'
          : 'You owe ${p.name} ${fmtMoneyTidy(p.amount)}',
      amount: p.amount,
    );
    if (single) {
      rows.add([for (final p in people) of(p)]);
    } else {
      final shown = people.length <= across * 2
          ? people.length
          : across * 2 - 1;
      final all = [
        for (final p in people.take(shown)) of(p),
        if (shown < people.length)
          (
            label: '',
            spoken: '${people.length - shown} more people, in the list below',
            amount: _sum(people.sublist(shown)),
          ),
      ];
      final below = (all.length / 2).ceil();
      rows
        ..add(all.sublist(0, below))
        ..add(all.sublist(below));
    }

    final blocks = <Widget>[];
    var up = 0.0;
    for (final row in rows) {
      final gaps = _gap * (row.length - 1);
      final List<double> widths;
      if (single) {
        widths = [for (final p in people) sizeOf(p.amount)];
      } else {
        final total = row.fold(0.0, (s, p) => s + p.amount);
        final spare = room - gaps - _least * row.length;
        widths = [
          for (final p in row) _least + spare * p.amount / math.max(1, total),
        ];
      }
      final height = single ? widths.reduce(math.max) : _least;
      // The left side stands from its outer end inwards, the right side from
      // its own.
      var x = owesYou ? from : from + room;
      for (final (i, p) in row.indexed) {
        final w = widths[i];
        final h = single ? w : _least;
        blocks.add(
          Positioned(
            left: owesYou ? x : x - w,
            bottom: _beam + up,
            width: w,
            height: h,
            child: _PersonBlock(
              color: color,
              name: p.label,
              amount: p.amount,
              spoken: p.spoken,
              onTap: p.label.isEmpty ? onMore : () => onPerson(p.label),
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
        final sizeOf = _sizes(room);
        final l = _side(
          context,
          left,
          owesYou: true,
          from: edge + lean,
          room: room,
          sizeOf: sizeOf,
        );
        final r = _side(
          context,
          right,
          owesYou: false,
          from: width - edge - lean - room,
          room: room,
          sizeOf: sizeOf,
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
                  child: CustomPaint(painter: _StandPainter(look.ink)),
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
                              color: look.ink,
                              borderRadius: BorderRadius.circular(4),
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
  final VoidCallback onTap;

  const _PersonBlock({
    required this.color,
    required this.name,
    required this.amount,
    required this.spoken,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: spoken,
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      color: color,
      borderRadius: const BorderRadius.vertical(
        top: Radius.circular(9),
        bottom: Radius.circular(3),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: LayoutBuilder(
            builder: (context, box) {
              const least = 11.5;
              final scaler = MediaQuery.textScalerOf(context);
              double sized(double asked, String text, FontWeight weight) {
                final at = scaler.scale(asked);
                final wide = lookNameWidth(
                  context,
                  text,
                  asked,
                  weight: weight,
                );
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
                  figure
                      .where((f) => sized(asked, f, bold) >= least)
                      .firstOrNull ??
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
                  color: kBlockInk,
                ),
              );
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [line(label, FontWeight.w500), line(money, bold)],
              );
            },
          ),
        ),
      ),
    ),
  );
}
