import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/main.dart' as app;
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/services/background_import.dart';
import 'package:expense_tracker/services/launch_actions.dart';
import 'package:expense_tracker/services/ledger_store.dart';
import 'package:expense_tracker/widgets/import_wait_screen.dart';
import 'package:expense_tracker/widgets/lock_gate.dart';

import 'ledger_test_files.dart';

/// Preferences that log each read that reaches the platform.
class _Store extends InMemorySharedPreferencesStore {
  _Store(Map<String, Object> data, this.log)
    : super.withData({
        for (final e in data.entries) 'flutter.${e.key}': e.value,
      });

  final List<String> log;

  @override
  Future<Map<String, Object>> getAll() async {
    log.add('preferences read all');
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    log.add('preferences write $key');
    return super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  final background = BackgroundImportScheduler.channel.name;

  testWidgets('main(): while an import runs only importRunning, one store '
      'read and awaitIdle happen; listen, notifications, launch actions '
      'and the providers all come after the wait', (tester) async {
    final errorBefore = FlutterError.onError;
    final dispatcherBefore = PlatformDispatcher.instance.onError;
    final storeBefore = SharedPreferencesStorePlatform.instance;
    FlutterLocalNotificationsPlatform? notificationsBefore;
    try {
      notificationsBefore = FlutterLocalNotificationsPlatform.instance;
    } on Error {
      // Never registered under tests; a late field cannot be unset again.
    }
    final log = <String>[];
    SharedPreferencesStorePlatform.instance = _Store({
      'theme_mode_v1': 'light',
    }, log);
    SharedPreferences.resetStatic();
    // The app stays on its loading screen: the ledger never opens.
    final never = Completer<LedgerFiles>();
    FinanceProvider.ledgerFiles = (_) => never.future;
    addTearDown(useTestLedgerFiles);
    addTearDown(() => appLocked.value = true);
    // The notification plugin talks over its channel, so its calls show.
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    LaunchActions.instance.resetForTest();

    final idle = Completer<void>();
    messenger.allMessagesHandler = (name, handler, message) async {
      if (name.startsWith('flutter/')) return null;
      String label = name;
      MethodCall? call;
      try {
        call = codec.decodeMethodCall(message);
        label = '$name ${call.method}';
      } catch (_) {}
      log.add(label);
      if (name == background && call?.method == 'importRunning') {
        return codec.encodeSuccessEnvelope(true);
      }
      if (name == background && call?.method == 'awaitIdle') {
        await idle.future;
        log.add('awaitIdle answered');
        return codec.encodeSuccessEnvelope(null);
      }
      return null;
    };
    addTearDown(() => messenger.allMessagesHandler = null);

    /// Whether the app's engine answers the worker's runImport, which it
    /// does once listen() has run.
    Future<bool> listening() async {
      ByteData? reply;
      await messenger.handlePlatformMessage(
        background,
        codec.encodeMethodCall(const MethodCall('runImport', 'sms')),
        (r) => reply = r,
      );
      return reply != null;
    }

    try {
      var started = false;
      unawaited(app.main().then((_) => started = true));
      // main() installs its log-only error handlers before its first await;
      // the test's own go back at once, so a widget error fails this test.
      FlutterError.onError = errorBefore;
      PlatformDispatcher.instance.onError = dispatcherBefore;
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 11));

      // Held mid-import: the wait screen and nothing else.
      expect(log, [
        '$background importRunning',
        'preferences read all',
        '$background awaitIdle',
      ]);
      expect(find.byType(ImportWaitScreen), findsOneWidget);
      expect(find.byType(app.ExpenseTrackerApp), findsNothing);
      expect(await listening(), isFalse);
      expect(started, isFalse);

      idle.complete();
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      expect(started, isTrue);
      final released = log.indexOf('awaitIdle answered');
      expect(released, 3);
      final after = log.sublist(released + 1);
      expect(
        after,
        contains('expense_tracker/launch takeLaunchAction'),
        reason: '$log',
      );
      expect(
        after.where((l) => l.startsWith('dexterous.com/')),
        isNotEmpty,
        reason: 'notifications init, after the wait: $log',
      );
      expect(after, contains('preferences read all'), reason: 'the providers');
      expect(await listening(), isTrue);
      expect(find.byType(app.ExpenseTrackerApp), findsOneWidget);
      expect(find.byType(ImportWaitScreen), findsOneWidget);
    } finally {
      // Platform instances back as found, so a later test here starts clean.
      SharedPreferencesStorePlatform.instance = storeBefore;
      SharedPreferences.resetStatic();
      if (notificationsBefore != null) {
        FlutterLocalNotificationsPlatform.instance = notificationsBefore;
      }
    }
  });
}
