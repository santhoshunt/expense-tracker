import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import 'look_colors.dart';
import 'look_parts.dart';

/// A part of a page that folds to one line with its answer. The line keeps
/// its words and its height open and folded, so nothing over it or on it
/// moves. How it was left stays on this phone, under [id].
class LookPart extends StatefulWidget {
  final String id;
  final String title;

  /// What the part answers, in a few words.
  final String sub;

  /// How it starts on a phone that never touched it.
  final bool open;

  /// Open for this visit, whatever is stored: a widget's tap lands on it.
  final bool visit;

  /// Built only while it is open.
  final List<Widget> Function(BuildContext context) children;

  const LookPart({
    super.key,
    required this.id,
    required this.title,
    required this.sub,
    this.open = false,
    this.visit = false,
    required this.children,
  });

  /// What is stored: that it is not as it starts.
  static String keyOf(String id, {required bool open}) =>
      open ? 'look.folded.$id' : 'look.opened.$id';

  @override
  State<LookPart> createState() => _LookPartState();
}

class _LookPartState extends State<LookPart> {
  late bool _visit = widget.visit;

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final key = LookPart.keyOf(widget.id, open: widget.open);
    final changed = context.select<SettingsProvider, bool>(
      (s) => s.isSectionCollapsed(key),
    );
    final stored = widget.open != changed;
    final open = _visit || stored;
    void toggle() {
      final settings = context.read<SettingsProvider>();
      setState(() => _visit = false);
      if (stored == open) settings.toggleSection(key);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: kLookSide),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: look.thin)),
            ),
            child: Semantics(
              container: true,
              button: true,
              expanded: open,
              label: [widget.title, widget.sub].join(', '),
              onTap: toggle,
              excludeSemantics: true,
              child: InkWell(
                onTap: toggle,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 62),
                  child: Row(
                    spacing: 10,
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                widget.title,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: look.ink,
                                ),
                              ),
                              LookWords(
                                widget.sub,
                                maxLines: 8,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: look.mute,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Icon(
                        open ? Icons.expand_less : Icons.expand_more,
                        color: look.mute,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (open) ...widget.children(context),
      ],
    );
  }
}
