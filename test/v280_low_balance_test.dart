import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/screens/app_nav.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/low_balance_monitor.dart';
import 'package:expense_tracker/services/notification_ids.dart';
import 'package:expense_tracker/services/sms_import_service.dart';
import 'package:expense_tracker/services/sms_parser.dart';

import 'accounts_test_utils.dart';
import 'upcoming_monitor_test.dart' show FakeNotifications;
import 'v280_test_utils.dart';

/// v2.8.0's low balance alert: when it fires, re-arms and is withdrawn, and
/// the two account settings in storage and in a backup.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeNotifications notes;
  late SettingsProvider settings;

  setUp(() {
    FinanceProvider.figuresClock = () => noon;
    notes = FakeNotifications();
    settings = SettingsProvider();
  });
  tearDown(() => FinanceProvider.figuresClock = DateTime.now);

  final id = NotificationIds.lowBalance('b1');

  /// A bank that last stated ₹3,200, alerting below [at].
  Future<FinanceProvider> low({double? at = 5000, List<Tx>? txs}) => ledger(
    txs ?? [alert('a', 500, dec(19, 10), bal: 3200)],
    accounts: [bank(lowBalanceAt: at)],
  );

  Future<void> run(FinanceProvider p) =>
      LowBalanceMonitor(notifications: notes).check(p, settings);

  group('fires', () {
    test(
      'once, naming the balance and the amount, and opens the account',
      () async {
        final p = await low();
        await run(p);
        await run(p);
        expect(notes.shown, [
          (id, 'Quill Bank is at ₹3,200', 'Below your ₹5,000 alert.'),
        ]);
        expect(notes.payloads, ['open_card:b1']);
        expect(notes.cancelled, isEmpty);
      },
    );

    test('with no figures or name while details are hidden', () async {
      await settings.setHideNotificationDetails(true);
      await run(await low());
      expect(notes.shown, [(id, 'Low balance', 'Open the app to see it')]);
    });

    test('from a balance the user set, never from plain arithmetic', () async {
      final set = await ledger(
        const [],
        accounts: [bank(lowBalanceAt: 5000, balance: 800)],
      );
      await run(set);
      expect(notes.shown.single.$2, 'Quill Bank is at ₹800');

      notes.shown.clear();
      final sums = await ledger(
        [alert('a', 500, dec(19, 10))],
        accounts: [bank(lowBalanceAt: 5000)],
      );
      expect(sums.accountBalance(sums.accounts.single), -500);
      await run(sums);
      expect(notes.shown, isEmpty);
    });

    test('below the amount only, to the paisa', () async {
      for (final (bal, fires) in [
        (5000.0, false),
        (4999.99, true),
        (5000.01, false),
      ]) {
        notes.shown.clear();
        await run(await low(txs: [alert('a', 5, dec(19, 10), bal: bal)]));
        expect(notes.shown.isNotEmpty, fires, reason: '$bal');
      }
    });

    test(
      'not while notifications are blocked, then once they are allowed',
      () async {
        final p = await low();
        notes.enabled = false;
        await run(p);
        expect(notes.shown, isEmpty);
        notes.enabled = true;
        await run(p);
        expect(notes.shown, hasLength(1));
      },
    );

    test(
      'only for an open bank, and not over data that did not load whole',
      () async {
        for (final a in [
          bank(lowBalanceAt: 5000, type: AccountType.debitCard),
          bank(lowBalanceAt: 5000, type: AccountType.savings),
          bank(lowBalanceAt: 5000, closedAt: dec(20, 9)),
        ]) {
          await run(
            await ledger(
              [alert('a', 500, dec(19, 10), bal: 3200)],
              accounts: [a],
            ),
          );
        }
        final broken = await ledger(
          [alert('a', 500, dec(19, 10), bal: 3200)],
          accounts: [bank(lowBalanceAt: 5000)],
          prefs: {
            'transactions_v1': jsonEncode([
              alert('a', 500, dec(19, 10), bal: 3200).toJson(),
              7,
            ]),
          },
        );
        expect(broken.loadWarnings, ['some transactions']);
        await run(broken);
        expect(notes.shown, isEmpty);
      },
    );

    test('past an account that does not read, headless too: posted, never '
        'withdrawn, and able to fire again', () async {
      const asideMarker = '${LowBalanceMonitor.markerPrefix}acct_aside';
      final p = await ledger(
        [alert('a', 500, dec(19, 10), bal: 3200)],
        prefs: {
          'accounts_v1': jsonEncode([bank(lowBalanceAt: 5000).toJson(), aside]),
          asideMarker: 900.0,
        },
      );
      expect(p.loadWarnings, ['some accounts']);
      await settings.setAutoImport(AutoImportFrequency.off);
      await runBackgroundImport(
        p,
        settings,
        BackgroundTrigger.periodic,
        import: SmsImportService(),
        notify: false,
        notifications: notes,
      );
      expect(notes.shown.map((n) => n.$1), [id]);
      final a = p.transactions.single;
      await p.updateTransaction(a.copyWith(balanceAfter: 6000));
      await run(p);
      await p.updateTransaction(a.copyWith(balanceAfter: 4000));
      await run(p);
      await run(p);
      expect(notes.shown.last.$2, 'Quill Bank is at ₹4,000');
      expect(notes.shown, hasLength(2));
      expect(notes.cancelled, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble(asideMarker), 900);
    });

    test('in the headless import too', () async {
      final p = await low();
      expect(await runAlertChecks(p, settings, notifications: notes), isTrue);
      expect(notes.shown.map((n) => n.$1), contains(id));
    });
  });

  group('goes, and can fire again', () {
    test('once the balance is back at the amount', () async {
      final p = await low();
      await run(p);
      final a = p.transactions.single;
      await p.updateTransaction(a.copyWith(balanceAfter: 5000));
      await run(p);
      await run(p);
      expect(notes.cancelled, [id]);
      await p.updateTransaction(a.copyWith(balanceAfter: 4000));
      await run(p);
      expect(notes.shown.map((n) => n.$2), [
        'Quill Bank is at ₹3,200',
        'Quill Bank is at ₹4,000',
      ]);
    });

    test('once the amount changes', () async {
      final p = await low();
      await run(p);
      await p.setLowBalanceAlert('b1', 4000);
      expect(notes.shown, hasLength(1), reason: 'only the next check posts');
      await run(p);
      expect(notes.cancelled, [id]);
      expect(notes.shown.last.$3, 'Below your ₹4,000 alert.');
      await p.setLowBalanceAlert('b1', 1000);
      await run(p);
      expect(notes.cancelled, [id, id]);
      expect(notes.shown, hasLength(2));
    });

    test('once it is turned off, or the account is closed, retyped, deleted '
        'or wiped', () async {
      final ways = <String, Future<void> Function(FinanceProvider)>{
        'off': (p) => p.setLowBalanceAlert('b1', null),
        'closed': (p) => p.closeAccount('b1'),
        'retyped': (p) => p.setAccountType('b1', AccountType.savings),
        'deleted': (p) => p.deleteAccount('b1'),
        'wiped': (p) => p.clearAll(),
      };
      for (final MapEntry(key: name, value: change) in ways.entries) {
        notes.shown.clear();
        notes.cancelled.clear();
        final p = await low();
        await run(p);
        await change(p);
        await run(p);
        await run(p);
        expect(notes.shown, hasLength(1), reason: name);
        expect(notes.cancelled, [id], reason: name);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getKeys().where(
            (k) => k.startsWith(LowBalanceMonitor.markerPrefix),
          ),
          isEmpty,
          reason: name,
        );
      }
    });
  });

  group('the tap', () {
    test('a notification payload opens the account', () {
      final actions = LaunchActions.instance;
      addTearDown(actions.resetForTest);
      actions.onNotificationPayload('open_card:b1');
      expect(actions.pending.value, LaunchAction.openCard);
      expect(actions.takeCardId(), 'b1');
      actions.pending.value = null;
      actions.onNotificationPayload('open_card:');
      expect(actions.pending.value, isNull);
    });

    testWidgets('scrolls a bank far down the Banks page into view', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final p = await ledger(
        const [],
        accounts: [
          for (var i = 1; i <= 8; i++)
            bank(id: 'b$i', name: 'Bank $i', keys: {'HDFC:100$i'}),
        ],
      );
      await tester.pumpWidget(accountsApp(p));
      await tester.pumpAndSettle();
      expect(find.text('Bank 8').hitTestable(), findsNothing);
      AppNav.instance.showAccountCard('b8');
      await tester.pumpAndSettle();
      expect(find.text('Bank 8').hitTestable(), findsOneWidget);
      // Mid-swipe All and Banks are both up: no bank may hold one key twice.
      final gesture = await tester.startGesture(const Offset(100, 500));
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(30, 0));
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  group('the settings', () {
    test('survive a restart and a backup', () async {
      final p = await low(at: null);
      await p.setLowBalanceAlert('b1', 2500.5);
      await p.setGapCheck('b1', on: false);
      final again = FinanceProvider();
      await again.load();
      expect(again.accounts.single.lowBalanceAt, 2500.5);
      expect(again.accounts.single.gapCheckOff, isTrue);

      final file =
          jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;
      expect(file['version'], FinanceProvider.backupVersion);
      final q = await ledger(const [], accounts: const []);
      await q.importData(file, replace: true);
      expect(q.accounts.single.lowBalanceAt, 2500.5);
      expect(q.accounts.single.gapCheckOff, isTrue);

      // An older file has neither: off, and checking.
      final account = (file['accounts'] as List).single as Map
        ..remove('lowBalanceAt')
        ..remove('gapCheckOff');
      await q.importData({
        ...file,
        'version': 39,
        'accounts': [account],
      }, replace: true);
      expect(q.accounts.single.lowBalanceAt, isNull);
      expect(q.accounts.single.gapCheckOff, isFalse);
    });

    test('an amount no backup could carry back is refused; one that reads '
        'wrong leaves the account whole', () async {
      final p = await low();
      for (final v in [0.0, -5.0, double.nan, SmsTxnParser.maxAmount * 2]) {
        await p.setLowBalanceAlert('b1', v);
        expect(p.accounts.single.lowBalanceAt, 5000, reason: '$v');
      }
      final file = p.exportData();
      final account = (file['accounts'] as List).single as Map<String, dynamic>;
      await expectLater(
        p.importData({
          ...file,
          'accounts': [
            {...account, 'lowBalanceAt': SmsTxnParser.maxAmount * 2},
          ],
        }, replace: true),
        throwsFormatException,
      );
      for (final bad in ['5000', -1, 0]) {
        final a = Account.fromJson({...account, 'lowBalanceAt': bad});
        expect((a.name, a.lowBalanceAt), ('Quill Bank', null));
      }
    });

    test('merging two banks keeps the alert that was set', () async {
      Future<double?> merged(double? into, double? from) async {
        final p = await ledger(
          const [],
          accounts: [
            bank(lowBalanceAt: into),
            bank(id: 'b2', keys: {'HDFC:1'}, lowBalanceAt: from),
          ],
        );
        await p.mergeAccounts('b2', 'b1');
        return p.accounts.single.lowBalanceAt;
      }

      expect(await merged(null, 900), 900);
      expect(await merged(700, 900), 700);
    });
  });
}
