import 'package:flutter/material.dart';

import '../utils/format.dart';

/// An amount field that also takes a sum ([parseSum]). While it has the
/// focus and holds text it offers a button that types the "+", since a
/// number keyboard may not have the key; when the focus leaves, a sum
/// becomes its total, written by [format].
///
/// [builder] builds the field with the focus node and the button, or null
/// for no button: a "+" icon, or words when [labelled]. It must put the
/// field at the same place in the tree either way: a field moved to another
/// parent loses the focus and the keyboard. [onChanged] runs after the
/// button or the total changed the text, which the field's own does not
/// see.
class SumField extends StatefulWidget {
  final TextEditingController controller;
  final VoidCallback onChanged;
  final String Function(double total) format;
  final bool labelled;
  final Widget Function(BuildContext context, FocusNode focus, Widget? plus)
  builder;

  const SumField({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.format,
    this.labelled = false,
    required this.builder,
  });

  @override
  State<SumField> createState() => _SumFieldState();
}

class _SumFieldState extends State<SumField> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_collapse);
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _collapse() {
    final text = widget.controller.text;
    if (_focus.hasFocus || !text.contains('+')) return;
    // A sum that does not read stays as typed, for its field's error.
    final total = parseSum(text);
    if (total == null) return;
    widget.controller.text = widget.format(total);
    widget.onChanged();
  }

  void _addPlus() {
    final text = widget.controller.text;
    final at = widget.controller.selection;
    final before = at.isValid ? at.textBefore(text) : text;
    // Nothing before the cursor to add to, or already waiting for the next
    // amount.
    if (before.trim().isEmpty || before.trimRight().endsWith('+')) return;
    widget.controller.value = TextEditingValue(
      text: '$before+${at.isValid ? at.textAfter(text) : ''}',
      selection: TextSelection.collapsed(offset: before.length + 1),
    );
    widget.onChanged();
  }

  /// Out of the focus order: Tab goes to the next field, and taking the
  /// focus would hide the button. In the field's tap region, so a mouse
  /// press on it does not take the focus either.
  Widget _button() => TextFieldTapRegion(
    child: ExcludeFocus(
      child: widget.labelled
          ? TextButton(
              onPressed: _addPlus,
              child: const Text(
                '+ Add another amount',
                semanticsLabel: 'Add another amount',
              ),
            )
          : IconButton(
              tooltip: 'Add another amount',
              onPressed: _addPlus,
              icon: const Icon(Icons.add),
            ),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_focus, widget.controller]),
    builder: (context, _) => widget.builder(
      context,
      _focus,
      !_focus.hasFocus || widget.controller.text.trim().isEmpty
          ? null
          : _button(),
    ),
  );
}
