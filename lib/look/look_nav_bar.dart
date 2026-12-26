import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../screens/app_nav.dart';
import 'look_colors.dart';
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

  @override
  Widget build(BuildContext context) {
    final look = LookColors.of(context);

    Widget slot(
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
                // Shrinks to its fifth of the bar rather than cutting.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                      color: color,
                    ),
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
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                slot(
                  'Month',
                  Icons.space_dashboard_outlined,
                  () => onTab(kHomeTabDashboard),
                  on: tab == kHomeTabDashboard,
                ),
                slot(
                  'Payments',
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
                slot('Search', Icons.search, onSearch),
                slot(
                  'Accounts',
                  Icons.account_balance_wallet_outlined,
                  () => onTab(kHomeTabAccounts),
                  on: tab == kHomeTabAccounts,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
