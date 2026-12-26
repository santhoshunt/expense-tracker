import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../screens/app_nav.dart';
import 'look_colors.dart';
import 'look_parts.dart' show lookTextSize;
import 'space_paint.dart' show StarPainter;

/// The Add button: a filled square with a plus, in space the blue star.
class LookAddButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const LookAddButton({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    return Semantics(
      container: true,
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: CustomPaint(
          painter: look.isSpace ? StarPainter() : null,
          child: Material(
            color: look.isSpace ? Colors.transparent : look.main,
            borderRadius: BorderRadius.circular(look.isSpace ? 32 : 14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox.square(
                dimension: 64,
                child: Icon(
                  Icons.add,
                  size: 32,
                  color: look.isSpace ? Colors.white : look.onMain,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The new look's bottom bar: Month, Payments, Add in the middle, Search
/// and Accounts. Search opens its page; the other three are Home's tabs.
class LookNavBar extends StatelessWidget {
  /// The shown home tab (a kHomeTab* index).
  final int tab;

  /// What waits for review, as a badge on Payments.
  final int reviews;

  /// What the middle button adds, for a screen reader.
  final String addLabel;
  final ValueChanged<int> onTab;
  final VoidCallback onAdd;
  final VoidCallback onSearch;

  const LookNavBar({
    super.key,
    required this.tab,
    required this.reviews,
    required this.addLabel,
    required this.onTab,
    required this.onAdd,
    required this.onSearch,
  });

  static const _labels = ['Month', 'Payments', 'Search', 'Accounts'];

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);
    final [month, payments, search, accounts] = _labels;

    Widget slot(
      double size,
      String label,
      IconData icon,
      VoidCallback onTap, {
      bool on = false,
      int badge = 0,
    }) {
      final color = on ? look.ink : look.mute;
      return Expanded(
        child: Semantics(
          container: true,
          button: true,
          selected: on,
          label: badge > 0 ? '$label, $badge to review' : label,
          onTap: onTap,
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Badge(
                  isLabelVisible: badge > 0,
                  backgroundColor: look.ink,
                  textColor: look.bg,
                  label: Text('$badge'),
                  child: Icon(icon, size: 24, color: color),
                ),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: size,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      // Nothing passes under it, so in space the sky goes on behind it.
      color: look.page,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          8,
          0,
          8,
          math.max(8, MediaQuery.viewPaddingOf(context).bottom),
        ),
        // Every label is on show at once, so they grow only so far, as the
        // Classic bar's do.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: SizedBox(
            height: 80,
            child: LayoutBuilder(
              builder: (context, box) {
                // One size for the four, the longest clear of the Add button
                // in its fifth of the bar.
                final widest = [
                  for (final label in _labels)
                    lookTextSize(
                      context,
                      label,
                      const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ).width,
                ].reduce(math.max);
                final double size =
                    13 * math.min(1.0, (box.maxWidth / 5 - 6) / widest);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    slot(
                      size,
                      month,
                      Icons.space_dashboard_outlined,
                      () => onTab(kHomeTabDashboard),
                      on: tab == kHomeTabDashboard,
                    ),
                    slot(
                      size,
                      payments,
                      Icons.notes_rounded,
                      () => onTab(kHomeTabTransactions),
                      on: tab == kHomeTabTransactions,
                      badge: reviews,
                    ),
                    Expanded(
                      child: Center(
                        child: LookAddButton(label: addLabel, onTap: onAdd),
                      ),
                    ),
                    slot(size, search, Icons.search, onSearch),
                    slot(
                      size,
                      accounts,
                      Icons.account_balance_wallet_outlined,
                      () => onTab(kHomeTabAccounts),
                      on: tab == kHomeTabAccounts,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
