import 'dart:async';

import 'package:expense_tracker/providers/settings_provider.dart';

import 'ledger_test_files.dart';

/// Runs before every test file: the ledger store uses in-memory files,
/// one set for each preferences instance, so each test that seeds
/// preferences starts with none and every seeded `transactions_v1` goes
/// through the move into files. A test that stores no look gets Classic,
/// which the suite was written for; default_look_test.dart takes this back
/// to test the look that ships.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  useTestLedgerFiles();
  SettingsProvider.lookForTest = AppLook.classic;
  await testMain();
}
