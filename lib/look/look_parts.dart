import 'dart:math' as math;

import 'package:flutter/gestures.dart' show GestureBinding;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show BoxHitTestResult, BoxParentData;
import 'package:flutter/services.dart';

import '../models/transaction.dart';
import 'look_colors.dart';
import 'look_theme.dart';
import 'space_dress.dart';
import 'space_paint.dart' show SpaceYoursPainter;

export 'space_dress.dart' show LookArt, LookBeside;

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

/// Words that wrap between words only. [keep] are phrases that go to the next
/// line whole, a tag of two words among them; one longer than the line ends
/// in dots.
class LookWords extends StatelessWidget {
  final String text;
  final TextStyle style;
  final int maxLines;
  final Iterable<String> keep;

  /// What a screen reader hears; the words themselves when null.
  final String? spoken;

  const LookWords(
    this.text, {
    super.key,
    required this.style,
    required this.maxLines,
    this.keep = const [],
    this.spoken,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final room = box.maxWidth - 0.5;
      bool fits(String part) =>
          lookTextSize(context, part, style).width <= room;
      String cut(String word) {
        final letters = word.characters;
        var low = 0;
        var high = letters.length;
        while (low < high) {
          final mid = (low + high + 1) ~/ 2;
          fits('${letters.take(mid)}…') ? low = mid : high = mid - 1;
        }
        return '${letters.take(low)}…';
      }

      var shown = text;
      if (!fits(text)) {
        for (final phrase in keep) {
          // One too long for a line wraps; as one word it would be cut.
          if (!fits(phrase)) continue;
          shown = shown.replaceAll(phrase, phrase.replaceAll(' ', '\u{00A0}'));
        }
        // The dot between two things goes with the word before it, never
        // onto a line of its own.
        shown = shown.replaceAll(' · ', '\u{00A0}· ');
        shown = [
          for (final word in shown.split(' ')) fits(word) ? word : cut(word),
        ].join(' ');
        // A line may otherwise end between a minus and its amount.
        shown = shown.replaceAll('−₹', '−\u{2060}₹');
      }
      return Text(
        shown,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: spoken ?? (shown == text ? null : text),
        style: style,
      );
    },
  );
}

/// Buttons under this are drawn low, their tap area as tall as ever.
class _LowButtons extends InheritedWidget {
  const _LowButtons({required super.child});

  /// How far the tap area reaches past what is drawn, above and below.
  static const double reach = 7;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LowButtons>() != null;

  @override
  bool updateShouldNotify(_LowButtons old) => false;
}

enum _Slot { mark, name, figure, sub, button, more }

/// The one shape of a row with an amount and a button: the name and the
/// amount on a line, what is said of it beside the button on the next, then
/// [more] at the full width. With large text the button goes last.
class LookTwoLines extends StatelessWidget {
  final Widget? mark;
  final Widget name;
  final Widget? figure;
  final Widget? sub;
  final Widget? button;
  final Widget? more;

  const LookTwoLines({
    super.key,
    this.mark,
    required this.name,
    this.figure,
    this.sub,
    this.button,
    this.more,
  });

  @override
  Widget build(BuildContext context) => _TwoLines(
    under: MediaQuery.textScalerOf(context).scale(16) / 16 > 1.3,
    parts: {
      _Slot.mark: ?mark,
      _Slot.name: name,
      _Slot.figure: ?figure,
      _Slot.sub: ?sub,
      if (button case final button?) _Slot.button: _LowButtons(child: button),
      _Slot.more: ?more,
    },
  );
}

class _TwoLines extends SlottedMultiChildRenderObjectWidget<_Slot, RenderBox> {
  final Map<_Slot, Widget> parts;
  final bool under;

  const _TwoLines({required this.parts, required this.under});

  @override
  Iterable<_Slot> get slots => _Slot.values;

  @override
  Widget? childForSlot(_Slot slot) => parts[slot];

  @override
  _RenderTwoLines createRenderObject(BuildContext context) =>
      _RenderTwoLines(under);

  @override
  void updateRenderObject(BuildContext context, _RenderTwoLines render) =>
      render.under = under;
}

class _RenderTwoLines extends RenderBox
    with SlottedContainerRenderObjectMixin<_Slot, RenderBox> {
  _RenderTwoLines(this._under);

  bool _under;
  set under(bool value) {
    if (value == _under) return;
    _under = value;
    markNeedsLayout();
  }

  static const double _gap = 8;

  /// Between the last line and the edge.
  static const double _end = 7;

  @override
  void performLayout() {
    Size lay(_Slot slot, double width) {
      final child = childForSlot(slot);
      child?.layout(
        BoxConstraints(maxWidth: math.max(0, width)),
        parentUsesSize: true,
      );
      return child?.size ?? Size.zero;
    }

    final at = <_Slot, Offset>{};
    final mark = lay(_Slot.mark, constraints.maxWidth);
    final left = mark.width == 0 ? 0.0 : mark.width + 10;
    final wide = constraints.maxWidth - left;

    final figure = lay(_Slot.figure, wide * 0.5);
    final name = lay(
      _Slot.name,
      wide - (figure.width == 0 ? 0 : figure.width + _gap),
    );
    at[_Slot.name] = Offset(left, _end);
    at[_Slot.figure] = Offset(constraints.maxWidth - figure.width, _end);
    final line = _end + math.max(name.height, figure.height);

    // The button's tap area starts beside the amount and ends at the row's
    // own edge, so a full one costs a plain row next to nothing.
    const reach = _LowButtons.reach;
    final button = lay(_Slot.button, _under ? wide : wide * 0.46);
    final beside = button.width > 0 && !_under;
    final sub = lay(_Slot.sub, wide - (beside ? button.width + _gap : 0));
    var end = line + (sub.height == 0 ? 0 : 1 + sub.height);
    var tapEnd = 0.0;
    at[_Slot.sub] = Offset(left, line + 1);
    if (beside) {
      final top = line + 2 - reach;
      at[_Slot.button] = Offset(constraints.maxWidth - button.width, top);
      tapEnd = top + button.height;
      final middle = top + (button.height - sub.height) / 2;
      final subTop = math.max(line + 1, middle);
      at[_Slot.sub] = Offset(left, subTop);
      end = math.max(subTop + sub.height, tapEnd - reach);
    }
    at[_Slot.mark] = Offset(
      0,
      _end + math.max(0, end - _end - mark.height) / 2,
    );
    end = math.max(end, at[_Slot.mark]!.dy + mark.height);
    final more = lay(_Slot.more, wide);
    if (more.height > 0) {
      at[_Slot.more] = Offset(left, end + 2);
      end += 2 + more.height;
    }
    if (button.width > 0 && _under) {
      at[_Slot.button] = Offset(left, end + 4 - reach);
      tapEnd = end + 4 - reach + button.height;
      end = tapEnd - reach;
    }

    final height = math.max(end + _end, tapEnd);
    size = constraints.constrain(Size(constraints.maxWidth, height));
    final down = Offset(0, math.max(0, size.height - height) / 2);
    for (final MapEntry(key: slot, value: offset) in at.entries) {
      if (childForSlot(slot) case final child?) {
        (child.parentData! as BoxParentData).offset = offset + down;
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in children) {
      context.paintChild(
        child,
        offset + (child.parentData! as BoxParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    // The button first: its tap area reaches over the lines beside it.
    for (final slot in _Slot.values.reversed) {
      final child = childForSlot(slot);
      if (child == null) continue;
      final hit = result.addWithPaintOffset(
        offset: (child.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, at) => child.hitTest(result, position: at),
      );
      if (hit) return true;
    }
    return false;
  }
}

enum _Part { mark, name, figure, button, more }

/// A payment's row: the name with a [button] under it and [more] beside or
/// under that, and nothing but the amount at the right, in the row's middle.
/// With large text the amount keeps to the name's line.
class LookFigureRow extends StatelessWidget {
  final Widget mark;
  final Widget name;
  final Widget figure;

  /// Its tap area reaches past what is drawn by [LookArrowWords.over] and
  /// [LookArrowWords.under], or as a [LookChip]'s does while [chip].
  final Widget? button;
  final bool chip;
  final Widget? more;

  /// How wide [more] is on one line.
  final double moreWide;
  final bool large;

  const LookFigureRow({
    super.key,
    required this.mark,
    required this.name,
    required this.figure,
    this.button,
    this.chip = false,
    this.more,
    this.moreWide = 0,
    required this.large,
  });

  @override
  Widget build(BuildContext context) => _FigureRow(
    chip: chip,
    large: large,
    moreWide: moreWide,
    parts: {
      _Part.mark: mark,
      _Part.name: name,
      _Part.figure: figure,
      if (button case final button?)
        _Part.button: chip ? _LowButtons(child: button) : button,
      _Part.more: ?more,
    },
  );
}

class _FigureRow extends SlottedMultiChildRenderObjectWidget<_Part, RenderBox> {
  final Map<_Part, Widget> parts;
  final bool chip, large;
  final double moreWide;

  const _FigureRow({
    required this.parts,
    required this.chip,
    required this.large,
    required this.moreWide,
  });

  @override
  Iterable<_Part> get slots => _Part.values;

  @override
  Widget? childForSlot(_Part slot) => parts[slot];

  @override
  _RenderFigureRow createRenderObject(BuildContext context) =>
      _RenderFigureRow(chip, large, moreWide);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFigureRow renderObject,
  ) => renderObject.set(chip, large, moreWide);
}

class _RenderFigureRow extends RenderBox
    with SlottedContainerRenderObjectMixin<_Part, RenderBox> {
  _RenderFigureRow(this._chip, this._large, this._moreWide);

  bool _chip, _large;
  double _moreWide;
  void set(bool chip, bool large, double moreWide) {
    if (chip == _chip && large == _large && moreWide == _moreWide) return;
    _chip = chip;
    _large = large;
    _moreWide = moreWide;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    Size lay(_Part slot, double width) {
      final child = childForSlot(slot);
      child?.layout(
        BoxConstraints(maxWidth: math.max(0, width)),
        parentUsesSize: true,
      );
      return child?.size ?? Size.zero;
    }

    const gap = 8.0, edge = 7.0;
    final mark = lay(_Part.mark, constraints.maxWidth);
    final left = mark.width + 10, wide = constraints.maxWidth - left;
    final figure = lay(_Part.figure, wide * 0.5);
    final beside = wide - figure.width - gap;
    final name = lay(_Part.name, beside);
    final at = {_Part.name: Offset(left, edge)};

    // Under the name nothing runs below the amount, but in large text.
    final room = _large ? wide : beside;
    var end =
        edge + (_large ? math.max(name.height, figure.height) : name.height);
    var low = 0.0;
    final button = lay(_Part.button, room);
    final (over, under) = _chip
        ? (_LowButtons.reach, _LowButtons.reach)
        : (LookArrowWords.over, LookArrowWords.under);
    final line = end + (_chip ? 2 : 1), drawn = button.height - over - under;
    if (button.width > 0) {
      at[_Part.button] = Offset(left, line - over);
      end = line + drawn;
      low = end + under;
    }
    if (childForSlot(_Part.more) != null) {
      final rest = room - button.width - gap;
      if (button.width > 0 && _moreWide <= rest) {
        final more = lay(_Part.more, rest);
        at[_Part.more] = Offset(
          left + button.width + gap,
          line + (drawn - more.height) / 2,
        );
      } else {
        at[_Part.more] = Offset(left, end + (_chip ? 2 : 1));
        end += (_chip ? 2 : 1) + lay(_Part.more, room).height;
      }
    }

    // Tall enough for the tap area too, once the words stand in the middle.
    final height = math.max(
      math.max(end, edge + mark.height) + edge,
      low * 2 - (end + edge),
    );
    size = constraints.constrain(Size(constraints.maxWidth, height));
    // The words stand in the middle of a row that is taller than they are.
    final down = math.max(0.0, size.height - (end + edge)) / 2;
    for (final slot in at.keys.toList()) {
      at[slot] = at[slot]! + Offset(0, down);
    }
    at[_Part.mark] = Offset(0, (size.height - mark.height) / 2);
    at[_Part.figure] = Offset(
      constraints.maxWidth - figure.width,
      _large ? edge + down : (size.height - figure.height) / 2,
    );
    for (final MapEntry(key: slot, value: offset) in at.entries) {
      if (childForSlot(slot) case final child?) {
        (child.parentData! as BoxParentData).offset = offset;
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in children) {
      context.paintChild(
        child,
        offset + (child.parentData! as BoxParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    // The button first: its tap area reaches over the lines round it.
    for (final slot in const [
      _Part.button,
      _Part.more,
      _Part.figure,
      _Part.name,
      _Part.mark,
    ]) {
      final child = childForSlot(slot);
      if (child == null) continue;
      final hit = result.addWithPaintOffset(
        offset: (child.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, at) => child.hitTest(result, position: at),
      );
      if (hit) return true;
    }
    return false;
  }
}

/// Words with a small arrow, a tap on which lets another be picked: quieter
/// than a button in a row that has a whole list of them.
class LookArrowWords extends StatelessWidget {
  final String label;
  final String? spoken;

  /// Null: the words alone.
  final VoidCallback? onTap;

  /// How far the tap area reaches past the words, above and below: not to the
  /// middle of the name above, which opens the row.
  static const double over = 10, under = 12;

  const LookArrowWords(
    this.label, {
    super.key,
    this.spoken,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Semantics(
      container: true,
      button: onTap != null,
      label: spoken ?? label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.only(top: over, bottom: under),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: LookWords(
                      label,
                      maxLines: 3,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        color: look.ink,
                      ),
                    ),
                  ),
                  // Its place is kept: no word moves when rows are chosen.
                  Opacity(
                    opacity: onTap == null ? 0 : 1,
                    child: Icon(
                      Icons.expand_more,
                      size: MediaQuery.textScalerOf(context).scale(17),
                      color: look.mute,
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

/// What is still yours to spend, behind its words: striped, blue in space.
/// [over] is less than nothing, [dashed] a budget's.
CustomPainter lookYours(
  LookColors look, {
  bool over = false,
  bool dashed = false,
}) => look.isSpace
    ? SpaceYoursPainter(bad: over)
    : HatchPainter(
        stripe: look.hatch,
        edge: over ? look.out : look.line,
        dashed: dashed,
      );

/// Diagonal stripes behind a 2dp edge, dashed or solid.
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
///
/// Its colour, in space with the sky over it. The same widgets in every
/// look, so a page keeps what was typed and where it was scrolled when the
/// look changes under it.
class LookBackground extends StatelessWidget {
  final Widget child;

  const LookBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return ColoredBox(
      color: look.bg,
      child: CustomPaint(
        painter: look.isSpace ? spaceSky(context) : null,
        // Its own layer: what moves on the page never draws the sky again.
        child: RepaintBoundary(child: child),
      ),
    );
  }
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
                      icon: const Icon(Icons.arrow_back),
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
                            if (a is LookButton)
                              // By its word, so all shrink alike.
                              Flexible(
                                flex:
                                    26 +
                                    lookTextSize(
                                      context,
                                      a.label,
                                      const TextStyle(fontSize: 16),
                                    ).width.round(),
                                child: a,
                              )
                            else
                              a,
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

/// The room a [LookPickMark] takes.
const double kLookPick = 18;

/// The small arrow after a name that can be tapped.
class LookPickMark extends StatelessWidget {
  const LookPickMark({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: kLookPick,
    height: 24,
    // The sign has as much air again around it.
    child: OverflowBox(
      maxWidth: 24,
      maxHeight: 24,
      child: Icon(
        Icons.arrow_drop_down,
        size: 24,
        color: LookColors.of(context).ink,
      ),
    ),
  );
}

/// A page's name when it is the month, year or week shown: written [short]
/// where the arrows and buttons beside it leave too little room. With [onTap]
/// another can be picked.
class LookPeriodTitle extends StatelessWidget {
  final String name;
  final String short;
  final String? hint;
  final VoidCallback? onTap;

  const LookPeriodTitle(
    this.name, {
    super.key,
    required this.short,
    this.hint,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = lookTextSize(
        context,
        name,
        const TextStyle(fontSize: 25, fontWeight: FontWeight.w600),
      ).width;
      return Semantics(
        header: true,
        button: onTap != null,
        hint: onTap == null ? null : hint,
        label: name,
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: 1,
              heightFactor: 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: _FittedTitle(
                      box.maxWidth >=
                              wide * (onTap == null ? 0.8 : 0.72) +
                                  (onTap == null ? 0 : kLookPick)
                          ? name
                          : short,
                      LookColors.of(context).ink,
                    ),
                  ),
                  if (onTap != null) const LookPickMark(),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// The arrows beside a [LookPeriodTitle]; off where there is nothing to step
/// to. [what] is "month", "year", "week" or "recap".
List<Widget> lookSteps(
  BuildContext context, {
  required String what,
  required VoidCallback? onPrevious,
  required VoidCallback? onNext,
}) => [
  for (final (icon, tip, onTap) in [
    (Icons.chevron_left, 'Previous $what', onPrevious),
    (Icons.chevron_right, 'Next $what', onNext),
  ])
    IconButton(
      tooltip: tip,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      color: LookColors.of(context).ink,
      onPressed: onTap,
      icon: Icon(icon),
    ),
];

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

  /// In the title's place: a [LookPeriodTitle].
  final Widget? lead;

  const LookPage({
    super.key,
    required this.title,
    this.actions = const [],
    required this.body,
    this.dock = const [],
    this.onBack,
    this.lead,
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
            lead: lead,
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
      // Nothing passes under it, so in space the sky goes on behind it.
      color: LookColors.of(context).page,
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
    final fill = main && onTap != null ? look.main : look.panel;
    if (_LowButtons.of(context)) {
      return _LowButton(
        label: label,
        spoken: spoken,
        fill: fill,
        ink: color,
        weight: main ? FontWeight.w600 : FontWeight.w500,
        onTap: onTap,
      );
    }
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: spoken ?? label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: fill,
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

/// A [LookButton] or [LookChip] inside a row: 34 high in its colour, 48 to
/// tap.
class _LowButton extends StatelessWidget {
  final String label;
  final String? spoken;
  final Color fill;
  final Color ink;
  final double corner;
  final BorderSide edge;
  final FontWeight weight;
  final VoidCallback? onTap;

  const _LowButton({
    required this.label,
    required this.spoken,
    required this.fill,
    required this.ink,
    this.corner = 10,
    this.edge = BorderSide.none,
    this.weight = FontWeight.w500,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    enabled: onTap != null,
    label: spoken ?? label,
    onTap: onTap,
    excludeSemantics: true,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: _LowButtons.reach),
          child: Ink(
            decoration: ShapeDecoration(
              color: fill,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(corner),
                side: edge,
              ),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 34, minWidth: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5,
                ),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: kLookLine,
                      fontWeight: weight,
                      color: ink,
                    ),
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

/// A [LookButton] drawn low, as in a row, for a line too thin for one.
class LookLowButton extends StatelessWidget {
  final String label;
  final String? spoken;
  final VoidCallback? onTap;

  const LookLowButton(
    this.label, {
    super.key,
    this.spoken,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return _LowButton(
      label: label,
      spoken: spoken,
      fill: look.panel,
      ink: onTap == null ? look.mute : look.ink,
      onTap: onTap,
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

  /// Its corner: round ends in space.
  static double _corner(LookColors look) => look.isSpace ? 24 : 12;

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
    if (_LowButtons.of(context)) {
      return _LowButton(
        label: label,
        spoken: spoken,
        fill: on ? look.main : look.panel,
        ink: on ? look.onMain : look.ink,
        corner: look.isSpace ? 17 : 10,
        edge: outlined && !on
            ? BorderSide(color: look.ink, width: 1.5)
            : BorderSide.none,
        onTap: onTap,
      );
    }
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
          borderRadius: BorderRadius.circular(_corner(look)),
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
                        color: on
                            ? look.onMain
                            : onTap == null
                            ? look.mute
                            : look.ink,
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
          // As high as the one whose words take two lines.
          ? IntrinsicHeight(
              child: Row(
                spacing: gap,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final c in chips) Expanded(child: c),
                  ?end,
                ],
              ),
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
      // The whole line is one tap, its mark and arrow too; a switch or a
      // button at its end keeps its own.
      child: Semantics(
        button: onTap != null || opens,
        enabled: opens ? !off : null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 62),
            child: Row(
              spacing: 10,
              children: [
                ?leading,
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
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
                ?trailing,
                if (opens && !off && trailing == null)
                  Icon(Icons.chevron_right, color: look.mute),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How much of something is used, in [color]; what is left of it striped with
/// [rest], as the map draws what is still yours. In space a thin beam with a
/// ball of light as far as it is used.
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
            track: look.isSpace ? look.thin : look.panel,
            stripe: rest && !look.isSpace ? look.line : null,
            ball: look.isSpace,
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
  final bool ball;

  const _BarPainter({
    required this.share,
    required this.color,
    required this.track,
    required this.stripe,
    required this.ball,
  });

  void _beam(Canvas canvas, Size size) {
    final y = size.height / 2, end = 5 + (size.width - 10) * share;
    Paint pen(Color color) => Paint()
      ..color = color
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), pen(track));
    if (share <= 0) return;
    canvas
      ..drawLine(Offset(2, y), Offset(end, y), pen(color))
      ..drawCircle(
        Offset(end, y),
        9,
        Paint()
          ..shader = RadialGradient(
            colors: [color.withValues(alpha: 0.6), color.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: Offset(end, y), radius: 9)),
      )
      ..drawCircle(
        Offset(end, y),
        5,
        Paint()..color = Color.lerp(color, Colors.white, 0.35)!,
      );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (ball) return _beam(canvas, size);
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
      old.stripe != stripe ||
      old.ball != ball;
}

/// A line of a list with a figure at its end, and a button of its own, both
/// placed as on a payment's row ([LookTwoLines]). In large text a figure
/// alone goes under the words.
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
    final name = LookWords(
      title,
      maxLines: 8,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w500,
        color: struck ? look.mute : look.ink,
      ),
    );
    final said = sub.isEmpty
        ? null
        : LookWords(
            sub,
            maxLines: 12,
            style: TextStyle(fontSize: 14, color: look.mute),
          );
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [name, ?said, ?bar],
    );
    final Widget line;
    if (money != null && button != null && scale <= 1.3) {
      // Beside a button and an amount the words would be a few letters wide.
      line = LookTwoLines(
        mark: leading,
        name: name,
        figure: money,
        sub: said,
        button: button,
        more: bar,
      );
    } else {
      final top = Row(
        spacing: 10,
        children: [
          ?leading,
          Expanded(child: words),
          if (!stacked && money != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: money,
            ),
          if (!stacked && button != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 130),
              child: button,
            ),
        ],
      );
      line = Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        // In large text the amount and the button go under the words, which
        // would be cut even beside the amount alone.
        child: !stacked || (money == null && button == null)
            ? top
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  top,
                  Row(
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
                ],
              ),
      );
    }
    // All of the line is one tap; the button keeps its own.
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: look.thin)),
      ),
      child: Semantics(
        button: onTap != null ? true : null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 62),
            child: line,
          ),
        ),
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

/// What Search and Who owes who are called, as [openLookPage]'s pages are.
const String kSearchPage = 'search';
const String kPeoplePage = 'people';

/// The route in front.
Route<dynamic>? topRouteOf(NavigatorState navigator) {
  Route<dynamic>? top;
  // Stopping at once reads it without popping.
  navigator.popUntil((r) {
    top = r;
    return true;
  });
  return top;
}

/// Opens the page called [name]. Already on top, it opens again in its own
/// place, so a widget tapped twice needs one Back.
void openLookPage(BuildContext context, String name, WidgetBuilder builder) {
  final navigator = Navigator.of(context);
  final top = topRouteOf(navigator);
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

/// A few [LookBox]es side by side, under each other where their words need
/// the width.
class LookBoxes extends StatelessWidget {
  final List<LookBox> boxes;

  const LookBoxes(this.boxes, {super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 6.0;
      final share = (box.maxWidth - gap * (boxes.length - 1)) / boxes.length;
      double wide(LookBox b) => [
        (b.label, const TextStyle(fontSize: 14)),
        (b.value, const TextStyle(fontSize: 17, fontWeight: FontWeight.w500)),
      ].fold(0, (m, t) => math.max(m, lookTextSize(context, t.$1, t.$2).width));
      return boxes.every((b) => wide(b) + 28 <= share)
          ? Row(
              spacing: gap,
              children: [for (final b in boxes) Expanded(child: b)],
            )
          : Column(
              spacing: gap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: boxes,
            );
    },
  );
}

/// The first [shown] lines of a list, and one more that opens the rest.
class LookShowAll extends StatefulWidget {
  /// Plural, lower case: "categories".
  final String noun;
  final int shown;
  final int count;
  final Widget Function(int index) line;

  const LookShowAll({
    super.key,
    required this.noun,
    this.shown = 5,
    required this.count,
    required this.line,
  });

  @override
  State<LookShowAll> createState() => _LookShowAllState();
}

class _LookShowAllState extends State<LookShowAll> {
  bool _all = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < widget.count && (_all || i < widget.shown); i++)
        widget.line(i),
      if (widget.count > widget.shown)
        LookLine(
          title: _all
              ? 'Show fewer'
              : 'Show all ${widget.count} ${widget.noun}',
          onTap: () {
            // Another line comes under the finger.
            holdTaps(Navigator.of(context));
            setState(() => _all = !_all);
          },
        ),
    ],
  );
}

/// The last answer of a sum over the ledger, worked out again when its key
/// is another: pages rebuild far more often than payments change.
class Kept<T> {
  Object? _key;
  late T _value;

  T of(Object key, T Function() make) {
    if (key == _key) return _value;
    _value = make();
    _key = key;
    return _value;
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

  /// What the page is about, beside the figure, in space alone.
  final LookArt? art;

  const LookFigure({
    super.key,
    required this.figure,
    required this.sub,
    this.bad = false,
    this.art,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    if (look.isSpace && art != null) {
      final room = MediaQuery.sizeOf(context).width;
      final number = lookTextSize(context, figure, lookFigureStyle(look.ink));
      final under = lookTextSize(context, sub, _subStyle(look));
      final wide = math.min(room, kLookSide * 2 + number.width);
      final beside = kLookSide * 2 + under.width <= room * 0.7;
      return LookBeside(
        art: art,
        // It may stand beside a short line too, never over a long one.
        wide: beside ? math.max(wide, kLookSide + under.width) : wide,
        // Over a long line it ends above it, its glow too.
        tall: number.height + (beside ? under.height : -8),
        child: LookFigure(figure: figure, sub: sub, bad: bad),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kLookSide),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                children: [
                  // A sign keeps clear of the ₹ after it.
                  if (figure.startsWith(RegExp('[+−]')))
                    TextSpan(
                      text: figure[0],
                      style: const TextStyle(letterSpacing: 2),
                    ),
                  TextSpan(text: figure.replaceFirst(RegExp('^[+−]'), '')),
                ],
              ),
              maxLines: 1,
              style: lookFigureStyle(bad ? look.out : look.ink),
            ),
          ),
          if (sub.isNotEmpty)
            LookWords(sub, maxLines: 12, style: _subStyle(look)),
        ],
      ),
    );
  }

  static TextStyle _subStyle(LookColors look) =>
      TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: look.mute);
}

TextStyle lookFigureStyle(Color color) => TextStyle(
  fontSize: 54,
  height: 1.08,
  fontWeight: FontWeight.w700,
  letterSpacing: -1.8,
  color: color,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// A category's mark on a row: its icon on its colour, in space its planet
/// with the icon beside it. While [checked] is set the row is being chosen: a
/// tick on ink, or an empty panel.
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
    if (look.isSpace && checked == null && icon == null) {
      return ExcludeSemantics(
        child: spaceCategoryPicture(
          context,
          category,
          size: size,
          withIcon: size > 30,
        ),
      );
    }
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
        borderRadius: BorderRadius.circular(
          look.isSpace ? size / 2 : kLookRadius,
        ),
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
/// text; a tap answers with one. [selected] is ringed. In space a tile is
/// dark, with the planet.
class CategoryTiles extends StatelessWidget {
  final List<TxCategory> categories;
  final String? selected;
  final ValueChanged<TxCategory> onPick;

  /// What a tap does, before the category's name for a screen reader.
  final String? action;

  /// Shows this many tiles, the last one opening the rest; all when null.
  final int? most;
  final VoidCallback? onMore;

  /// The group a category is in, on a line under its name; none when null.
  final String? Function(TxCategory c)? groupOf;

  const CategoryTiles({
    super.key,
    required this.categories,
    required this.onPick,
    this.selected,
    this.action,
    this.most,
    this.onMore,
    this.groupOf,
  });

  static const double _left = 8;
  static const double _right = 4;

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
      // Which way a transfer goes, and a group, take a line each of their own
      // under the name.
      List<String> under(TxCategory c) => [?moneyWay(c), ?groupOf?.call(c)];
      final line = 15.0 * math.max(1.0, scale);
      final way = line * shown.fold(0, (m, c) => math.max(m, under(c).length));
      final height = 44.0 + 24.0 * math.max(1.0, scale) + way;

      Widget tile({
        required Color color,
        required Color ink,
        required IconData icon,
        required String name,
        required String label,
        required VoidCallback onTap,
        TxCategory? planet,
        List<String> under = const [],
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
              padding: const EdgeInsets.fromLTRB(_left, 8, _right, 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (planet == null)
                    Icon(icon, size: 22, color: ink)
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        SizedBox(
                          width: 28,
                          height: 22,
                          child: OverflowBox(
                            maxHeight: 28,
                            maxWidth: 28,
                            child: spaceCategoryPicture(
                              context,
                              planet,
                              size: 28,
                            ),
                          ),
                        ),
                        Icon(icon, size: 18, color: look.mute),
                      ],
                    ),
                  const Spacer(),
                  for (final (words, size, weight, room) in [
                    (name, 14.0, FontWeight.w600, height - 39 - way),
                    for (final words in under)
                      (words, 12.0, FontWeight.w500, line),
                  ])
                    Builder(
                      builder: (context) {
                        final fit = fitLookName(
                          context,
                          words,
                          size: size,
                          weight: weight,
                          room: Size(width - _left - _right, room),
                          // "Entertainment" whole, four across on a phone
                          // 360 wide.
                          least: 10,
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
              color: look.isSpace ? look.panel : blockColor(c.color),
              ink: look.isSpace ? look.ink : kBlockInk,
              planet: look.isSpace ? c : null,
              icon: c.icon,
              name: shortCategoryName(c),
              under: under(c),
              label: [
                action == null
                    ? categoryWords(c)
                    : '$action ${categoryWords(c)}',
                ?groupOf?.call(c),
              ].join(', '),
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
/// Those that only move money stand apart, under their own heading, and with
/// both sides among [categories] so do money out and money in.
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
    final both = {for (final c in spend) c.type}.length > 1;
    final parts = [
      if (both)
        for (final (name, type) in const [
          ('Money out', TxType.expense),
          ('Money in', TxType.income),
        ])
          (
            name,
            [
              for (final c in spend)
                if (c.type == type) c,
            ],
          )
      else if (spend.isNotEmpty)
        ('', spend),
      if (moves.isNotEmpty) ('Money that only moves', moves),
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
            for (final (i, (name, list)) in parts.indexed) ...[
              if (name.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 16, bottom: 8),
                  child: Text(
                    name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: look.mute,
                    ),
                  ),
                ),
              tiles(list),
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
