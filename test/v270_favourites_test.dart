import 'dart:convert';

import 'package:flutter/material.dart' show Color, Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The failing store below extends the plugin's in-memory store, which only
// the platform interface exports. shared_preferences brings it in.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:expense_tracker/models/account.dart';
import 'package:expense_tracker/models/favourite.dart';
import 'package:expense_tracker/models/transaction.dart';
import 'package:expense_tracker/providers/finance_provider.dart';

import 'v270_test_utils.dart';

/// The in-memory store, except that the first write to a key ending in
/// [failKey] reports false.
class _FailOnceStore extends InMemorySharedPreferencesStore {
  _FailOnceStore(this.failKey) : super.empty();

  final String failKey;
  bool armed = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (armed && key.endsWith(failKey)) {
      armed = false;
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}

/// v2.7.0 favourites in the provider: stored, backed up, and following
/// their account, category and tags.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(resetStore);

  const key = 'favourites_v1';

  Favourite fav(
    String id,
    String name, {
    String categoryId = 'food',
    double? amount = 60,
    List<String> tags = const [],
    String? accountId,
  }) => Favourite(
    id: id,
    name: name,
    categoryId: categoryId,
    type: TxType.expense,
    amount: amount,
    payee: 'Larkspur Tea',
    note: 'Two cups',
    tags: tags,
    accountId: accountId,
    walletCounted: true,
    cashbackOff: true,
  );

  List<String> names(FinanceProvider p) => [
    for (final f in p.favourites) f.name,
  ];

  Map<String, dynamic> exported(FinanceProvider p) =>
      jsonDecode(jsonEncode(p.exportData())) as Map<String, dynamic>;

  test('the model keeps every part, and leaves unset parts out', () {
    final f = fav('fav_1_0', 'Tea', tags: ['Office'], accountId: 'a1');
    final back = Favourite.fromJson(jsonDecode(jsonEncode(f)))!;
    expect(back.toJson(), f.toJson());
    expect(back.amount, 60);
    expect(back.payee, 'Larkspur Tea');
    expect(back.tags, ['Office']);
    expect(back.walletCounted, isTrue);
    expect(back.cashbackOff, isTrue);
    const bare = Favourite(
      id: 'f',
      name: 'Bare',
      categoryId: 'salary',
      type: TxType.income,
    );
    expect(bare.toJson(), {
      'id': 'f',
      'name': 'Bare',
      'categoryId': 'salary',
      'type': 'income',
    });
    expect(Favourite.fromJson(bare.toJson())!.type, TxType.income);
  });

  test('a category that is gone reads as Other of the saved direction', () {
    for (final (type, other) in [
      (TxType.expense, 'other_expense'),
      (TxType.income, 'other_income'),
    ]) {
      final f = Favourite(id: 'f', name: 'x', categoryId: 'gone', type: type);
      expect(f.category.id, other);
    }
  });

  test('the model reads a damaged entry tolerantly', () {
    expect(Favourite.fromJson('nope'), isNull);
    expect(Favourite.fromJson({'id': 'f', 'name': 'No category'}), isNull);
    expect(Favourite.fromJson({'id': 'f', 'categoryId': 'food'}), isNull);
    expect(Favourite.fromJson({'name': 'x', 'categoryId': 'food'}), isNull);
    final f = Favourite.fromJson({
      'id': 'f',
      'name': ' Tea ',
      'categoryId': 'food',
      'amount': -4,
      'payee': 9,
      'tags': ['Office', 3, 'office'],
      'walletCounted': 'yes',
    })!;
    expect(f.name, 'Tea');
    expect(f.amount, isNull);
    expect(f.payee, '');
    expect(f.tags, ['Office']);
    expect(f.walletCounted, isFalse);
  });

  test('a favourite persists, is replaced by id and deleted, up to '
      '$kMaxFavourites', () async {
    final p = await loaded();
    final first = p.newFavouriteId();
    expect(first, startsWith('fav_'));
    expect(p.newFavouriteId(), isNot(first));
    await p.saveFavourite(fav(first, 'Tea'));
    await p.saveFavourite(fav('b', 'Bus'));
    final again = await loaded();
    expect(names(again), ['Tea', 'Bus']);
    expect(again.favourites.first.toJson(), fav(first, 'Tea').toJson());
    await again.saveFavourite(again.favourites.first.copyWith(name: 'Chai'));
    await again.deleteFavourite('b');
    await again.deleteFavourite('none');
    expect(names(await loaded()), ['Chai']);

    for (var i = 0; i < kMaxFavourites + 3; i++) {
      await again.saveFavourite(fav('n$i', 'N$i'));
    }
    expect(again.favourites, hasLength(kMaxFavourites));
    // A full list still takes an edit.
    await again.saveFavourite(again.favourites.first.copyWith(name: 'Tea'));
    expect(names(again).first, 'Tea');
  });

  test('an unreadable stored list warns and stays as stored until a restore '
      'that carries favourites', () async {
    SharedPreferences.setMockInitialValues({key: '{broken'});
    final p = await loaded();
    expect(p.favourites, isEmpty);
    expect(p.loadWarnings, ['favourites']);
    await p.addSavedTag('Diwali', null);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(key), '{broken');
    expect(prefs.getString('${key}_corrupt'), '{broken');
    await p.importData({
      ...p.exportData(),
      'favourites': [fav('f1', 'Tea').toJson()],
    }, replace: true);
    expect(p.loadWarnings, isEmpty);
    expect(prefs.getString(key), contains('Tea'));
    expect(prefs.getString('${key}_corrupt'), isNull);
  });

  group('the backup', () {
    test('carries favourites', () async {
      final p = await loaded();
      await p.saveFavourite(fav('f1', 'Tea'));
      final data = exported(p);
      expect(data['version'], FinanceProvider.backupVersion);
      expect(data['favourites'], [fav('f1', 'Tea').toJson()]);
    });

    test('replace takes them, merge adds missing ids, an older file keeps '
        "the device's, a factory reset clears them", () async {
      final source = await loaded();
      await source.saveFavourite(fav('f1', 'Tea'));
      final data = exported(source);

      SharedPreferences.setMockInitialValues({});
      final p = await loaded();
      await p.saveFavourite(fav('f9', 'Bus'));
      await p.importData({
        ...data,
        'favourites': [
          fav('f9', 'Renamed elsewhere').toJson(),
          {'id': 'f5'},
          fav('f1', 'Tea').toJson(),
        ],
      }, replace: false);
      expect(names(p), ['Bus', 'Tea']);
      expect(names(await loaded()), ['Bus', 'Tea']);

      await p.importData(data, replace: true);
      expect(names(p), ['Tea']);

      final older = {...data, 'version': 38}..remove('favourites');
      await p.importData(older, replace: true);
      expect(names(p), ['Tea']);

      await p.clearAll();
      expect(names(p), ['Tea'], reason: 'the ledger only');
      await p.clearAll(includeConfig: true);
      expect(p.favourites, isEmpty);
      expect((await loaded()).favourites, isEmpty);
    });

    test('a merge stops at $kMaxFavourites, the device first', () async {
      final p = await loaded();
      for (var i = 0; i < kMaxFavourites - 1; i++) {
        await p.saveFavourite(fav('d$i', 'D$i'));
      }
      await p.importData({
        ...exported(p),
        'favourites': [fav('x1', 'X1').toJson(), fav('x2', 'X2').toJson()],
      }, replace: false);
      expect(p.favourites, hasLength(kMaxFavourites));
      expect(names(p).last, 'X1');
    });

    test('a merge skips an identical favourite and numbers a different one '
        'whose name is taken, once', () async {
      final p = await loaded();
      await p.saveFavourite(fav('here', 'Tea'));
      final file = {
        ...exported(p),
        'favourites': [
          fav('same', 'Tea').toJson(),
          fav('dear', 'TEA', amount: 90).toJson(),
          fav('cheap', 'Tea', amount: 10).toJson(),
        ],
      };
      await p.importData(file, replace: false);
      expect(names(p), ['Tea', 'TEA 2', 'Tea 3']);
      expect([for (final f in p.favourites) f.amount], [60, 90, 10]);
      await p.importData(file, replace: false);
      expect(names(p), ['Tea', 'TEA 2', 'Tea 3']);
    });

    test('a merged favourite follows an account that folded in', () async {
      Map<String, dynamic> file(Object account, Object favourites) => {
        'app': 'expense_tracker',
        'version': 39,
        'transactions': <Object>[],
        'accounts': [account],
        'favourites': favourites,
      };
      Account bank(String id) => Account(
        id: id,
        name: 'Plum',
        type: AccountType.bank,
        keys: {'PLUM:7314'},
      );
      final p = await loaded();
      await p.importData(
        file(bank('here').toJson(), <Object>[]),
        replace: true,
      );
      await p.importData(
        file(bank('there').toJson(), [
          fav('f1', 'Tea', accountId: 'there').toJson(),
        ]),
        replace: false,
      );
      expect(p.favourites.single.accountId, 'here');
    });

    test(
      'an amount that is too large rejects the file and changes nothing',
      () async {
        final p = await loaded();
        await p.saveFavourite(fav('f1', 'Tea'));
        await expectLater(
          p.importData({
            ...exported(p),
            'favourites': [fav('f2', 'Huge', amount: 2e12).toJson()],
          }, replace: true),
          throwsFormatException,
        );
        expect(names(p), ['Tea']);
      },
    );

    test('a replace whose save fails puts them back', () async {
      // The key written after the favourites: they have landed by then.
      final failing = _FailOnceStore('subscription_pins_v1');
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = failing;
      final p = await loaded();
      await p.saveFavourite(fav('f1', 'Tea'));
      failing.armed = true;
      await expectLater(
        p.importData({
          ...exported(p),
          'favourites': [fav('f2', 'Bus').toJson()],
        }, replace: true),
        throwsFormatException,
      );
      expect(names(p), ['Tea']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(key), contains('Tea'));
      expect(prefs.getString(key), isNot(contains('Bus')));
    });
  });

  group('follows', () {
    test('an account merge, and an account delete clears it', () async {
      final p = await loaded();
      final a = await p.addAccount(name: 'A', type: AccountType.bank);
      final b = await p.addAccount(name: 'B', type: AccountType.bank);
      await p.saveFavourite(fav('f1', 'Tea', accountId: b));
      await p.mergeAccounts(b, a);
      expect((await loaded()).favourites.single.accountId, a);
      await p.deleteAccount(a);
      expect(p.favourites.single.accountId, isNull);
      expect((await loaded()).favourites.single.accountId, isNull);
    });

    test('a category delete to its target or Other, with Undo', () async {
      final p = await loaded();
      Future<String> custom(String label, TxType type) => p.addCategory(
        label: label,
        type: type,
        icon: Icons.star,
        color: const Color(0xFF50D1AA),
      );
      final out = await custom('Crafts', TxType.expense);
      final into = await custom('Side job', TxType.income);
      await p.saveFavourite(fav('f1', 'Yarn', categoryId: out));
      await p.saveFavourite(fav('f2', 'Gig', categoryId: into));
      await p.saveFavourite(fav('f3', 'Tea'));
      List<String> cats(FinanceProvider p) => [
        for (final f in p.favourites) f.categoryId,
      ];

      final moved = await p.deleteCategory(out, moveTo: 'transport');
      expect(cats(p), ['transport', into, 'food']);
      expect(cats(await loaded()), ['transport', into, 'food']);
      await p.restoreCategory(moved);
      expect(cats(p), [out, into, 'food']);

      // A target of the other direction would flip it; Other keeps it.
      final flipped = await p.deleteCategory(out, moveTo: 'salary');
      expect(cats(p).first, 'other_expense');
      await p.restoreCategory(flipped);
      await p.deleteCategory(into);
      expect(cats(p), [out, 'other_income', 'food']);
      expect(cats(await loaded()), [out, 'other_income', 'food']);
    });

    test('a tag rename, a new spelling, a merge and a delete, with '
        'restoreFavouriteTags', () async {
      final p = await loaded();
      await p.saveFavourite(fav('f1', 'Tea', tags: ['Office', 'Holiday']));
      await p.saveFavourite(fav('f2', 'Bus'));
      List<String> tags(FinanceProvider p) => p.favourites.first.tags;

      await p.renameTag('Office', 'OFFICE');
      expect(tags(p), ['OFFICE', 'Holiday']);
      expect(tags(await loaded()), ['OFFICE', 'Holiday']);
      await p.renameTag('OFFICE', 'Work');
      expect(tags(p), ['Work', 'Holiday']);
      final before = p.favourites;
      await p.renameTag('Work', 'Holiday');
      expect(tags(p), ['Holiday'], reason: 'once');
      expect(identical(p.favourites.last, before.last), isTrue);
      // Saved, renamed and deleted before the Undo: only the tags go back.
      await p.saveFavourite(fav('f3', 'Milk', tags: ['Home']));
      await p.saveFavourite(p.favourites.first.copyWith(name: 'Chai'));
      await p.deleteFavourite('f2');
      await p.restoreFavouriteTags(before);
      expect(names(await loaded()), ['Chai', 'Milk']);
      expect(tags(await loaded()), ['Work', 'Holiday']);
      expect(p.favourites.last.tags, ['Home']);
      await p.deleteTag('work');
      expect(tags(p), ['Holiday']);
      expect(tags(await loaded()), ['Holiday']);
    });
  });
}
