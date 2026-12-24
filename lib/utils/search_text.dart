import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:intl/intl.dart';

import '../models/transaction.dart';
import '../services/recurring_detector.dart';
import 'format.dart';

/// Lowercases and flattens every run of punctuation/whitespace to one
/// space, so "NETFLIX.COM", "netflix com" and the Top-merchants identity
/// (`recurringKeyOf` uses the same rule) all compare equal.
String normalizeSearchText(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

/// Everything a free-text search may match on one row, already normalized.
///
/// Beyond the note, the payee, SMS body and sender this carries the category
/// label, the account name, the merchant label (plus any user alias), the tags, the
/// people on a split or the person of a loan or repayment, and the amount in
/// several spellings: "125000", "125000.00", the formatted "₹1,25,000.00",
/// the Indian grouping "1,25,000" and the Western "125,000.00", so a typed
/// "125000", "125,000" or "1,25,000" all land.
String searchHaystack(Tx t, {String? accountName, String? merchantAlias}) {
  final parts = <String>[
    t.note,
    t.payee,
    t.smsBody,
    t.sender,
    t.category.label,
    accountName ?? '',
    merchantDisplayLabel(t),
    merchantAlias ?? '',
    ...t.tags,
    for (final p in t.people) p.name,
    t.person ?? '',
    t.amount.toStringAsFixed(2),
    t.amount.round().toString(),
    fmtMoney(t.amount),
    _indianWhole.format(t.amount),
    _indianFixed.format(t.amount),
    _westernFixed.format(t.amount),
  ];
  return normalizeSearchText(parts.join(' '));
}

/// Times [rowSearchText] has built a row's text rather than reused it.
@visibleForTesting
int searchTextBuilds = 0;

/// What [rowSearchText] built for one row, with everything outside the row
/// that the text was read from.
class _RowText {
  final String text;
  final String? accountName;
  final String categoryLabel;
  final bool transfer;
  final String? identity;
  final String? alias;

  const _RowText({
    required this.text,
    required this.accountName,
    required this.categoryLabel,
    required this.transfer,
    required this.identity,
    required this.alias,
  });
}

/// Keyed by the row object: an edit replaces the row, so its text goes
/// with it, and a row nobody holds any more frees its entry.
final Expando<_RowText> _rowTexts = Expando('rowSearchText');

/// [searchHaystack] for [t], built once and kept with the row.
///
/// Building one runs the merchant regex over the alert, so the ledger, the
/// global search and the Cockpit Results share one copy per row. The text
/// also reads three things the row does not hold: its account's name, its
/// category's label (a rename keeps the row) and the user's name for its
/// merchant, looked up through [alias] by the merchant identity, which
/// itself turns on whether the category is a transfer. The kept text is
/// used only while all of those still read the same.
String rowSearchText(Tx t, {String? accountName, MerchantAliasLookup? alias}) {
  final label = t.category.label;
  final transfer = isTransferCategory(t.categoryId);
  final kept = _rowTexts[t];
  if (kept != null &&
      kept.accountName == accountName &&
      kept.categoryLabel == label &&
      kept.transfer == transfer) {
    final identity = kept.identity;
    final named = identity == null ? null : alias?.call(identity);
    if (named == kept.alias) return kept.text;
  }
  searchTextBuilds++;
  final identity = merchantIdentityOf(t);
  final named = identity == null ? null : alias?.call(identity);
  final text = searchHaystack(
    t,
    accountName: accountName,
    merchantAlias: named,
  );
  _rowTexts[t] = _RowText(
    text: text,
    accountName: accountName,
    categoryLabel: label,
    transfer: transfer,
    identity: identity,
    alias: named,
  );
  return text;
}

/// Why [t] matched the normalized query [q] when the row's visible text
/// does not show it: "paid to SWIGGY", "note says …", "account …",
/// "alert says …" or "alert from …". Null when the title, category label,
/// first note line, tags, people, payer or amount already shows the match,
/// or when no field explains it. [title] is the row's title as the tile
/// draws it and [accountName] its account's name.
String? searchMatchNote(Tx t, String q, {String? title, String? accountName}) {
  if (q.isEmpty) return null;
  bool has(String? s) => s != null && normalizeSearchText(s).contains(q);
  final visible = <String?>[
    title,
    t.category.label,
    t.note.split('\n').first,
    ...t.tags,
    for (final p in t.people) p.name,
    t.person,
    ..._amountSpellings(t.amount),
  ];
  if (visible.any(has)) return null;
  final fields = <(String, String?)>[
    ('paid to', t.payee),
    ('note says', t.note),
    ('account', accountName),
    ('alert says', t.smsBody),
    ('alert from', t.sender),
  ];
  for (final (prefix, raw) in fields) {
    if (raw == null || !has(raw)) continue;
    final excerpt = _matchExcerpt(raw, q);
    if (excerpt != null) return '$prefix $excerpt';
  }
  return null;
}

/// The six amount spellings [searchHaystack] carries.
List<String> _amountSpellings(double a) => [
  a.toStringAsFixed(2),
  a.round().toString(),
  fmtMoney(a),
  _indianWhole.format(a),
  _indianFixed.format(a),
  _westernFixed.format(a),
];

/// The words of [raw] that hold the normalized query [q], as written there,
/// cut to 23 characters plus "…" when longer than 24.
String? _matchExcerpt(String raw, String q) {
  final pattern =
      '[A-Za-z0-9]*'
      '${q.split(' ').map(RegExp.escape).join('[^A-Za-z0-9]+')}'
      '[A-Za-z0-9]*';
  final m = RegExp(pattern, caseSensitive: false).firstMatch(raw);
  if (m == null) return null;
  final text = m.group(0)!;
  return text.length > 24 ? '${text.substring(0, 23)}…' : text;
}

/// Lakh grouping as Indian banks write amounts: "1,25,000" (decimals only
/// when the amount has them) and "1,25,000.00".
final NumberFormat _indianWhole = NumberFormat.decimalPattern('en_IN');
final NumberFormat _indianFixed = NumberFormat('#,##,##0.00', 'en_IN');

/// Thousands grouping, "125,000.00", for a query typed that way.
final NumberFormat _westernFixed = NumberFormat('#,##0.00', 'en_US');
