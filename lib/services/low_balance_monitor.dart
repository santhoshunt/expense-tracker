import 'package:shared_preferences/shared_preferences.dart';

import '../models/account.dart';
import '../providers/finance_provider.dart';
import '../providers/settings_provider.dart';
import '../utils/format.dart';
import 'launch_actions.dart';
import 'notification_ids.dart';
import 'notification_service.dart';

/// Fires the low balance alert: one notification when a bank's known balance
/// is below the amount set on it ([Account.lowBalanceAt]). A tap opens the
/// account.
///
/// Runs where UnusualSpendMonitor does. The marker
/// `low_balance_fired_<accountId>` holds the amount the alert was posted
/// for: with it in place the alert stays quiet, and it goes, with the
/// notification, once the balance is back at the amount or the alert no
/// longer applies. [FinanceProvider.clearAll] leaves the markers, so the
/// next check withdraws the alerts of accounts that are gone.
class LowBalanceMonitor {
  final NotificationService notifications;

  bool _busy = false;
  bool _rerunRequested = false;

  LowBalanceMonitor({NotificationService? notifications})
    : notifications = notifications ?? NotificationService.instance;

  static const markerPrefix = 'low_balance_fired_';

  Future<void> check(FinanceProvider finance, SettingsProvider settings) async {
    if (_busy) {
      _rerunRequested = true;
      return;
    }
    // A balance over rows or accounts that failed to load proves nothing.
    if (!finance.balancesLoaded) return;
    // An account set aside may be the one an alert is for: none is taken
    // back then, though a known account's can still fire again.
    final whole = !finance.loadWarnings.contains('some accounts');
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final low = {
        for (final a in finance.openAccounts)
          if (_isLow(finance, a)) a.id: a,
      };
      for (final k in prefs.getKeys().toList()) {
        if (!k.startsWith(markerPrefix)) continue;
        final id = k.substring(markerPrefix.length);
        if (low[id]?.lowBalanceAt == prefs.getDouble(k)) {
          low.remove(id);
          continue;
        }
        if (whole) {
          await notifications.cancelId(NotificationIds.lowBalance(id));
        } else if (finance.accountById(id) == null) {
          continue;
        }
        await prefs.remove(k);
      }
      for (final a in low.values) {
        // No permission: a show() is silently dropped. Bail WITHOUT the
        // marker, so the alert still fires once it is granted.
        if (!await notifications.areEnabled) return;
        final limit = a.lowBalanceAt!;
        final text = notificationText(NoteKind.lowBalance, (
          title:
              '${a.displayName} is at '
              '${fmtMoneyTidy(finance.accountBalance(a))}',
          body: 'Below your ${fmtMoneyTidy(limit)} alert.',
        ), hide: settings.hideNotificationDetails);
        await notifications.show(
          id: NotificationIds.lowBalance(a.id),
          title: text.title,
          body: text.body,
          payload: '$kOpenCardLaunchPrefix${a.id}',
        );
        await prefs.setDouble('$markerPrefix${a.id}', limit);
      }
    } finally {
      _busy = false;
      if (_rerunRequested) {
        _rerunRequested = false;
        await check(finance, settings);
      }
    }
  }

  /// Plain ledger arithmetic is not a known balance: it starts from ₹0
  /// wherever the records do.
  static bool _isLow(FinanceProvider finance, Account a) {
    final limit = a.lowBalanceAt;
    return a.type == AccountType.bank &&
        limit != null &&
        finance.accountProvenance(a).source != BalanceSource.ledger &&
        // To the paisa: ₹5,000 worked out as 4999.9999 is not below ₹5,000.
        finance.accountBalance(a) < limit - 0.005;
  }
}
