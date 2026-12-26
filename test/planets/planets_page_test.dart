import 'package:expense_tracker/look/look_colors.dart';
import 'package:expense_tracker/look/map_month.dart';
import 'package:expense_tracker/look/planets_page.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/planets/planets_view.dart';
import 'package:expense_tracker/utils/format.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';
import 'page_host.dart';

/// By then it rests: 20 seconds, two to slow down, and up to six more for a
/// name that is still on its way.
const kStill = 29.0;

/// The month as planets: what it says and opens beside the map, and when it
/// draws at all.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadFont();
    keepPictures();
    // One user more, so that the pictures last from test to test.
    PlanetsKeeper.instance.take();
  });

  final month = PageHost.month, before = PageHost.before;
  final name = monthFormat.format(month);

  /// A test on a page of its own.
  void page(
    String what,
    Future<void> Function(WidgetTester tester, PageHost host) body, {
    void Function(PageHost host)? set,
    Future<void> Function(PageHost host)? seed,
  }) => testWidgets(what, (tester) async {
    final host = PageHost(tester);
    set?.call(host);
    await (seed?.call(host) ?? host.seed());
    await host.show();
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
    await body(tester, host);
    expect(tester.takeException(), isNull);
    await host.gone();
  });

  Finder view() => find.byType(PlanetsView, skipOffstage: false);
  PlanetsView planets(WidgetTester tester) => tester.widget(view());
  int ticking() => SchedulerBinding.instance.transientCallbackCount;
  Future<void> poor(PageHost h) =>
      h.seed((p) => PageHost.usual(p, balance: -8250));

  /// Every label a screen reader finds.
  List<String> spoken(WidgetTester tester) {
    final out = <String>[];
    void visit(SemanticsNode n) {
      final d = n.getSemanticsData();
      out.addAll([d.label, d.value, d.hint].where((s) => s.isNotEmpty));
      n.visitChildren((c) {
        visit(c);
        return true;
      });
    }

    visit(
      tester.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode ??
          tester.getSemantics(find.byType(MaterialApp)),
    );
    return out;
  }

  page('says of every category what the map says', (tester, host) async {
    final sound = tester.ensureSemantics();
    await host.pass(5);
    for (final day in [null, 9]) {
      if (day != null) host.player.pick(month, day, 20);
      await host.pass(1);
      final said = <String, String>{};
      for (final c in planets(tester).month.categories) {
        if (c.amount <= 0) continue;
        said[c.name] = fmtMoneyWhole(c.at(day));
        expect(
          find.bySemanticsLabel('${c.name}, ${said[c.name]} spent'),
          findsOneWidget,
        );
      }
      expect(said, hasLength(14));
      final byMap = {
        for (final e
            in day == null
                ? host.finance.expenseByCategory(month)
                : host.finance.expenseByCategoryThrough(month, day))
          e.key.label: fmtMoneyWhole(e.value),
      };
      for (final MapEntry(key: c, value: amount) in said.entries) {
        expect(amount, byMap[c] ?? '₹0', reason: '$c on day $day');
      }
    }
    // The map itself, drawn from the same ledger.
    host.player.close();
    await tester.pumpWidget(
      host.app(
        MapMonth(
          month: month,
          onOpenDetails: ({section}) {},
          onViewCategory: (_, _) {},
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    for (final c in ['Food & Dining', 'Shopping', 'Transport', 'Health']) {
      final e = host.finance
          .expenseByCategory(month)
          .firstWhere((e) => e.key.label == c);
      expect(
        find.bySemanticsLabel('$c, ${fmtMoneyWhole(e.value)}'),
        findsOneWidget,
      );
    }
    sound.dispose();
  });

  group('the foot', () {
    page('this month: the balance, what is left, both buttons', (
      tester,
      host,
    ) async {
      expect(find.text('₹72,450'), findsOneWidget);
      expect(find.text('Balance'), findsOneWidget);
      expect(find.textContaining('left of ₹60,000 this month'), findsOneWidget);
      expect(
        find.textContaining('left once budget bills are paid'),
        findsOneWidget,
      );
      await tester.tap(find.text('₹72,450'));
      await tester.tap(find.textContaining('left of ₹60,000 this month'));
      await tester.tap(find.text('2 to review'));
      await tester.tap(find.text('2 bills due'));
      expect(host.heard, ['balance', 'budget', 'review', 'due']);
    });

    page('a day: what was spent by it, and no balance', (tester, host) async {
      final height = tester.getTopLeft(find.text('2 to review')).dy;
      host.player.pick(month, 9, 20);
      await host.pass(.5);
      final spent = host.finance.expenseInMonthThrough(month, 9);
      expect(find.text(fmtMoneyWhole(spent)), findsOneWidget);
      expect(find.text('spent by 9 $name'), findsOneWidget);
      expect(find.textContaining('left on 9 $name'), findsOneWidget);
      expect(find.text('₹72,450'), findsNothing);
      expect(tester.getTopLeft(find.text('2 to review')).dy, height);
    });

    page('playing never moves the scene or a button', (tester, host) async {
      await host.pass(1);
      final at = tester.getTopLeft(find.text('2 to review'));
      final bottom = planets(tester).bottom;
      host.player.open(month, 20, still: false);
      for (var i = 0; i < 40; i++) {
        await tester.pump(kMapDay ~/ 2);
        expect(tester.getTopLeft(find.text('2 to review')), at);
        expect(planets(tester).bottom, bottom);
      }
      expect(host.player.dayIn(month), isNull);
    });

    page('a month that is over', (tester, host) async {
      expect(find.text('₹6,000'), findsOneWidget);
      expect(
        find.text('spent in ${monthFormat.format(before)}'),
        findsOneWidget,
      );
      expect(find.textContaining('was left of ₹60,000'), findsOneWidget);
      expect(planets(tester).month.bills, isEmpty);
      await tester.tap(find.text('Balance today ₹72,450'));
      expect(host.heard, ['balance']);
      // What waits now is said in any month.
      expect(find.text('2 to review'), findsOneWidget);
      expect(find.text('2 bills due'), findsOneWidget);
    }, set: (h) => h.shown = before);

    page('no budget', (tester, host) async {
      expect(find.text('₹72,450'), findsOneWidget);
      expect(find.textContaining('Tap to set a budget.'), findsOneWidget);
      host.player.pick(month, 9, 20);
      await host.pass(.3);
      final spent = fmtMoneyWhole(host.finance.expenseInMonthThrough(month, 9));
      // Once in large, not again in the line under it.
      expect(find.textContaining(spent), findsOneWidget);
      await tester.tap(find.text('Tap to set a budget.'));
      expect(host.heard, ['budget']);
    }, set: (h) => h.budget = 0);

    page('over the budget it says so in red, in words', (tester, host) async {
      final line = tester.widget<Text>(
        find.textContaining('over the ₹20,000 budget'),
      );
      expect(line.style!.color, LookColors.space.out);
    }, set: (h) => h.budget = 20000);

    page('below zero the balance is red, and every name stays', (
      tester,
      host,
    ) async {
      await host.pass(5);
      final figure = tester.widget<Text>(find.text('−₹8,250'));
      expect(figure.style!.color, LookColors.space.out);
      expect(find.text('Balance, below zero'), findsOneWidget);
      final spent = fmtMoneyWhole(host.finance.budgetSpentInMonth(month));
      expect(find.text('$spent spent this month'), findsOneWidget);
      expect(find.textContaining('left of ₹60,000'), findsOneWidget);
      expect(find.text('2 bills due'), findsOneWidget);
      for (final c in ['Shopping', 'Food & Dining', 'Transport']) {
        expect(find.text(c), findsOneWidget);
      }
      expect(find.text('₹8,200'), findsOneWidget);
    }, seed: poor);

    page('an empty ledger is a star and a way to start', (tester, host) async {
      await host.pass(4);
      expect(find.text('₹0'), findsOneWidget);
      expect(
        planets(tester).month.categories.every((c) => c.amount == 0),
        isTrue,
      );
    }, seed: (h) => h.seed((_) async {}));
  });

  page(
    'one more thing to say stands over the scene',
    (tester, host) async {
      await host.pass(.5);
      final line = tester.getRect(find.text('Plover Bank alerts stopped'));
      expect(line.top, greaterThan(56));
      expect(planets(tester).top, greaterThan(line.bottom));
      await tester.tap(find.text('Plover Bank alerts stopped'));
      expect(host.heard, ['more']);
    },
    set: (h) => h.more = (
      words: 'Plover Bank alerts stopped',
      onTap: () => h.heard.add('more'),
    ),
  );

  group('the card', () {
    page('of a category', (tester, host) async {
      await host.pass(6);
      await tester.tapAt(tester.getCenter(find.text('Food & Dining')));
      await host.pass(3);
      expect(host.hand.isCloseUp, isTrue);
      expect(find.text('₹7,450'), findsWidgets);
      expect(find.text('spent this month'), findsOneWidget);
      expect(find.text('₹4,550 left of ₹12,000'), findsOneWidget);
      // On the card, and beside its moon.
      expect(find.text('Corner Bakery'), findsWidgets);
      final card = find.ancestor(
        of: find.text('Back to orbit'),
        matching: find.byType(TweenAnimationBuilder<double>),
      );
      await tester.tap(
        find.descendant(of: card, matching: find.text('Noodle Bar')),
      );
      await tester.tap(find.text('Open'));
      expect(host.heard, [
        'payment Noodle Bar',
        'category Food & Dining ${month.month}',
      ]);
      // The foot is not there under it.
      expect(find.text('2 to review'), findsNothing);
      await tester.tap(find.text('Back to orbit'));
      await host.pass(1);
      expect(host.hand.isCloseUp, isFalse);
      expect(find.text('2 to review'), findsOneWidget);
    });

    page('over its own budget, and with none', (tester, host) async {
      final hand = planets(tester).controller!;
      await host.pass(1);
      hand.visit('food');
      await host.pass(1);
      final over = tester.widget<Text>(
        find.text('₹3,450 over its ₹4,000 budget'),
      );
      expect(over.style!.color, LookColors.space.out);
      hand.visit('health');
      await host.pass(1);
      expect(find.text('No budget yet'), findsOneWidget);
      host.player.pick(month, 7, 20);
      await host.pass(.3);
      // Nothing in it yet on the 7th.
      expect(find.text('spent by 7 $name'), findsOneWidget);
      expect(find.text('₹0'), findsWidgets);
    }, set: (h) => h.foodLimit = 4000);

    page('of the belt: each one, and the list with just those', (
      tester,
      host,
    ) async {
      await host.pass(1);
      planets(tester).controller!.visit(PlanetsView.smaller);
      await host.pass(1);
      expect(find.text('5 smaller categories'), findsOneWidget);
      expect(find.text('₹1,100'), findsWidgets);
      await tester.tap(find.text('See as a list'));
      expect(
        host.heard.single.replaceFirst('smaller ', '').split(', ').toSet(),
        {'Coffee', 'Laundry', 'Parking', 'Donations', 'Stationery'},
      );
      final card = find.ancestor(
        of: find.text('Back to orbit'),
        matching: find.byType(TweenAnimationBuilder<double>),
      );
      await tester.tap(
        find.descendant(of: card, matching: find.text('Laundry')),
      );
      await host.pass(1);
      expect(find.text('spent this month'), findsOneWidget);
      expect(find.text('Open'), findsOneWidget);
      expect(host.hand.isCloseUp, isTrue);
    });

    page('of a bill, with an amount and without', (tester, host) async {
      final hand = planets(tester).controller!;
      await host.pass(1);
      for (final (i, words) in [(0, '₹899'), (1, 'No amount set')]) {
        final b = planets(tester).month.bills[i];
        hand.visit(PlanetsView.billKey(b.id));
        await host.pass(1);
        expect(find.text(words), findsOneWidget);
        expect(
          find.textContaining(RegExp('^Due .*, in ${b.daysLeft} days\$')),
          findsOneWidget,
        );
        // Only Bills marks one paid.
        expect(find.text('Paid'), findsNothing);
      }
      await tester.tap(find.text('See all bills'));
      expect(host.heard, ['bills']);
    });

    page('Back leaves it once, then has nothing to leave', (
      tester,
      host,
    ) async {
      await host.pass(1);
      expect(host.hand.back(), isFalse);
      planets(tester).controller!.visit('food');
      await host.pass(1);
      expect(host.hand.back(), isTrue);
      await host.pass(1);
      expect(host.hand.back(), isFalse);
    });

    page('paid meanwhile, it is left by itself', (tester, host) async {
      await host.pass(1);
      final b = planets(tester).month.bills.first;
      planets(tester).controller!.visit(PlanetsView.billKey(b.id));
      await host.pass(1);
      expect(find.text('See all bills'), findsOneWidget);
      await host.finance.deleteReminder(host.finance.reminders.first.id);
      await host.pass(1);
      expect(find.text('See all bills'), findsNothing);
      expect(find.text('1 bills due'), findsOneWidget);
    });
  });

  test('a bill\'s date never carries the year', () {
    for (final (due, words) in [
      (DateTime(2026, 12, 30), 'Due Wed 30 Dec, in 4 days'),
      (DateTime(2026, 12, 31), 'Due Thu 31 Dec, in 4 days'),
      (DateTime(2027, 1, 1), 'Due Fri 1 Jan, in 4 days'),
      (DateTime(2026, 6, 15), 'Due Mon 15 Jun, in 4 days'),
    ]) {
      expect(planetsDueWords(due, 4), words);
    }
    expect(planetsDueWords(DateTime(2026, 12, 30), 0), 'Due today, Wed 30 Dec');
    expect(
      planetsDueWords(DateTime(2026, 12, 30), -1),
      '1 day overdue, due Wed 30 Dec',
    );
  });

  group('no tap acts on what is not seen:', () {
    page('the bare parts of the foot, the card and the top bar', (
      tester,
      host,
    ) async {
      await host.pass(6);
      final foot = planets(tester).bottom, size = host.size;
      for (var y = size.height - foot + 2; y < size.height; y += 9) {
        await tester.tapAt(Offset(size.width - 3, y));
        await tester.tapAt(Offset(3, y));
      }
      for (var x = 4.0; x < size.width; x += 30) {
        await tester.tapAt(Offset(x, 20));
      }
      expect(host.heard, isEmpty);
      expect(host.hand.isCloseUp, isFalse);
      planets(tester).controller!.visit('food');
      await host.pass(2);
      final card = tester.getRect(find.text('spent this month'));
      await tester.tapAt(Offset(size.width - 40, card.center.dy));
      await host.pass(1);
      expect(
        host.hand.isCloseUp,
        isTrue,
        reason: 'a tap on the card leaves nothing',
      );
      expect(host.heard, isEmpty);
    });

    page('a second tap where the card just went', (tester, host) async {
      await host.pass(1);
      planets(tester).controller!.visit('food');
      await host.pass(2);
      final at = tester.getCenter(find.text('Back to orbit'));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Back to orbit'), findsNothing);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      expect(host.heard, isEmpty);
      await host.pass(1);
      await tester.tapAt(at);
      expect(host.heard, hasLength(1), reason: 'a later one is meant');
    });

    page('a pinch neither visits nor leaves', (tester, host) async {
      await host.pass(6);
      final where = tester.getCenter(find.text('Shopping'));
      for (final close in [false, true]) {
        if (close) {
          planets(tester).controller!.visit('food');
          await host.pass(3);
        }
        final was = host.hand.isCloseUp;
        final a = await tester.startGesture(where);
        final b = await tester.startGesture(where + const Offset(30, 40));
        await a.moveBy(const Offset(-20, -20));
        await b.moveBy(const Offset(20, 20));
        await a.up();
        await b.up();
        await host.pass(1);
        expect(host.hand.isCloseUp, was);
      }
      expect(host.heard, isEmpty);
    });
  });

  group('the burst', () {
    page(
      'plays once on opening, and is told once',
      (tester, host) async {
        expect(find.text('Pull it together'), findsNothing);
        await host.pass(5.5);
        expect(host.heard, ['burst']);
        expect(find.text('Pull it together'), findsOneWidget);
        expect(find.text('2 to review'), findsOneWidget);
        await tester.tap(find.text('Pull it together'));
        await host.pass(9);
        expect(find.text('Pull it together'), findsNothing);
        // The split of the month is there after it.
        expect(find.text('Food & Dining'), findsOneWidget);
        expect(find.text('₹7,450'), findsOneWidget);
        // Neither another month and back, nor a payment, plays it again.
        host.shown = before;
        await tester.pumpWidget(host.app(host.page()));
        await host.pass(3);
        host.shown = month;
        await tester.pumpWidget(host.app(host.page()));
        await host.pass(9);
        await PageHost.spend(host.finance, 'food', 5, 19);
        await host.pass(9);
        expect(host.heard, ['burst']);
      },
      set: (h) => h.burst = true,
      seed: poor,
    );

    page('can be seen again, from the menu', (tester, host) async {
      await host.pass(2);
      expect(host.heard, isEmpty, reason: 'it was not asked for');
      expect(host.hand.canReplay, isTrue);
      host.hand.replay();
      await host.pass(6);
      expect(host.heard, ['burst']);
    }, seed: poor);

    page(
      'nothing is left to pull together once the money is back',
      (tester, host) async {
        await host.pass(5.5);
        expect(find.text('Pull it together'), findsOneWidget);
        final bank = host.finance.accounts.first.id;
        await host.finance.setManualBalance(bank, 900);
        await host.pass(1);
        expect(find.text('Pull it together'), findsNothing);
      },
      set: (h) => h.burst = true,
      seed: poor,
    );

    page(
      'nor once the picture stands still',
      (tester, host) async {
        await host.pass(5.5);
        expect(find.text('Pull it together'), findsOneWidget);
        PlanetsKeeper.instance.quality = PlanetsQuality.still;
        await tester.pumpWidget(host.app(host.page()));
        host.player.pick(month, 12, 20);
        await host.pass(1);
        expect(find.text('Pull it together'), findsNothing);
        expect(host.hand.canReplay, isFalse);
        PlanetsKeeper.instance.quality = PlanetsQuality.full;
      },
      set: (h) => h.burst = true,
      seed: poor,
    );

    page(
      'left before it burst, it has not played',
      (tester, host) async {
        await host.pass(2);
        await tester.pumpWidget(const SizedBox());
        await host.pass(6);
        expect(host.heard, isEmpty);
      },
      set: (h) => h.burst = true,
      seed: poor,
    );

    page(
      'never without motion',
      (tester, host) async {
        await host.pass(8);
        expect(host.heard, isEmpty);
        expect(host.hand.canReplay, isFalse);
        expect(find.text('Food & Dining'), findsOneWidget);
      },
      set: (h) => h
        ..burst = true
        ..still = true,
      seed: poor,
    );

    page('nor when the balance only drops while it is open', (
      tester,
      host,
    ) async {
      await host.pass(1);
      final bank = host.finance.accounts.first.id;
      await host.finance.setManualBalance(bank, -500);
      await host.pass(8);
      expect(planets(tester).month.balance, lessThan(0));
      expect(host.heard, isEmpty);
    }, set: (h) => h.burst = true);
  });

  group('it draws only while it is seen:', () {
    page('not under a sheet, a dialog or a page', (tester, host) async {
      await host.pass(1);
      expect(ticking(), greaterThan(0));
      Future<void> covered(Future<void> Function() open) async {
        await open();
        await host.pass(1);
        final s = planets(tester).controller!.debugScene!;
        final at = s.time;
        await host.pass(1);
        expect(s.time, at);
        host.navigator.currentState!.pop();
        await host.pass(1);
        expect(s.time, greaterThan(at));
      }

      final context = tester.element(view());
      await covered(() async {
        showModalBottomSheet<void>(
          context: context,
          builder: (_) => const SizedBox(height: 200),
        );
      });
      await covered(() async {
        showDialog<void>(context: context, builder: (_) => const Dialog());
      });
      await covered(() async {
        host.navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        );
      });
    });

    page('not on another tab or locked, nor back from the background there', (
      tester,
      host,
    ) async {
      await host.pass(1);
      host.onScreen = false;
      await tester.pumpWidget(host.app(host.page()));
      await host.pass(.5);
      final s = planets(tester).controller!.debugScene!, at = s.time;
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await host.pass(1);
      expect(s.time, at);
      expect(ticking(), 0);
      host.onScreen = true;
      await tester.pumpWidget(host.app(host.page()));
      await host.pass(1);
      expect(s.time, greaterThan(at));
    });

    page('and rests after a while, until something is done', (
      tester,
      host,
    ) async {
      await host.pass(kStill);
      expect(ticking(), 0);
      planets(tester).controller!.visit('food');
      await host.pass(1);
      expect(ticking(), greaterThan(0));
      expect(host.hand.isCloseUp, isTrue);
      await host.pass(kStill);
      expect(ticking(), 0);
      expect(host.hand.back(), isTrue);
      await host.pass(3);
      expect(host.hand.isCloseUp, isFalse);
      expect(planets(tester).controller!.debugScene!.close, lessThan(.05));
      await host.pass(kStill);
      host.player.open(month, 20, still: false);
      await host.pass(1);
      expect(ticking(), greaterThan(0), reason: 'the days play');
    });

    page('and never with Save battery off', (tester, host) async {
      await host.pass(40);
      expect(ticking(), greaterThan(0));
    }, set: (h) => h.rests = false);
  });

  page('turned on its side, scrolled and back, it lives on', (
    tester,
    host,
  ) async {
    await host.pass(1);
    host.size = const Size(700, 390);
    await host.resize();
    await tester.dragFrom(const Offset(350, 380), const Offset(0, -900));
    await host.pass(1);
    final s = planets(tester).controller!.debugScene!;
    var at = s.time;
    await host.pass(1);
    expect(s.time, at, reason: 'scrolled away');
    host.size = const Size(390, 700);
    await host.resize();
    at = s.time;
    await host.pass(1);
    expect(s.time, greaterThan(at));
    planets(tester).controller!.visit('food');
    await host.pass(1);
    expect(find.text('Back to orbit'), findsOneWidget);
  }, set: (h) => h.rests = false);

  group('the player', () {
    page('ends on the whole month under a sheet and in another month', (
      tester,
      host,
    ) async {
      await host.pass(1);
      host.player.open(month, 20, still: false);
      await host.pass(.5);
      expect(host.player.playsIn(month), isTrue);
      showModalBottomSheet<void>(
        context: tester.element(view()),
        builder: (_) => const SizedBox(height: 200),
      );
      await host.pass(.5);
      expect(host.player.playsIn(month), isFalse);
      expect(host.player.dayIn(month), isNull);
      host.navigator.currentState!.pop();
      await host.pass(1);
      host.player.pick(month, 9, 20);
      await host.pass(.2);
      host.shown = before;
      await tester.pumpWidget(host.app(host.page()));
      await host.pass(.2);
      expect(host.player.dayIn(month), isNull);
    });
  });

  page(
    'hidden income is neither shown nor spoken',
    (tester, host) async {
      final sound = tester.ensureSemantics();
      await host.pass(5);
      void clean() {
        for (final s in spoken(tester)) {
          expect(
            s,
            isNot(
              matches(RegExp('88[,]?123|Salary|income', caseSensitive: false)),
            ),
          );
        }
        for (final t in tester.widgetList<Text>(find.byType(Text))) {
          expect(t.data ?? '', isNot(contains('88,123')));
        }
      }

      clean();
      expect(
        spoken(tester).where((s) => s.contains('Food & Dining')),
        isNotEmpty,
      );
      for (final id in ['food', PlanetsView.smaller]) {
        planets(tester).controller!.visit(id);
        await host.pass(2);
        clean();
      }
      host.player.pick(month, 9, 20);
      await host.pass(1);
      clean();
      sound.dispose();
    },
    seed: (h) => h.seed((p) async {
      await PageHost.usual(p);
      await p.addTransaction(
        type: TxType.income,
        categoryId: 'salary',
        amount: 88123,
        note: 'Pay',
        date: PageHost.on(1),
      );
    }, {'hide_income_v1': true}),
  );

  page('a screen reader hears the month, and flies to a planet', (
    tester,
    host,
  ) async {
    final sound = tester.ensureSemantics();
    await host.pass(5);
    expect(find.bySemanticsLabel('$name as planets'), findsOneWidget);
    expect(find.bySemanticsLabel('Your balance, ₹72,450'), findsOneWidget);
    tester.semantics.tap(find.semantics.byLabel('Food & Dining, ₹7,450 spent'));
    await host.pass(2);
    expect(find.bySemanticsLabel('Open Food & Dining'), findsOneWidget);
    sound.dispose();
  });

  page('it is dark in the light theme too', (tester, host) async {
    final t = tester.widget<Text>(find.text('₹72,450'));
    expect(t.style!.color, LookColors.space.ink);
    final button = tester.widget<Text>(find.text('2 to review'));
    expect(button.style!.color, LookColors.space.ink);
  }, set: (h) => h.light = true);

  group('it fits', () {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final text in [1.0, 1.3, 2.0]) {
        // Where every name has no room in the scene, all are listed under it.
        final list = width / text < 290;
        page(
          '$width wide at text $text',
          (tester, host) async {
            await host.pass(1);
            for (final id in [null, 'food', PlanetsView.smaller]) {
              id == null
                  ? host.hand.back()
                  : planets(tester).controller!.visit(id);
              await host.pass(1);
              expect(tester.takeException(), isNull);
              final shown = tester.getSize(view());
              if (!list) {
                final v = planets(tester);
                expect(
                  shown.height - v.top - v.bottom,
                  greaterThan(150),
                  reason: 'room for the scene, $id',
                );
              } else {
                expect(shown.height, greaterThanOrEqualTo(260));
              }
            }
            host.hand.back();
            await host.pass(1);
            if (!list) return;
            // Every category and bill at its full size, and nothing cut.
            for (final c in planets(tester).month.categories) {
              if (c.amount <= 0) continue;
              final row = find.descendant(
                of: find.byType(SingleChildScrollView),
                matching: find.text(c.name),
              );
              expect(row, findsWidgets, reason: c.name);
            }
            await tester.ensureVisible(find.text('Insurance').last);
            await host.pass(.5);
            await tester.tap(find.text('Insurance').last);
            expect(host.heard, ['bills']);
            // Scrolled away, it does not go on drawing.
            expect(planets(tester).controller!.debugScene, isNotNull);
            final s = planets(tester).controller!.debugScene!, at = s.time;
            await host.pass(1);
            expect(s.time, at);
          },
          set: (h) => h
            ..size = Size(width, 640)
            ..text = text,
        );
      }
    }
  });

  page('a play ends when the app leaves the screen', (tester, host) async {
    host.player.open(month, 20, still: false);
    await host.pass(.5);
    expect(host.player.playsIn(month), isTrue);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    expect(host.player.playsIn(month), isFalse);
    expect(host.player.dayIn(month), isNull);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
  });

  page('a phone that was slow once starts at that level the next time', (
    tester,
    host,
  ) async {
    planets(tester).onQuality!(PlanetsQuality.softer);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(host.app(host.page()));
    await tester.pump();
    expect(planets(tester).quality, PlanetsQuality.softer);
    PlanetsKeeper.instance.quality = PlanetsQuality.full;
  });

  testWidgets('a phone that cannot draw it hears so', (tester) async {
    final host = PageHost(tester);
    await host.seed();
    final keeper = PlanetsKeeper.instance;
    keeper
      ..leave()
      ..drop();
    expect(keeper.art, isNull);
    final was = PlanetArt.debugKeep;
    PlanetArt.debugKeep = (_, _) => throw StateError('no such thing');
    tester.view.physicalSize = host.size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(host.app(host.page()));
      for (var i = 0; i < 300 && host.heard.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    PlanetArt.debugKeep = was;
    expect(host.heard, ['failed']);
    expect(tester.takeException(), isNull);
    // The buttons still answer while Home changes back.
    await tester.tap(find.text('2 to review'));
    expect(host.heard.last, 'review');
    await host.gone();
    keeper.take();
  });

  testWidgets('the pictures go a minute after, not under a page', (
    tester,
  ) async {
    final host = PageHost(tester);
    await host.seed();
    await host.show();
    final keeper = PlanetsKeeper.instance;
    keeper.leave();
    final art = keeper.art!;
    void memory() => keeper.didHaveMemoryPressure();
    memory();
    keeper.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(keeper.art, same(art), reason: 'a page draws with them');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 50));
    expect(keeper.art, same(art));
    // Back within the minute: the same ones, at once.
    await tester.pumpWidget(host.app(host.page()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 30));
    expect(keeper.art, same(art));
    expect(find.text('Lighting the star'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 61));
    expect(keeper.art, isNull);
    expect(art.sky.debugDisposed, isTrue);
    // Or at once, when the phone is short of memory.
    await host.show();
    await tester.pumpWidget(const SizedBox());
    expect(keeper.art, isNotNull);
    memory();
    expect(keeper.art, isNull);
    await host.gone();
    keeper.take();
  });

  testWidgets('gone while it was still painting, they are let go too', (
    tester,
  ) async {
    final host = PageHost(tester);
    await host.seed();
    final keeper = PlanetsKeeper.instance;
    keeper
      ..leave()
      ..drop();
    tester.view.physicalSize = host.size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(host.app(host.page()));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 300 && keeper.art == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(keeper.art, isNotNull);
    keeper.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(keeper.art, isNull);
    await host.gone();
    keeper.take();
  });
}
