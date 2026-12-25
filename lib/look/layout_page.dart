import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../utils/text_scale.dart';
import 'look_colors.dart';
import 'look_parts.dart';
import 'month_layout.dart';

void openMonthLayout(BuildContext context) =>
    openLookPage(context, 'month layout', (_) => const MonthLayoutPage());

/// What the month and Trends show, and in what order: a switch on each part,
/// and hold and drag to move one. Stored apart from Classic's own layout.
class MonthLayoutPage extends StatelessWidget {
  const MonthLayoutPage({super.key});

  Future<void> _reset(BuildContext context) async {
    final settings = context.read<SettingsProvider>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset this page?'),
        content: const Text('Every part goes back to its first place, shown.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (ok == true) await settings.resetMonthLayout();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    return LookPage(
      title: 'Month page',
      actions: [LookButton('Reset', onTap: () => _reset(context))],
      body: CustomScrollView(
        slivers: [
          const SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: kLookSide),
            sliver: SliverToBoxAdapter(
              child: LookNote(
                'Switch a part off to hide it. Hold one and drag to move it. '
                'The map, what waits for review and bills due always show.',
              ),
            ),
          ),
          for (final page in MonthPartPage.values) ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(kLookSide, 18, kLookSide, 0),
              sliver: SliverToBoxAdapter(child: LookHeading(title: page.label)),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: kLookSide),
              sliver: _Parts(page: page, settings: settings),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }
}

class _Parts extends StatelessWidget {
  final MonthPartPage page;
  final SettingsProvider settings;

  const _Parts({required this.page, required this.settings});

  @override
  Widget build(BuildContext context) {
    // A part shown on a page of its own ([MonthPart.note]) has no place in
    // this one's order: it can only be hidden, and stands after the rest.
    final all = settings.monthPartOrder(page);
    final order = [
      for (final m in all)
        if (m.note.isEmpty) m,
    ];
    final fixed = [
      for (final m in all)
        if (m.note.isNotEmpty) m,
    ];
    final look = LookColors.of(context);
    void move(int from, int to) {
      final next = [...order];
      next.insert(to, next.removeAt(from));
      settings.setMonthPartOrder(page, [...next, ...fixed]);
    }

    Widget line(MonthPart part) => LookSwitchLine(
      title: part.label,
      sub: part.note,
      on: !settings.monthPartHidden(part),
      onChanged: (v) => settings.setMonthPartHidden(part, !v),
    );

    // Holding and dragging is hard in large text and with a screen reader,
    // whose own move actions the list gives: the arrows do it a step a tap.
    final arrows =
        isLargeTextScale(context) || MediaQuery.accessibleNavigationOf(context);
    final moving = SliverReorderableList(
      itemCount: order.length,
      onReorderItem: move,
      proxyDecorator: (child, _, _) =>
          Material(color: look.panel, elevation: 4, child: child),
      itemBuilder: (context, i) {
        final part = order[i];
        Widget arrow(String way, IconData icon, int to) => IconButton(
          tooltip: 'Move ${part.label} $way',
          color: look.ink,
          icon: Icon(icon),
          onPressed: to < 0 || to >= order.length ? null : () => move(i, to),
        );
        return Material(
          key: ValueKey('month-part-${part.name}'),
          color: Colors.transparent,
          child: arrows
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Over the line, whose own divider ends the part.
                    Row(
                      children: [
                        arrow('up', Icons.arrow_upward, i - 1),
                        arrow('down', Icons.arrow_downward, i + 1),
                      ],
                    ),
                    line(part),
                  ],
                )
              : ReorderableDelayedDragStartListener(
                  index: i,
                  child: Row(
                    spacing: 8,
                    children: [
                      Icon(Icons.drag_indicator, color: look.mute),
                      Expanded(child: line(part)),
                    ],
                  ),
                ),
        );
      },
    );
    return SliverMainAxisGroup(
      slivers: [
        moving,
        for (final part in fixed)
          SliverToBoxAdapter(
            child: Padding(
              // Under the names above, where the handles leave room.
              padding: EdgeInsets.only(left: arrows ? 0 : 32),
              child: line(part),
            ),
          ),
      ],
    );
  }
}
