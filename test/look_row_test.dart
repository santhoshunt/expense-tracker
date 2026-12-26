import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:expense_tracker/look/block_rows.dart';
import 'package:expense_tracker/look/look_parts.dart';
import 'package:expense_tracker/look/look_theme.dart';
import 'package:expense_tracker/look/payment_row.dart';
import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';
import 'package:expense_tracker/providers/settings_provider.dart';
import 'package:expense_tracker/utils/format.dart';

/// The new look's rows with an amount and a button: one shape at every width
/// and text size, and no word of them broken.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
    final loader = FontLoader('Roboto');
    for (final f in Directory('${artifacts.path}/material_fonts').listSync()) {
      if (f is File &&
          const {
            'roboto-regular.ttf',
            'roboto-medium.ttf',
            'roboto-bold.ttf',
          }.contains(f.uri.pathSegments.last.toLowerCase())) {
        loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      }
    }
    await loader.load();
  });

  late FinanceProvider finance;
  late SettingsProvider settings;
  final day = DateTime(2026, 11, 20, 18, 55);

  Future<Tx> payment(
    String payee,
    double amount, {
    String note = '',
    List<String> tags = const [],
    String category = 'shopping',
  }) async {
    final bank =
        finance.accounts.firstOrNull?.id ??
        await finance.addAccount(
          name: 'Quill Bank ••7316',
          type: AccountType.bank,
        );
    final id = await finance.addTransaction(
      type: TxType.expense,
      categoryId: category,
      amount: amount,
      note: note,
      payee: payee,
      tags: tags,
      date: day,
    );
    await finance.assignAccount(id, bank);
    return finance.transactions.firstWhere((t) => t.id == id);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({'look_v1': 'map'});
    setCustomCategories(const []);
    setBuiltinOverrides(const {});
    finance = FinanceProvider();
    settings = SettingsProvider();
    await finance.load();
    await settings.load();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    required double width,
    double text = 1,
  }) async {
    tester.view.physicalSize = Size(width, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: finance),
          ChangeNotifierProvider.value(value: settings),
        ],
        child: MaterialApp(
          theme: appThemeFor(settings.theme, Brightness.dark),
          home: Scaffold(
            body: Align(alignment: Alignment.topLeft, child: child),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Every word stands on one line, and what [whole] lists too.
  void expectWholeWords(WidgetTester tester, {List<String> whole = const []}) {
    for (final e
        in find
            .descendant(
              of: find.byType(LookWords),
              matching: find.byType(RichText),
            )
            .evaluate()) {
      final p = e.renderObject! as RenderParagraph;
      final text = p.text.toPlainText();
      var at = 0;
      for (final word in text.split(' ')) {
        final lines = {
          for (final b in p.getBoxesForSelection(
            TextSelection(baseOffset: at, extentOffset: at + word.length),
          ))
            b.top.round(),
        };
        expect(lines.length, lessThanOrEqualTo(1), reason: '"$word" of $text');
        at += word.length + 1;
      }
      final spoken = text.replaceAll('\u{00A0}', ' ');
      for (final phrase in whole) {
        final from = spoken.indexOf(phrase);
        // Never cut; on one line where a line has the room.
        final first = phrase.split(' ').take(2).join(' ');
        if (spoken.contains(first)) {
          expect(from, greaterThanOrEqualTo(0), reason: '$phrase in $spoken');
        }
        if (from < 0) continue;
        final alone = TextPainter(
          text: TextSpan(text: phrase, style: p.text.style),
          textDirection: TextDirection.ltr,
          textScaler: p.textScaler,
        )..layout();
        final fits = alone.width < p.constraints.maxWidth - 0.5;
        alone.dispose();
        if (!fits) continue;
        expect(
          {
            for (final b in p.getBoxesForSelection(
              TextSelection(
                baseOffset: from,
                extentOffset: from + phrase.length,
              ),
            ))
              b.top.round(),
          },
          hasLength(1),
          reason: phrase,
        );
      }
    }
  }

  Finder part(String start) =>
      find.byWidgetPredicate((w) => w is LookWords && w.text.startsWith(start));

  for (final width in [320.0, 360.0, 390.0, 412.0]) {
    for (final text in [1.0, 1.15, 1.3, 2.0]) {
      testWidgets('a payment, $width wide at text $text', (tester) async {
        for (final (payee, amount, note, tags) in [
          ('Kestrel', 126500.0, 'Marigold Upholstery', ['MonsoonOffsite']),
          (
            'Venkatanarasimharajuvaripeta Provision Stores and Sons',
            1234567.0,
            'Half of what the hall costs, the rest on the day',
            ['Weekend at the lake', 'To claim from the office'],
          ),
          ('Metro', 60.0, '', <String>[]),
        ]) {
          final tx = await tester.runAsync(
            () => payment(payee, amount, note: note, tags: tags),
          );
          final rows = <Size>[];
          for (final selecting in [false, true]) {
            await pump(
              tester,
              LookPaymentRow(
                tx: tx!,
                showDate: false,
                selectionMode: selecting,
                onToggleSelect: () {},
              ),
              width: width,
              text: text,
            );
            expect(tester.takeException(), isNull);
            expectWholeWords(tester, whole: [for (final t in tags) '# $t']);
            // Nothing a row says is dropped, only a word too long is cut.
            if (note.isNotEmpty) {
              final more = find.descendant(
                of: part(note),
                matching: find.byType(RichText),
              );
              expect(
                tester.renderObject<RenderParagraph>(more).didExceedMaxLines,
                isFalse,
              );
            }
            rows.add(tester.getSize(find.byType(LookPaymentRow)));
          }
          // No row moves when the first one is chosen.
          expect(rows[1], rows[0]);

          final name = tester.getRect(part(payee));
          final sum = tester.getRect(find.text('−${fmtMoneyTidy(amount)}'));
          final row = tester.getRect(find.byType(LookFigureRow));
          final button = tester.getRect(find.byType(CategoryButton));
          // When it was and the account are on the payment's own page.
          expect(find.textContaining('6:55'), findsNothing);
          expect(find.textContaining('Quill Bank'), findsNothing);
          // The category stands under the name; at the right is the amount
          // alone, in the middle of its row.
          expect(find.text('Shopping'), findsOneWidget);
          final category = tester.getRect(find.text('Shopping'));
          expect(category.top, greaterThanOrEqualTo(name.bottom));
          expect(category.left, name.left);
          expect(name.right, lessThanOrEqualTo(sum.left));
          expect(sum.right, closeTo(width - kLookSide, 0.5));
          if (text <= 1.3) {
            expect(sum.center.dy, closeTo(row.center.dy, 0.6));
          } else {
            expect(sum.center.dy, inInclusiveRange(name.top, name.bottom));
          }
          // Its tap area ends before the middle of the name, which opens the
          // row.
          expect(button.height, greaterThanOrEqualTo(40));
          expect(button.width, greaterThanOrEqualTo(48));
          expect(button.top, greaterThan(name.top + name.height / 2 - 1));
          expect(button.bottom, lessThanOrEqualTo(row.bottom + 0.5));
          if (note.isNotEmpty) {
            final more = tester.getRect(part(note));
            expect(more.top, greaterThanOrEqualTo(category.bottom - 1));
            expect(more.left, category.left);
            // Nothing but the amount at the right.
            if (text <= 1.3) expect(more.right, lessThanOrEqualTo(sum.left));
          } else if (text == 1) {
            expect(rows[0].height, lessThanOrEqualTo(65));
          }
        }
      });

      testWidgets('a bill with Paid, $width wide at text $text', (
        tester,
      ) async {
        await pump(
          tester,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kLookSide),
            child: LookMoneyLine(
              title: 'Lakeside Apartments Owners Association maintenance',
              sub: 'Fri 25 Dec. ₹12,34,567 after it',
              figure: '₹12,34,567',
              onTap: () {},
              button: LookButton('Paid', onTap: () {}),
            ),
          ),
          width: width,
          text: text,
        );
        expect(tester.takeException(), isNull);
        expectWholeWords(tester);
        final name = tester.getRect(part('Lakeside'));
        // The whole name at every size.
        expect(find.textContaining('…'), findsNothing);
        // Never less than about half the row, whatever stands beside it.
        final share = tester
            .renderObject<RenderBox>(part('Lakeside'))
            .constraints
            .maxWidth;
        expect(share, greaterThan((width - kLookSide * 2) * 0.45));
        expect(
          tester.getRect(part('Fri')).top,
          greaterThanOrEqualTo(name.bottom),
        );
        expect(
          tester.getSize(find.byType(LookButton)).height,
          greaterThanOrEqualTo(48),
        );
      });
    }
  }

  testWidgets('a tap on the row opens it, one on the button does not', (
    tester,
  ) async {
    var rows = 0;
    var buttons = 0;
    final tx = await tester.runAsync(() => payment('Metro', 60));
    await pump(
      tester,
      LookPaymentRow(
        tx: tx!,
        onTap: () => rows++,
        trailing: LookButton('Discard', onTap: () => buttons++),
      ),
      width: 360,
    );
    final button = tester.getRect(find.byType(LookButton));
    // The top and the bottom of its tap area, past what is drawn.
    for (final y in [button.top + 1, button.bottom - 1]) {
      await tester.tapAt(Offset(button.center.dx, y));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect((rows, buttons), (0, 2));
    await tester.tapAt(tester.getCenter(find.text('Metro')));
    await tester.tapAt(
      tester.getCenter(find.text('−₹60')) - const Offset(0, 5),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect((rows, buttons), (2, 2));
  });

  testWidgets('a tap on the category asks for another, one on the name or the '
      'amount opens the payment', (tester) async {
    var rows = 0;
    final tx = await tester.runAsync(() => payment('Metro', 60));
    await pump(
      tester,
      LookPaymentRow(tx: tx!, showDate: false, onTap: () => rows++),
      width: 360,
    );
    await tester.tap(find.text('Metro'));
    await tester.tap(find.text('−₹60'));
    await tester.tap(find.byType(CategoryMark));
    await tester.pump(const Duration(milliseconds: 400));
    expect(rows, 3);
    // The words, the arrow and the edges of the tap area.
    final button = tester.getRect(find.byType(CategoryButton));
    for (final at in [
      tester.getCenter(find.text('Shopping')),
      tester.getCenter(find.byIcon(Icons.expand_more)),
      button.topLeft + const Offset(3, 2),
      button.bottomRight - const Offset(3, 2),
    ]) {
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(find.text('Move Metro to'), findsOneWidget);
      await tester.tapAt(const Offset(180, 10));
      await tester.pumpAndSettle();
    }
    expect(rows, 3);
  });

  testWidgets('a guess asks with an outlined button, and the day stands where '
      'none does above', (tester) async {
    final guess = Tx(
      id: 'guess',
      type: TxType.expense,
      categoryId: 'food',
      amount: 330,
      note: '',
      payee: 'Harbour Mart',
      date: DateTime(2025, 12, 13, 9, 5),
      categoryGuessed: true,
    );
    await pump(tester, LookPaymentRow(tx: guess), width: 390);
    expect(find.byType(LookChip), findsOneWidget);
    expect(find.byIcon(Icons.expand_more), findsNothing);
    expect(
      tester.getSize(find.byType(LookChip)).height,
      greaterThanOrEqualTo(48),
    );
    expect(part('Sat 13 Dec 2025 · Category guessed'), findsOneWidget);
    expect(find.textContaining('9:05'), findsNothing);
    await pump(tester, LookPaymentRow(tx: guess, showDate: false), width: 390);
    // It fits beside the button.
    final beside = tester.getRect(part('Category guessed'));
    final button = tester.getRect(find.byType(LookChip));
    expect(beside.left, greaterThan(button.right));
    expect(beside.center.dy, closeTo(button.center.dy, 1));
  });

  testWidgets('while rows are chosen the unseen button is no button', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var chosen = 0;
    final tx = await tester.runAsync(() => payment('Metro', 60));
    Future<void> show({required bool selecting}) => pump(
      tester,
      LookPaymentRow(
        tx: tx!,
        selectionMode: selecting,
        onToggleSelect: () => chosen++,
      ),
      width: 360,
    );
    await show(selecting: false);
    final at = tester.getCenter(find.byType(CategoryButton));
    expect(find.semantics.byLabel(RegExp('^Category ')), findsOne);
    await show(selecting: true);
    expect(find.semantics.byLabel(RegExp('^Category ')), findsNothing);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 500));
    expect(chosen, 1);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Groceries'), findsNothing);
    handle.dispose();
  });

  testWidgets('a minus stays with its amount at a line\'s end', (tester) async {
    for (var width = 90.0; width < 260; width += 7) {
      await pump(
        tester,
        SizedBox(
          width: width,
          child: const LookWords(
            'Expected Fri 1 Jan. −₹10,92,137 after',
            maxLines: 9,
            style: TextStyle(fontSize: 14),
          ),
        ),
        width: 320,
      );
      expectWholeWords(tester);
    }
  });

  testWidgets('a word longer than its line ends in dots, and is said whole', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    const long = 'Donaudampfschifffahrtsgesellschaft';
    await pump(
      tester,
      const SizedBox(
        width: 120,
        child: LookWords(
          'At $long today',
          maxLines: 4,
          style: TextStyle(fontSize: 17),
        ),
      ),
      width: 320,
    );
    final shown = tester.widget<Text>(find.byType(Text)).data!;
    expect(shown, matches(RegExp(r'^At Donau\w*… today$')));
    expectWholeWords(tester);
    expect(find.bySemanticsLabel('At $long today'), findsOneWidget);
    handle.dispose();
  });

  /// The line each letter of [text]'s paragraph stands on, by its top.
  double topOf(RenderParagraph p, int at) => p
      .getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + 1))
      .first
      .top;

  testWidgets('the dot between two things never stands on a line alone', (
    tester,
  ) async {
    for (var width = 70.0; width < 330; width += 5) {
      await pump(
        tester,
        SizedBox(
          width: width,
          child: const LookWords(
            'Marigold Upholstery · Counts in 3 Jan · # Lake trip',
            maxLines: 12,
            keep: ['# Lake trip'],
            style: TextStyle(fontSize: 14),
          ),
        ),
        width: 360,
      );
      final p = tester.renderObject<RenderParagraph>(find.byType(RichText));
      final text = p.text.toPlainText();
      for (final dot in '·'.allMatches(text)) {
        expect(
          topOf(p, dot.start),
          closeTo(topOf(p, dot.start - 2), 1),
          reason: '$width',
        );
      }
    }
  });

  testWidgets('the buttons of a header shrink alike', (tester) async {
    await pump(
      tester,
      LookHeader(
        title: 'Payments',
        actions: [
          LookButton('Filter', onTap: () {}),
          LookButton('Select', onTap: () {}),
          IconButton(onPressed: () {}, icon: const Icon(Icons.more_vert)),
        ],
      ),
      width: 320,
      text: 1.3,
    );
    double high(String word) => tester.getRect(find.text(word)).height;
    expect(high('Filter'), closeTo(high('Select'), 0.8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a row to review still says when it was and the account', (
    tester,
  ) async {
    final tx = await tester.runAsync(() => payment('Metro', 60));
    await pump(
      tester,
      LookPaymentRow(
        tx: tx!,
        trailing: LookButton('Discard', onTap: () {}),
      ),
      width: 320,
      text: 1.3,
    );
    final account = find.descendant(
      of: part('20 Nov, 6:55'),
      matching: find.byType(RichText),
    );
    expect(
      tester.renderObject<RenderParagraph>(account).didExceedMaxLines,
      isFalse,
    );
    expect(find.textContaining('Quill Bank'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('a tap anywhere on a line', () {
    for (final (name, line) in <(String, Widget Function(VoidCallback))>[
      (
        'opens it',
        (tap) => LookLine(
          leading: const Icon(Icons.circle_outlined, key: ValueKey('lead')),
          title: 'Copy it',
          opens: true,
          onTap: tap,
        ),
      ),
      (
        'with its own end too',
        (tap) => LookLine(
          leading: const Icon(Icons.circle_outlined, key: ValueKey('lead')),
          title: 'Settled',
          trailing: const Icon(Icons.chevron_right),
          onTap: tap,
        ),
      ),
      (
        'with an amount',
        (tap) => LookMoneyLine(
          leading: const Icon(Icons.circle_outlined, key: ValueKey('lead')),
          title: 'Electricity',
          figure: '₹1,450',
          onTap: tap,
        ),
      ),
    ]) {
      testWidgets(name, (tester) async {
        for (final text in [1.0, 2.0]) {
          var taps = 0;
          await pump(tester, line(() => taps++), width: 360, text: text);
          await tester.tap(find.byKey(const ValueKey('lead')));
          await tester.tapAt(const Offset(358, 30));
          final end = find.byIcon(Icons.chevron_right);
          if (end.evaluate().isNotEmpty) await tester.tap(end);
          final amount = find.text('₹1,450');
          if (amount.evaluate().isNotEmpty) await tester.tap(amount);
          await tester.pump(const Duration(milliseconds: 400));
          expect(taps, 3);
        }
      });
    }

    testWidgets('but a switch or a button at its end is its own', (
      tester,
    ) async {
      var lines = 0;
      var ends = 0;
      await pump(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LookSwitchLine(
              title: 'Hide income',
              on: false,
              onChanged: (_) => ends++,
            ),
            LookLine(
              title: 'Saved filter',
              onTap: () => lines++,
              trailing: IconButton(
                onPressed: () => ends++,
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
        width: 360,
      );
      await tester.tap(find.byType(Switch));
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump(const Duration(milliseconds: 400));
      expect((lines, ends), (0, 2));
    });
  });

  testWidgets('an amount on a block is never broken over two lines', (
    tester,
  ) async {
    for (final width in [320.0, 360.0]) {
      for (final text in [1.0, 1.3, 2.0]) {
        await pump(
          tester,
          LookBlocks([
            for (final (i, figure) in ['₹12,34,567.89', '₹98,765.43'].indexed)
              (
                key: ValueKey(i),
                name: 'Marigold savings',
                figure: figure,
                sub: 'Due Mon 28 Dec',
                weight: 1000.0 - i * 900,
                color: null,
                planet: null,
                striped: false,
                spoken: figure,
                onTap: () {},
              ),
          ]),
          width: width,
          text: text,
        );
        expect(tester.takeException(), isNull);
        for (final figure in ['₹12,34,567.89', '₹98,765.43']) {
          final p = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(figure),
              matching: find.byType(RichText),
            ),
          );
          expect(
            topOf(p, figure.length - 1),
            closeTo(topOf(p, 0), 1),
            reason: '$figure at $width, $text',
          );
          expect(
            tester.getRect(find.text(figure)).right,
            lessThanOrEqualTo(width),
          );
        }
      }
    }
  });

  testWidgets('a category\'s name on its tile is whole', (tester) async {
    final all = [
      for (final c in allCategories)
        if (c.type == TxType.expense) c,
    ];
    for (final width in [320.0, 360.0, 375.0, 390.0, 412.0]) {
      for (final text in [1.0, 1.15, 1.3]) {
        await pump(
          tester,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kLookSide),
            child: CategoryTiles(categories: all, onPick: (_) {}),
          ),
          width: width,
          text: text,
        );
        for (final e in find.byType(RichText).evaluate()) {
          final p = e.renderObject! as RenderParagraph;
          final words = p.text.toPlainText();
          if (words.length < 3) continue;
          expect(
            p.didExceedMaxLines,
            isFalse,
            reason: '$words at $width, $text',
          );
          var at = 0;
          for (final word in words.split(' ')) {
            expect(
              topOf(p, at),
              closeTo(topOf(p, at + word.length - 1), 1),
              reason: '$word at $width, $text',
            );
            at += word.length + 1;
          }
        }
      }
    }
  });
}
