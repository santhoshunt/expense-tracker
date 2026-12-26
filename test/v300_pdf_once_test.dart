import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/widgets/pdf_export_flow.dart';

import 'v280_test_utils.dart' show dec, ledger, typed;

/// A second tap on a PDF or export button makes no second report.
void main() {
  const saveAs = 'dev.flutter.pigeon.file_saver.FileSaverHostApi.saveAs';
  const codec = StandardMessageCodec();

  /// The phone's save dialogs opened, each waiting for its answer: a list
  /// with the path, or null in it for a cancel, or an error's three parts.
  late List<Completer<List<Object?>>> dialogs;

  late FinanceProvider finance;
  late BuildContext context;

  Future<void> start(WidgetTester tester) async {
    dialogs = [];
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(saveAs, (
      message,
    ) async {
      final answer = Completer<List<Object?>>();
      dialogs.add(answer);
      return codec.encodeMessage(await answer.future);
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        saveAs,
        null,
      ),
    );
    finance = (await tester.runAsync(
      () => ledger([typed('a', 120, dec(3, 10), type: TxType.expense)]),
    ))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
  }

  /// Real time for the report's fonts to load, then a frame.
  Future<void> pass(WidgetTester tester, {int opened = 0}) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (i > 10 && dialogs.length >= opened) return;
    }
  }

  Future<void> month() =>
      exportPeriodPdf(context, finance, month: DateTime(2026, 12));

  testWidgets('from a month or year button', (tester) async {
    await start(tester);
    unawaited(month());
    unawaited(month());
    await pass(tester, opened: 1);
    // Still nothing new while the save dialog is open, from any page.
    unawaited(
      exportPeriodPdf(
        context,
        finance,
        month: DateTime(2026, 12),
        yearStart: 1,
      ),
    );
    await pass(tester);
    expect(dialogs, hasLength(1));
    dialogs.single.complete(['report.pdf']);
    await pass(tester);
    expect(find.textContaining('Saved report'), findsOneWidget);
  });

  testWidgets('from Export', (tester) async {
    await start(tester);
    Future<void> all() =>
        exportPdfWithRange(context, finance, rangeChosen: true);
    unawaited(all());
    unawaited(all());
    await pass(tester, opened: 1);
    await pass(tester);
    expect(dialogs, hasLength(1));
    dialogs.single.complete(['report.pdf']);
    await pass(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Building PDF report…'), findsNothing);
    expect(find.text('Saved to report.pdf'), findsOneWidget);
  });

  testWidgets('and the button works again after a cancel and after a failure', (
    tester,
  ) async {
    await start(tester);
    unawaited(month());
    await pass(tester, opened: 1);
    dialogs.last.complete([null]);
    await pass(tester);
    unawaited(month());
    await pass(tester, opened: 2);
    expect(dialogs, hasLength(2));
    dialogs.last.complete(['error', 'No room', null]);
    await pass(tester);
    expect(find.text('Export failed.'), findsOneWidget);
    unawaited(month());
    await pass(tester, opened: 3);
    expect(dialogs, hasLength(3));
    dialogs.last.complete(['report.pdf']);
    await pass(tester);
  });
}
