import 'dart:async';

import 'ledger_test_files.dart';

/// Runs before every test file: the ledger store uses in-memory files,
/// one set for each preferences instance, so each test that seeds
/// preferences starts with none and every seeded `transactions_v1` goes
/// through the move into files.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  useTestLedgerFiles();
  await testMain();
}
