import 'package:flutter/material.dart';

import '../look/look_colors.dart';
import '../look/look_sheets.dart' show LookWord;
import '../models/transaction.dart';

/// Tags on a transaction: the chosen ones as removable chips, a field that
/// adds one on Done or a comma, and recent tags to pick with a tap.
///
/// [controller] belongs to the caller so text typed but not yet added can
/// be saved too (see [pendingTagsOf]); a Save tap does not always take the
/// focus away from the field first.
class TagInput extends StatelessWidget {
  final List<String> tags;
  final ValueChanged<List<String>> onChanged;

  /// Tags already in use, most recent first.
  final List<String> suggestions;
  final TextEditingController controller;

  /// A tag's colour for its chip, or null for none.
  final Color? Function(String tag)? colorOf;

  const TagInput({
    super.key,
    required this.tags,
    required this.onChanged,
    required this.suggestions,
    required this.controller,
    this.colorOf,
  });

  void _add(Iterable<String> more) =>
      onChanged(normalizeTags([...tags, ...more]));

  void _submit(String text) {
    _add(text.split(','));
    controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final full = tags.length >= kMaxTagsPerTx;
    final chosen = {for (final t in tags) tagKey(t)};
    final newLook = watchNewLook(context);
    void pick(String s) {
      _add([s]);
      controller.clear();
    }

    Widget tagChip(String t) {
      final dot = switch (colorOf?.call(t)) {
        null => null,
        final c => CircleAvatar(radius: 5, backgroundColor: c),
      };
      void remove() => onChanged([
        for (final x in tags)
          if (x != t) x,
      ]);
      // TalkBack would read the "#" as "number".
      return newLook
          ? LookWord(
              '# $t',
              spoken: 'Tag $t',
              leading: dot,
              onRemove: remove,
              removeTip: 'Remove tag $t',
            )
          : InputChip(
              avatar: dot,
              label: Text('# $t', semanticsLabel: 'Tag $t'),
              visualDensity: VisualDensity.compact,
              deleteButtonTooltipMessage: 'Remove tag $t',
              onDeleted: remove,
            );
    }

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final typed = tagKey(value.text.trim());
        final picks = [
          for (final s in suggestions)
            if (!chosen.contains(tagKey(s)) &&
                (typed.isEmpty || tagKey(s).contains(typed)))
              s,
        ].take(8).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [for (final t in tags) tagChip(t)],
                ),
              ),
            TextField(
              controller: controller,
              enabled: !full,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.sentences,
              maxLength: kMaxTagLength,
              decoration: InputDecoration(
                labelText: 'Tags',
                hintText: 'Goa trip, Reimbursable',
                helperText: full
                    ? 'Up to $kMaxTagsPerTx tags'
                    : 'For totals across categories, like a trip',
                counterText: '',
                prefixIcon: const Icon(Icons.label_outline),
              ),
              onChanged: (v) {
                if (v.contains(',')) _submit(v);
              },
              onSubmitted: _submit,
            ),
            if (picks.isNotEmpty && !full) ...[
              const SizedBox(height: 6),
              Text(
                typed.isEmpty ? 'Recent' : 'Matching',
                style: text.titleSmall,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in picks)
                    newLook
                        ? LookWord(
                            '+ $s',
                            spoken: 'Add tag $s',
                            onTap: () => pick(s),
                          )
                        : ActionChip(
                            label: Text('+ $s'),
                            tooltip: 'Add tag $s',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => pick(s),
                          ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// [tags] plus whatever is still typed in [controller], as they will be
/// saved.
List<String> pendingTagsOf(
  List<String> tags,
  TextEditingController controller,
) => normalizeTags([...tags, ...controller.text.split(',')]);
