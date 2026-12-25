import 'package:flutter/material.dart';

import '../models/transaction.dart' show kCategoryIconChoices;
import '../utils/format.dart' show iconLabelOf;
import '../widgets/info_tip.dart' show InfoLink;
import 'look_colors.dart';
import 'look_parts.dart';
import 'look_theme.dart';

// Pieces the new look's settings, categories and rules share.

/// A line with a switch that can stand off: [onChanged] null while it waits
/// or cannot be turned, [sub] then saying why.
class LookToggle extends StatelessWidget {
  final String title;
  final String sub;
  final bool on;
  final ValueChanged<bool>? onChanged;

  const LookToggle({
    super.key,
    required this.title,
    this.sub = '',
    required this.on,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => switch (onChanged) {
    final change? => LookSwitchLine(
      title: title,
      sub: sub,
      on: on,
      onChanged: change,
    ),
    null => MergeSemantics(
      child: LookLine(
        title: title,
        sub: sub,
        trailing: Switch(value: on, onChanged: null),
      ),
    ),
  };
}

/// What Classic says behind an "i": a line that opens to its words, with a
/// link to where they lead.
class LookFold extends StatefulWidget {
  final String title;
  final String text;
  final InfoLink? link;

  const LookFold({
    super.key,
    this.title = 'How it works',
    required this.text,
    this.link,
  });

  @override
  State<LookFold> createState() => _LookFoldState();
}

class _LookFoldState extends State<LookFold> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final link = widget.link;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _open,
          child: LookLine(
            title: widget.title,
            onTap: () => setState(() => _open = !_open),
            trailing: IgnorePointer(
              child: Icon(
                _open ? Icons.expand_less : Icons.expand_more,
                color: look.mute,
              ),
            ),
          ),
        ),
        if (_open) ...[
          LookNote(widget.text),
          if (link != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: LookButton(link.label, onTap: () => link.onTap(context)),
            ),
        ],
      ],
    );
  }
}

/// One of several, picked by a tap on its line: a tick on the one chosen.
class LookSelectLine extends StatelessWidget {
  final String title;
  final String sub;
  final bool on;
  final VoidCallback onTap;

  const LookSelectLine({
    super.key,
    required this.title,
    this.sub = '',
    required this.on,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      selected: on,
      child: LookLine(
        title: title,
        sub: sub,
        onTap: onTap,
        trailing: Icon(
          on ? Icons.radio_button_checked : Icons.radio_button_off,
          color: on ? LookColors.of(context).ink : LookColors.of(context).mute,
        ),
      ),
    ),
  );
}

/// Classic's fixed words as the look in use says them: the new look calls
/// every row a payment. Only for the app's own words, never for text with a
/// name of the user's in it.
String Function(String) payWords(BuildContext context) {
  final newLook = isNewLook(context);
  return (classic) => newLook
      ? classic
            .replaceAll('transaction', 'payment')
            .replaceAll('Transaction', 'Payment')
      : classic;
}

/// A word or a tag among several: a pill a finger can hit, with a cross of
/// its own when it can be taken off.
class LookWord extends StatelessWidget {
  final String text;

  /// What a screen reader hears in place of [text].
  final String? spoken;
  final Widget? leading;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final String removeTip;

  const LookWord(
    this.text, {
    super.key,
    this.spoken,
    this.leading,
    this.onTap,
    this.onRemove,
    this.removeTip = 'Remove',
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Material(
      // It also stands on a panel, inside a fold.
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    13,
                    8,
                    onRemove == null ? 13 : 0,
                    8,
                  ),
                  // As wide as the word, not as the line.
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        ?leading,
                        Flexible(
                          child: Text(
                            text,
                            semanticsLabel: spoken,
                            style: TextStyle(fontSize: 16, color: look.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (onRemove case final remove?)
            IconButton(
              tooltip: removeTip,
              icon: Icon(Icons.close, size: 20, color: look.mute),
              onPressed: remove,
            ),
        ],
      ),
    );
  }
}

/// A button for what cannot be taken back, in red.
class LookDangerButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;

  const LookDangerButton(this.label, {super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      button: true,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: scheme.error,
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
                      fontWeight: FontWeight.w600,
                      color: scheme.onError,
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

/// Something that needs an answer: words in a box, its buttons under them.
/// [warn] draws the edge red; the words stay plain.
class LookNotice extends StatelessWidget {
  final String title;
  final String text;
  final bool warn;
  final List<Widget> children;
  final List<Widget> buttons;

  const LookNotice({
    super.key,
    required this.title,
    this.text = '',
    this.warn = true,
    this.children = const [],
    this.buttons = const [],
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        border: Border.all(color: warn ? look.out : look.line, width: 1.5),
        borderRadius: BorderRadius.circular(kLookRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          if (title.isNotEmpty)
            Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: look.ink,
              ),
            ),
          if (text.isNotEmpty)
            Text(text, style: TextStyle(fontSize: 15, color: look.mute)),
          ...children,
          if (buttons.isNotEmpty)
            Wrap(spacing: 6, runSpacing: 6, children: buttons),
        ],
      ),
    );
  }
}

/// A search field with its clear button.
class LookSearchField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  const LookSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (_, value, _) => TextField(
        controller: controller,
        textInputAction: TextInputAction.search,
        onChanged: onChanged,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: look.mute),
          prefixIcon: Icon(Icons.search, color: look.mute),
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
        ),
      ),
    );
  }
}

/// Things picked by how they look, as wide as [least] or wider: colours,
/// icons, themes. A ring marks the one chosen.
class LookPicks extends StatelessWidget {
  final double least;
  final double gap;
  final List<LookPick> picks;

  const LookPicks({
    super.key,
    this.least = 48,
    this.gap = 6,
    required this.picks,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final n = ((box.maxWidth + gap) / (least + gap)).floor().clamp(1, 99);
      final width = (box.maxWidth - gap * (n - 1)) / n;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final p in picks) SizedBox(width: width, child: p)],
      );
    },
  );
}

class LookPick extends StatelessWidget {
  final Color color;
  final String label;
  final bool on;
  final VoidCallback onTap;
  final double height;

  /// A hairline around it: its colour can be the page's own.
  final bool edged;
  final Widget child;

  const LookPick({
    super.key,
    this.edged = false,
    required this.color,
    required this.label,
    required this.on,
    required this.onTap,
    this.height = 48,
    this.child = const SizedBox.shrink(),
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return LookBlock(
      color: color,
      label: label,
      selected: on,
      onTap: onTap,
      child: Container(
        constraints: BoxConstraints(minHeight: height),
        foregroundDecoration: BoxDecoration(
          border: on
              ? Border.all(color: look.ink, width: 3)
              : edged
              ? Border.all(color: look.line)
              : null,
          borderRadius: BorderRadius.circular(kLookRadius),
        ),
        child: Center(heightFactor: 1, child: child),
      ),
    );
  }
}

/// Every icon a category or a budget can wear, by its key.
class LookIcons extends StatelessWidget {
  final String? selected;
  final ValueChanged<String> onPick;

  const LookIcons({super.key, required this.selected, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return LookPicks(
      picks: [
        for (final MapEntry(:key, value: icon) in kCategoryIconChoices.entries)
          LookPick(
            color: look.panel,
            label: iconLabelOf(key),
            on: key == selected,
            onTap: () => onPick(key),
            child: Icon(icon, size: 24, color: look.ink),
          ),
      ],
    );
  }
}

/// What can be done with one item, as a page of plain lines. The one tapped
/// comes back once the page has closed; null when none was.
Future<String?> pickLookAction(
  BuildContext context, {
  required String title,
  required List<({String value, String title, String sub})> actions,
}) => Navigator.of(context).push<String>(
  MaterialPageRoute(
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
              onTap: () => Navigator.pop(ctx, a.value),
            ),
        ],
      ),
    ),
  ),
);

/// A sheet of the new look: its name, then a scrolling body.
class LookSheet extends StatelessWidget {
  final String title;
  final String? note;
  final List<Widget> children;

  const LookSheet({
    super.key,
    required this.title,
    this.note,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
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
            if (note case final note?)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  note,
                  style: TextStyle(fontSize: 14, color: look.mute),
                ),
              ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}
