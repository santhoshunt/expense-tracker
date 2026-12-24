import 'dart:convert';

import 'transaction.dart';

/// Most favourites kept.
const int kMaxFavourites = 20;

/// A payment saved under a name, to start a new entry from: a chip on the
/// add sheet fills the form with it.
class Favourite {
  /// `fav_<microseconds>_<seq>`, minted by the provider.
  final String id;
  final String name;

  /// Gives the entry its kind and direction too.
  final String categoryId;

  /// The direction it was saved with, for when [categoryId] is gone.
  final TxType type;

  /// In ₹, on a points wallet too; null is typed each time.
  final double? amount;

  /// Paid to, or Received from on income; empty when none.
  final String payee;
  final String note;

  /// As typed, like a row's ([Tx.tags]).
  final List<String> tags;
  final String? accountId;

  /// See [Tx.walletCounted] and [Tx.cashbackOff].
  final bool walletCounted;
  final bool cashbackOff;

  const Favourite({
    required this.id,
    required this.name,
    required this.categoryId,
    required this.type,
    this.amount,
    this.payee = '',
    this.note = '',
    this.tags = const [],
    this.accountId,
    this.walletCounted = false,
    this.cashbackOff = false,
  });

  /// Its category, or "Other" of its direction when that is gone.
  TxCategory get category => categoryById(categoryId, fallbackType: type);

  Favourite copyWith({
    String? name,
    String? categoryId,
    double? amount,
    bool clearAmount = false,
    List<String>? tags,
    String? accountId,
    bool clearAccountId = false,
  }) => Favourite(
    id: id,
    name: name ?? this.name,
    categoryId: categoryId ?? this.categoryId,
    type: type,
    amount: clearAmount ? null : amount ?? this.amount,
    payee: payee,
    note: note,
    tags: tags ?? this.tags,
    accountId: clearAccountId ? null : accountId ?? this.accountId,
    walletCounted: walletCounted,
    cashbackOff: cashbackOff,
  );

  /// Whether [other] is the same favourite under another id.
  bool sameAs(Favourite other) =>
      jsonEncode(toJson()..remove('id')) ==
      jsonEncode(other.toJson()..remove('id'));

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'categoryId': categoryId,
    'type': type.name,
    if (amount != null) 'amount': amount,
    if (payee.isNotEmpty) 'payee': payee,
    if (note.isNotEmpty) 'note': note,
    if (tags.isNotEmpty) 'tags': tags,
    if (accountId != null) 'accountId': accountId,
    if (walletCounted) 'walletCounted': true,
    if (cashbackOff) 'cashbackOff': true,
  };

  /// Tolerant: null for an entry with no id, name or category; a missing or
  /// wrongly typed part reads as unset, and a missing direction as expense.
  static Favourite? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String text(String key) => switch (raw[key]) {
      final String s => s.trim(),
      _ => '',
    };
    final id = text('id');
    final name = text('name');
    final categoryId = text('categoryId');
    if (id.isEmpty || name.isEmpty || categoryId.isEmpty) return null;
    final amount = raw['amount'];
    final tags = raw['tags'];
    final accountId = text('accountId');
    return Favourite(
      id: id,
      name: name,
      categoryId: categoryId,
      type: raw['type'] == TxType.income.name ? TxType.income : TxType.expense,
      amount: amount is num && amount.isFinite && amount > 0
          ? amount.toDouble()
          : null,
      payee: normalizePayee(text('payee')),
      note: text('note'),
      tags: tags is List ? normalizeTags(tags.whereType<String>()) : const [],
      accountId: accountId.isEmpty ? null : accountId,
      walletCounted: raw['walletCounted'] == true,
      cashbackOff: raw['cashbackOff'] == true,
    );
  }
}
