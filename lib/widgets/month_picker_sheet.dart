import 'package:flutter/material.dart';

import '../look/look_colors.dart' show isNewLook;
import '../look/look_parts.dart' show LookLine, kLookSide;
import '../utils/contrast.dart';
import '../utils/format.dart';
import 'glossy.dart';

/// [showMonthPickerSheet] in the new look: a flat sheet, a line a month.
Future<DateTime?> _lookMonths(
  BuildContext context,
  String title,
  List<DateTime> months,
  DateTime? selected,
) => showModalBottomSheet<DateTime>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  constraints: BoxConstraints(
    maxHeight: MediaQuery.sizeOf(context).height * 0.75,
  ),
  builder: (ctx) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 6),
        child: Text(
          title,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
      ),
      Flexible(child: _LookMonthList(months, selected)),
    ],
  ),
);

/// Opens with the [selected] month in sight, however far down it is.
class _LookMonthList extends StatefulWidget {
  final List<DateTime> months;
  final DateTime? selected;

  const _LookMonthList(this.months, this.selected);

  @override
  State<_LookMonthList> createState() => _LookMonthListState();
}

class _LookMonthListState extends State<_LookMonthList> {
  final _selected = GlobalKey();

  @override
  void initState() {
    super.initState();
    // Before the sheet has slid in.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = _selected.currentContext;
      if (line != null) Scrollable.ensureVisible(line, alignment: 0.4);
    });
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      kLookSide,
      0,
      kLookSide,
      12 + MediaQuery.viewPaddingOf(context).bottom,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final m in widget.months)
          _line(
            m,
            m.year == widget.selected?.year &&
                m.month == widget.selected?.month,
          ),
      ],
    ),
  );

  Widget _line(DateTime m, bool on) => Semantics(
    key: on ? _selected : null,
    selected: on,
    child: LookLine(
      title: fmtMonth(m),
      trailing: on ? const Icon(Icons.check) : null,
      onTap: () => Navigator.pop(context, m),
    ),
  );
}

/// Fixed-height frosted sheet listing [months] (as given, normally newest
/// first); resolves to the tapped month or null when dismissed. A long
/// history must not overflow past the navigation bar, hence the cap.
Future<DateTime?> showMonthPickerSheet(
  BuildContext context, {
  required String title,
  required List<DateTime> months,
  DateTime? selected,
}) {
  if (isNewLook(context)) return _lookMonths(context, title, months, selected);
  return showModalBottomSheet<DateTime>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    useSafeArea: true,
    // Absolute cap for tall screens; short landscape viewports get a
    // fraction of the viewport instead of overflowing a fixed 420.
    constraints: BoxConstraints(
      maxHeight: switch (MediaQuery.sizeOf(context).height * 0.6) {
        final h when h < 420 => h,
        _ => 420,
      },
    ),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: FrostedPanel(
          radius: BorderRadius.circular(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(
                    ctx,
                  ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                child: Text(title, style: Theme.of(ctx).textTheme.titleSmall),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: months.length,
                  itemBuilder: (_, i) {
                    final m = months[i];
                    final isSelected =
                        selected != null &&
                        selected.year == m.year &&
                        selected.month == m.month;
                    return ListTile(
                      dense: true,
                      selected: isSelected,
                      // The raw accent fails as text on the light theme.
                      selectedColor: accentTextColor(ctx),
                      title: Text(fmtMonth(m), textAlign: TextAlign.center),
                      onTap: () => Navigator.pop(ctx, m),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
