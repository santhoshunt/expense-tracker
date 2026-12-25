import 'dart:math' as math;

import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/transaction.dart';
import 'look_colors.dart';
import 'look_theme.dart';

/// A line's height as a multiple of its font size, set on the text itself
/// so what fits can be worked out.
const double kLookLine = 1.2;

/// The space at each side of a page's own content.
const double kLookSide = 16;

/// The room [text] takes in [style], no wider than [width], drawn as a
/// [Text] here would be.
Size lookTextSize(
  BuildContext context,
  String text,
  TextStyle style, {
  double width = double.infinity,
}) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: width);
  final size = painter.size;
  painter.dispose();
  return size;
}

/// The smallest a name on a block or tile is drawn.
const double kLeastName = 12;

/// How wide [label] is at [size], on one line or on the best [two]. One
/// word never takes two, or it would break inside.
double lookNameWidth(
  BuildContext context,
  String label,
  double size, {
  bool two = false,
  FontWeight weight = FontWeight.w500,
}) {
  double wide(String text) => lookTextSize(
    context,
    text,
    TextStyle(fontSize: size, fontWeight: weight, letterSpacing: 0),
  ).width;
  final words = label.split(' ');
  if (!two || words.length < 2) return wide(label);
  return [
    for (var i = 1; i < words.length; i++)
      wide('${words.take(i).join(' ')}\n${words.skip(i).join(' ')}'),
  ].reduce(math.min);
}

/// A hair under the full width, so rounding never breaks a word after all.
const double kLookHair = 0.98;

/// The size a name takes in [room], and on how many lines: as large as the
/// text setting asks, smaller rather than cut or broken inside a word, down
/// to [least]. Still too wide there, it ends in dots.
({double size, int lines}) fitLookName(
  BuildContext context,
  String label, {
  required double size,
  required Size room,
  FontWeight weight = FontWeight.w500,
  double least = kLeastName,
}) {
  final asked = MediaQuery.textScalerOf(context).scale(size);
  double fitting({required bool two}) =>
      asked *
      math.min(
        1.0,
        room.width /
            lookNameWidth(context, label, size, two: two, weight: weight) *
            kLookHair,
      );
  final one = fitting(two: false);
  final two = math.min(fitting(two: true), room.height / (kLookLine * 2));
  return label.contains(' ') && two >= least && two > one
      ? (size: two, lines: 2)
      : (size: math.max(least, one), lines: 1);
}

/// "Food" for "Food & Dining", where no other category of its kind would
/// read the same: the name on tiles and the button on a payment's row.
String shortCategoryName(TxCategory c) {
  String cut(String label) => label.split(RegExp(' (&|/|and) ')).first.trim();
  final short = cut(c.label);
  return short.isEmpty ||
          allCategories.any(
            (o) => o.id != c.id && o.type == c.type && cut(o.label) == short,
          )
      ? c.label
      : short;
}

/// Which way the money of a transfer category goes; null for any other,
/// whose side its page or row already says.
String? moneyWay(TxCategory c) => !c.isTransfer
    ? null
    : c.type == TxType.income
    ? 'money in'
    : 'money out';

/// [c] named in full, with [moneyWay]: "Refund" and "To savings" alone do
/// not say which way they go.
String categoryWords(TxCategory c) => [c.label, ?moneyWay(c)].join(', ');

/// A rounded, filled button that reads as one thing to a screen reader: a
/// block of the map, a tile, a box.
class LookBlock extends StatelessWidget {
  final Color color;
  final String label;
  final VoidCallback? onTap;
  final bool? selected;
  final Widget child;

  const LookBlock({
    super.key,
    required this.color,
    required this.label,
    required this.onTap,
    required this.child,
    this.selected,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    enabled: onTap != null,
    selected: selected,
    label: label,
    // excludeSemantics drops the InkWell's own tap action, so it is here.
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      color: color,
      borderRadius: BorderRadius.circular(kLookRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: child),
    ),
  );
}

/// Diagonal stripes behind a 2dp edge, dashed or solid: what is still
/// yours to spend.
class HatchPainter extends CustomPainter {
  final Color stripe;
  final Color edge;
  final bool dashed;

  const HatchPainter({
    required this.stripe,
    required this.edge,
    required this.dashed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 4 || size.height < 4) return;
    final outline = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(1),
      const Radius.circular(kLookRadius),
    );
    canvas
      ..save()
      ..clipRRect(outline);
    // Bands 8dp wide, 8dp apart, measured across the diagonal.
    final step = 16 * math.sqrt2;
    // One path for the bands and one for the dashes: this repaints on every
    // frame while the month plays.
    final bands = Path();
    for (var x = 0.0; x < size.width + size.height; x += step) {
      bands
        ..moveTo(x + 8, -8)
        ..lineTo(x - size.height - 8, size.height + 8);
    }
    canvas
      ..drawPath(
        bands,
        Paint()
          ..color = stripe
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8,
      )
      ..restore();

    final pen = Paint()
      ..color = edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    if (!dashed) return canvas.drawRRect(outline, pen);
    final dashes = Path();
    for (final side in (Path()..addRRect(outline)).computeMetrics()) {
      for (var at = 0.0; at < side.length; at += 10) {
        dashes.addPath(side.extractPath(at, at + 6), Offset.zero);
      }
    }
    canvas.drawPath(dashes, pen);
  }

  @override
  bool shouldRepaint(HatchPainter old) =>
      old.stripe != stripe || old.edge != edge || old.dashed != dashed;
}

/// What every page of the new look stands on.
class LookBackground extends StatelessWidget {
  final Widget child;

  const LookBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) =>
      ColoredBox(color: LookColors.of(context).bg, child: child);
}

/// A page's top: its name, large, a back arrow when it opened over another,
/// and up to three named buttons.
class LookHeader extends StatelessWidget {
  final String title;

  /// Null on a page of the bar below, which has nothing to go back to.
  final VoidCallback? onBack;
  final List<Widget> actions;

  /// In the title's place.
  final Widget? lead;

  const LookHeader({
    super.key,
    required this.title,
    this.onBack,
    this.actions = const [],
    this.lead,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      ),
      child: SafeArea(
        bottom: false,
        // It shares one line with the buttons, so it grows only so far, as
        // an app bar's title does.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                onBack == null ? kLookSide : 6,
                6,
                10,
                6,
              ),
              child: Row(
                spacing: 6,
                children: [
                  if (onBack case final back?)
                    IconButton(
                      tooltip: 'Back',
                      color: look.ink,
                      icon: const Icon(Icons.chevron_left, size: 28),
                      onPressed: back,
                    ),
                  Expanded(
                    child:
                        lead ??
                        Semantics(
                          header: true,
                          child: _FittedTitle(title, look.ink),
                        ),
                  ),
                  // A narrow page keeps a third of itself for the name: the
                  // buttons' words shrink, never the buttons' height.
                  if (actions.isNotEmpty)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * 0.64,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 6,
                        children: [
                          for (final a in actions)
                            a is LookButton ? Flexible(child: a) : a,
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A page's name: smaller before it is cut, down to 18.
class _FittedTitle extends StatelessWidget {
  final String title;
  final Color ink;

  const _FittedTitle(this.title, this.ink);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final style = TextStyle(
        fontSize: 25,
        height: kLookLine,
        fontWeight: FontWeight.w600,
        color: ink,
      );
      final wide = lookTextSize(context, title, style).width;
      final asked = MediaQuery.textScalerOf(context).scale(25);
      return Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler: TextScaler.noScaling,
        style: style.copyWith(
          fontSize: math.max(
            math.min(18, asked),
            asked * math.min(1.0, box.maxWidth / wide * kLookHair),
          ),
        ),
      );
    },
  );
}

/// A whole page: its header, a scrolling [body], and buttons held at the
/// bottom, above the keyboard. A toast shows over the buttons, never on
/// them.
class LookPage extends StatelessWidget {
  final String title;
  final List<Widget> actions;
  final Widget body;
  final List<Widget> dock;

  /// The back arrow's own action; a plain pop when null.
  final VoidCallback? onBack;

  const LookPage({
    super.key,
    required this.title,
    this.actions = const [],
    required this.body,
    this.dock = const [],
    this.onBack,
  });

  @override
  Widget build(BuildContext context) => LookBackground(
    child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LookHeader(
            title: title,
            onBack: onBack ?? () => Navigator.maybePop(context),
            actions: actions,
          ),
          // Clear of the phone's own buttons; nothing to add over a dock.
          Expanded(child: SafeArea(top: false, child: body)),
        ],
      ),
      bottomNavigationBar: dock.isEmpty ? null : LookDock(children: dock),
    ),
  );
}

/// The buttons held at a page's bottom, the main one last.
class LookDock extends StatelessWidget {
  final List<Widget> children;

  const LookDock({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return ColoredBox(
      color: LookColors.of(context).bg,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          12,
          8 +
              (keyboard > 0
                  ? keyboard
                  : MediaQuery.viewPaddingOf(context).bottom),
        ),
        // Several share the row: past this only the short words would grow.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: children.length > 1 ? 1.2 : double.infinity,
          child: Row(
            spacing: 6,
            children: [for (final c in children) Expanded(child: c)],
          ),
        ),
      ),
    );
  }
}

/// A button with a word on it: the page's [main] action filled, any other
/// on a panel. A long word shrinks rather than wraps.
class LookButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool main;

  /// What a screen reader hears, when the word alone does not say it.
  final String? spoken;

  const LookButton(
    this.label, {
    super.key,
    required this.onTap,
    this.main = false,
    this.spoken,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final color = onTap == null
        ? look.mute
        : main
        ? look.onMain
        : look.ink;
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: spoken ?? label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: main && onTap != null ? look.main : look.panel,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: main ? FontWeight.w600 : FontWeight.w500,
                      color: color,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A choice among several: filled while [on].
class LookChip extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final Widget? leading;
  final String? spoken;

  /// Outlined: a category still to be looked at.
  final bool outlined;

  /// The room at each end of its words.
  static const double side = 13;

  const LookChip(
    this.label, {
    super.key,
    this.on = false,
    required this.onTap,
    this.leading,
    this.spoken,
    this.outlined = false,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Semantics(
      container: true,
      button: true,
      selected: on,
      enabled: onTap != null,
      label: spoken ?? label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: on ? look.main : look.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: outlined && !on
              ? BorderSide(color: look.ink, width: 1.5)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: side,
                vertical: 8,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 6,
                children: [
                  ?leading,
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                        color: on ? look.onMain : look.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A few choices side by side, equally wide, with [end] after them at its own
/// width. Where a word would break inside its share, each takes the width it
/// needs, on as many lines as that is.
class LookChoices extends StatelessWidget {
  final List<LookChip> chips;
  final LookChip? end;

  /// Where they stand on more than one line.
  final WrapAlignment alignment;

  const LookChoices(
    this.chips, {
    super.key,
    this.end,
    this.alignment = WrapAlignment.start,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 6.0;
      double wide(LookChip c) =>
          lookNameWidth(
                context,
                c.label,
                15,
                two: true,
                weight: FontWeight.w600,
              ) /
              kLookHair +
          LookChip.side * 2;
      final after = switch (end) {
        null => 0.0,
        final end => math.max(48.0, wide(end)) + gap,
      };
      final share =
          (box.maxWidth - after - gap * (chips.length - 1)) / chips.length;
      return chips.every((c) => wide(c) <= share)
          ? Row(
              spacing: gap,
              children: [
                for (final c in chips) Expanded(child: c),
                ?end,
              ],
            )
          : Wrap(
              spacing: gap,
              runSpacing: gap,
              alignment: alignment,
              children: [...chips, ?end],
            );
    },
  );
}

/// A part of a page: its name with a figure at the end, then its lines.
class LookSection extends StatelessWidget {
  final String title;
  final String trailing;
  final Widget? action;
  final List<Widget> children;

  const LookSection({
    super.key,
    this.title = '',
    this.trailing = '',
    this.action,
    required this.children,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(kLookSide, 18, kLookSide, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          LookHeading(title: title, trailing: trailing, action: action),
        ...children,
      ],
    ),
  );
}

/// A section's name, with a muted figure or a button at its end.
class LookHeading extends StatelessWidget {
  final String title;
  final String trailing;
  final Widget? action;

  const LookHeading({
    super.key,
    required this.title,
    this.trailing = '',
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    // The name keeps at least half the line.
    Widget end(Widget child) => ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.45,
      ),
      child: child,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      // In large text the end goes on a line of its own, rather than leave
      // the name so little that it breaks inside a word.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: look.ink,
              ),
            ),
          ),
          if (trailing.isNotEmpty)
            end(
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  trailing,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: look.mute,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          if (action case final action?) end(action),
        ],
      ),
    );
  }
}

/// One line of a list: what it is, a line saying more, and what stands at
/// its end. An off line keeps its words and says why it is off in [sub].
class LookLine extends StatelessWidget {
  final String title;
  final String sub;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Opens something: an arrow at the end.
  final bool opens;

  const LookLine({
    super.key,
    required this.title,
    this.sub = '',
    this.leading,
    this.trailing,
    this.onTap,
    this.opens = false,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final off = onTap == null && opens;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: look.thin)),
      ),
      child: Row(
        spacing: 10,
        children: [
          ?leading,
          Expanded(
            child: Semantics(
              button: onTap != null || opens,
              enabled: opens ? !off : null,
              child: InkWell(
                onTap: onTap,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 62),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w500,
                            color: off ? look.mute : look.ink,
                          ),
                        ),
                        if (sub.isNotEmpty)
                          Text(
                            sub,
                            style: TextStyle(fontSize: 14, color: look.mute),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
          if (opens && !off && trailing == null)
            Icon(Icons.chevron_right, color: look.mute),
        ],
      ),
    );
  }
}

/// How much of something is used, in [color]; what is left of it striped with
/// [rest], as the map draws what is still yours.
class LookBar extends StatelessWidget {
  /// 0 to 1.
  final double share;
  final Color color;
  final bool rest;

  const LookBar({
    super.key,
    required this.share,
    required this.color,
    this.rest = false,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: CustomPaint(
          size: const Size(double.infinity, 8),
          painter: _BarPainter(
            share: share.isFinite ? share.clamp(0.0, 1.0) : 0,
            color: color,
            track: look.panel,
            stripe: rest ? look.line : null,
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  final double share;
  final Color color;
  final Color track;
  final Color? stripe;

  const _BarPainter({
    required this.share,
    required this.color,
    required this.track,
    required this.stripe,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = track;
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4)),
      )
      ..drawRect(Offset.zero & size, paint);
    if (stripe case final stripe?) {
      final pen = Paint()
        ..color = stripe
        ..strokeWidth = 2;
      for (var x = 0.0; x < size.width + size.height; x += 6) {
        canvas.drawLine(
          Offset(x, 0),
          Offset(x - size.height, size.height),
          pen,
        );
      }
    }
    if (share > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, math.max(3, size.width * share), size.height),
        paint..color = color,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.share != share ||
      old.color != color ||
      old.track != track ||
      old.stripe != stripe;
}

/// A line of a list with a figure at its end, and a button of its own after
/// it. In large text or on a narrow phone the two go under the words.
class LookMoneyLine extends StatelessWidget {
  final String title;
  final String sub;
  final Widget? leading;

  /// Under the words: a [LookBar].
  final Widget? bar;
  final String figure;

  /// Red, or green, for a figure that is not plain.
  final Color? figureColor;
  final bool struck;
  final Widget? button;
  final VoidCallback? onTap;

  const LookMoneyLine({
    super.key,
    required this.title,
    this.sub = '',
    this.leading,
    this.bar,
    this.figure = '',
    this.figureColor,
    this.struck = false,
    this.button,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final width = MediaQuery.sizeOf(context).width / scale;
    final stacked = width < (button == null ? 240 : 330);
    final money = figure.isEmpty
        ? null
        : FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              figure,
              maxLines: 1,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: struck ? look.mute : figureColor ?? look.ink,
                decoration: struck ? TextDecoration.lineThrough : null,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );
    final words = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w500,
            color: struck ? look.mute : look.ink,
          ),
        ),
        if (sub.isNotEmpty)
          Text(sub, style: TextStyle(fontSize: 14, color: look.mute)),
        ?bar,
      ],
    );
    Widget tap(Widget child) => Semantics(
      button: onTap != null ? true : null,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 62),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: child,
          ),
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: look.thin)),
      ),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                tap(
                  Row(
                    spacing: 10,
                    children: [
                      ?leading,
                      Expanded(child: words),
                    ],
                  ),
                ),
                if (money != null || button != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      spacing: 10,
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: money,
                          ),
                        ),
                        if (button case final button?)
                          Flexible(
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: button,
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            )
          : Row(
              spacing: 10,
              children: [
                Expanded(
                  child: tap(
                    Row(
                      spacing: 10,
                      children: [
                        ?leading,
                        Expanded(child: words),
                        if (money != null)
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 130),
                            child: money,
                          ),
                      ],
                    ),
                  ),
                ),
                if (button case final button?)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 130),
                    child: button,
                  ),
              ],
            ),
    );
  }
}

/// A line with a switch at its end; a tap anywhere on it turns it.
class LookSwitchLine extends StatelessWidget {
  final String title;
  final String sub;
  final bool on;
  final ValueChanged<bool> onChanged;

  const LookSwitchLine({
    super.key,
    required this.title,
    this.sub = '',
    required this.on,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: LookLine(
      title: title,
      sub: sub,
      onTap: () => onChanged(!on),
      trailing: Switch(value: on, onChanged: onChanged),
    ),
  );
}

/// Words of a page's own: what a section is, or how a figure is made up.
class LookNote extends StatelessWidget {
  final String text;

  const LookNote(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      text,
      style: TextStyle(fontSize: 15, color: LookColors.of(context).mute),
    ),
  );
}

/// Opens the page called [name]. Already on top, it opens again in its own
/// place, so a widget tapped twice needs one Back.
void openLookPage(BuildContext context, String name, WidgetBuilder builder) {
  final navigator = Navigator.of(context);
  Route<dynamic>? top;
  // Stopping at once reads the top route without popping.
  navigator.popUntil((r) {
    top = r;
    return true;
  });
  final route = MaterialPageRoute<void>(
    // Not a route's name: Flutter reads that as an address.
    settings: RouteSettings(arguments: name),
    builder: builder,
  );
  top?.settings.arguments == name
      ? navigator.pushReplacement(route)
      : navigator.push(route);
}

/// In place of a page about something that is gone, deleted or merged: it
/// takes its route away, under whatever is open on top.
class LookGone extends StatefulWidget {
  const LookGone({super.key});

  @override
  State<LookGone> createState() => _LookGoneState();
}

class _LookGoneState extends State<LookGone> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || route.isFirst || !route.isActive) return;
      final navigator = Navigator.of(context);
      route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
    });
    // Under an opaque page nothing else asks for a frame.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) =>
      const LookBackground(child: SizedBox.expand());
}

/// One thing a payment has: its name over its value, on a panel. [open]
/// while its fields show below; off without [onTap].
class LookBox extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback? onTap;
  final Widget? leading;
  final bool? open;

  const LookBox({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.leading,
    this.open,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Semantics(
      expanded: open,
      child: LookBlock(
        color: look.panel,
        label: '$label, $value',
        onTap: onTap,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: open == true ? Border.all(color: look.ink, width: 2) : null,
            borderRadius: BorderRadius.circular(kLookRadius),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: look.mute),
                  ),
                  Row(
                    spacing: 7,
                    children: [
                      ?leading,
                      Expanded(
                        child: Text(
                          value,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            height: kLookLine,
                            fontWeight: FontWeight.w500,
                            color: onTap == null ? look.mute : look.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A field that looks like a [LookBox]: its name always above what is in it.
InputDecoration lookBoxField(
  BuildContext context, {
  required String label,
  String? hint,
}) {
  final look = LookColors.of(context);
  // Not an outline, which would lift the name onto the panel's edge.
  UnderlineInputBorder edge(BorderSide side) => UnderlineInputBorder(
    borderRadius: BorderRadius.circular(kLookRadius),
    borderSide: side,
  );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    hintStyle: TextStyle(color: look.mute, fontWeight: FontWeight.w400),
    floatingLabelBehavior: FloatingLabelBehavior.always,
    labelStyle: TextStyle(fontSize: 18, color: look.mute),
    contentPadding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
    border: edge(BorderSide.none),
    enabledBorder: edge(BorderSide.none),
    focusedBorder: edge(BorderSide(color: look.ink, width: 2)),
  );
}

/// The large figure at a page's top, with a line under it.
class LookFigure extends StatelessWidget {
  final String figure;
  final String sub;

  /// The figure is below zero or over a limit.
  final bool bad;

  const LookFigure({
    super.key,
    required this.figure,
    required this.sub,
    this.bad = false,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kLookSide),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              figure,
              maxLines: 1,
              style: lookFigureStyle(bad ? look.out : look.ink),
            ),
          ),
          if (sub.isNotEmpty)
            Text(
              sub,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: look.mute,
              ),
            ),
        ],
      ),
    );
  }
}

TextStyle lookFigureStyle(Color color) => TextStyle(
  fontSize: 54,
  height: 1.08,
  fontWeight: FontWeight.w700,
  letterSpacing: -1.8,
  color: color,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// A category's mark on a row: its icon on its colour. While [checked] is
/// set the row is being chosen: a tick on ink, or an empty panel.
class CategoryMark extends StatelessWidget {
  final TxCategory category;
  final double size;
  final bool? checked;

  /// In place of the category's own, as a linked refund shows.
  final IconData? icon;

  const CategoryMark(
    this.category, {
    super.key,
    this.size = 38,
    this.checked,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: switch (checked) {
          true => look.main,
          false => look.panel,
          null => blockColor(category.color),
        },
        border: checked == false ? Border.all(color: look.line) : null,
        borderRadius: BorderRadius.circular(kLookRadius),
      ),
      child: switch (checked) {
        true => Icon(Icons.check, size: size * 0.6, color: look.onMain),
        false => null,
        null => Icon(
          icon ?? category.icon,
          size: size * 0.55,
          color: kBlockInk,
        ),
      },
    );
  }
}

/// Categories as tiles in their own colours, four to a row, fewer for large
/// text; a tap answers with one. [selected] is ringed.
class CategoryTiles extends StatelessWidget {
  final List<TxCategory> categories;
  final String? selected;
  final ValueChanged<TxCategory> onPick;

  /// What a tap does, before the category's name for a screen reader.
  final String? action;

  /// Shows this many tiles, the last one opening the rest; all when null.
  final int? most;
  final VoidCallback? onMore;

  const CategoryTiles({
    super.key,
    required this.categories,
    required this.onPick,
    this.selected,
    this.action,
    this.most,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final look = LookColors.of(context);
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      const gap = 6.0;
      final columns = (box.maxWidth / (76 * math.max(1, scale))).floor().clamp(
        2,
        4,
      );
      final width = (box.maxWidth - gap * (columns - 1)) / columns;
      // Whole rows: no tile alone on a line of its own.
      final room = switch (most) {
        null => categories.length,
        final most => math.max(columns, most - most % columns),
      };
      final cut = onMore != null && categories.length > room;
      final shown = cut ? categories.take(room - 1) : categories;
      // Which way a transfer goes takes a line of its own under the name.
      final way = shown.any((c) => c.isTransfer)
          ? 15.0 * math.max(1.0, scale)
          : 0.0;
      final height = 44.0 + 24.0 * math.max(1.0, scale) + way;

      Widget tile({
        required Color color,
        required Color ink,
        required IconData icon,
        required String name,
        required String label,
        required VoidCallback onTap,
        String? under,
        bool ringed = false,
      }) => SizedBox(
        width: width,
        height: height,
        child: LookBlock(
          color: color,
          label: label,
          selected: ringed ? true : null,
          onTap: onTap,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: ringed ? Border.all(color: look.ink, width: 3) : null,
              borderRadius: BorderRadius.circular(kLookRadius),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(9, 8, 7, 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 22, color: ink),
                  const Spacer(),
                  for (final (words, size, weight, room) in [
                    (name, 14.0, FontWeight.w600, height - 39 - way),
                    if (under != null) (under, 12.0, FontWeight.w500, way),
                  ])
                    Builder(
                      builder: (context) {
                        final fit = fitLookName(
                          context,
                          words,
                          size: size,
                          weight: weight,
                          room: Size(width - 16, room),
                          least: 10.5,
                        );
                        return Text(
                          words,
                          maxLines: fit.lines,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            fontSize: fit.size,
                            height: kLookLine,
                            fontWeight: weight,
                            letterSpacing: 0,
                            color: ink,
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      );

      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final c in shown)
            tile(
              color: blockColor(c.color),
              ink: kBlockInk,
              icon: c.icon,
              name: shortCategoryName(c),
              under: moneyWay(c),
              label: action == null
                  ? categoryWords(c)
                  : '$action ${categoryWords(c)}',
              onTap: () => onPick(c),
              ringed: c.id == selected,
            ),
          if (cut)
            tile(
              color: look.panel,
              ink: look.ink,
              icon: Icons.grid_view_outlined,
              name: 'All ${categories.length}',
              label: 'All ${categories.length} categories',
              onTap: onMore!,
            ),
        ],
      );
    },
  );
}

/// Tiles in a sheet under [title]; null when it closed without a pick.
/// Those that only move money stand apart, under their own heading.
Future<TxCategory?> pickCategoryTile(
  BuildContext context, {
  required String title,
  String? note,
  required List<TxCategory> categories,
  String? selected,
}) => showModalBottomSheet<TxCategory>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) {
    final look = LookColors.of(ctx);
    final spend = [
      for (final c in categories)
        if (!c.isTransfer) c,
    ];
    final moves = [
      for (final c in categories)
        if (c.isTransfer) c,
    ];
    Widget tiles(List<TxCategory> list) => CategoryTiles(
      categories: list,
      selected: selected,
      onPick: (c) => Navigator.pop(ctx, c),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: look.ink,
              ),
            ),
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  note,
                  style: TextStyle(fontSize: 14, color: look.mute),
                ),
              ),
            const SizedBox(height: 12),
            if (spend.isNotEmpty) tiles(spend),
            if (moves.isNotEmpty) ...[
              Padding(
                padding: EdgeInsets.only(
                  top: spend.isEmpty ? 0 : 16,
                  bottom: 8,
                ),
                child: Text(
                  'Money that only moves',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: look.mute,
                  ),
                ),
              ),
              tiles(moves),
            ],
          ],
        ),
      ),
    );
  },
);

/// Takes taps where the last one was, for a moment, while a page that saved
/// in one tap goes: one more fast tap would land on the page behind it. Taps
/// elsewhere are meant, a digit typed right after a pick among them.
void holdTaps(NavigatorState navigator) {
  final at = _LastTouch.at;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _TapHold(at: at, onDone: () => entry.remove()),
  );
  navigator.overlay?.insert(entry);
}

/// Where a finger last came down, followed from the first
/// [HoldTapsOnClose] on; null before that.
abstract final class _LastTouch {
  static Offset? at;
  static bool _following = false;

  static void follow() {
    if (_following) return;
    _following = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
      if (event is PointerDownEvent) at = event.position;
    });
  }
}

/// Holds taps in the new look whenever a sheet, a dialog or a menu closes, or
/// a page hands back what was picked on it: the same tap twice would press
/// whatever shows beneath. The app's navigator has one, for all of them.
class HoldTapsOnClose extends NavigatorObserver {
  HoldTapsOnClose() {
    _LastTouch.follow();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final from = navigator;
    route.popped.then((picked) {
      if (from == null || !from.mounted || !isNewLook(from.context)) return;
      if (route is PopupRoute || picked != null) holdTaps(from);
    });
  }
}

class _TapHold extends StatefulWidget {
  /// Null holds the whole screen.
  final Offset? at;
  final VoidCallback onDone;

  const _TapHold({required this.at, required this.onDone});

  @override
  State<_TapHold> createState() => _TapHoldState();
}

class _TapHoldState extends State<_TapHold>
    with SingleTickerProviderStateMixin {
  /// As long with Remove animations on: it times fingers, not a movement.
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  void initState() {
    super.initState();
    _clock.forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  /// How far from the last tap a second one still counts as the same.
  static const _reach = 40.0;

  @override
  Widget build(BuildContext context) => switch (widget.at) {
    null => const AbsorbPointer(child: SizedBox.expand()),
    final at => Stack(
      children: [
        Positioned.fromRect(
          rect: Rect.fromCircle(center: at, radius: _reach),
          child: const AbsorbPointer(child: SizedBox.expand()),
        ),
      ],
    ),
  };
}

/// One more thing a page can do, for [showLookMore]: [run] null lists it as
/// off, [sub] then saying what it needs.
typedef LookMore = ({String title, String sub, VoidCallback? run});

/// A page's further actions as a page of plain sentences. The one tapped
/// runs once this page has closed, so it acts on the page beneath.
Future<void> showLookMore(
  BuildContext context, {
  required String title,
  required List<LookMore> actions,
}) async {
  final run = await Navigator.of(context).push(
    MaterialPageRoute<VoidCallback>(
      builder: (ctx) => LookPage(
        title: title,
        body: ListView(
          padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 20),
          children: [
            for (final a in actions)
              LookLine(
                title: a.title,
                sub: a.sub,
                opens: true,
                onTap: switch (a.run) {
                  null => null,
                  final run => () => Navigator.pop(ctx, run),
                },
              ),
          ],
        ),
      ),
    ),
  );
  run?.call();
}
