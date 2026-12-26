import 'dart:async';
import 'dart:collection' show UnmodifiableListView, UnmodifiableMapView;
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/account.dart';
import '../models/card_rewards.dart';
import '../models/category_group.dart';
import '../models/default_rules.dart';
import '../models/emi_plan.dart';
import '../models/favourite.dart';
import '../models/heatmap_filter.dart';
import '../models/import_rule.dart';
import '../models/reminder.dart';
import '../models/saved_filter.dart';
import '../models/spend_budget.dart';
import '../models/subscription_cycle.dart';
import '../models/transaction.dart';
import '../services/balance_gap.dart';
import '../services/budget.dart';
import '../services/card_bill.dart';
import '../services/card_rewards.dart';
import '../services/category_guess.dart';
import '../services/import_health.dart' show kImportHealthKey;
import '../services/ledger_store.dart';
import '../services/recurring_detector.dart';
import '../services/refund_matching.dart';
import '../services/reminder_schedule.dart';
import '../services/review_queue.dart';
import '../services/savings_goal.dart' show signedOn;
import '../services/sms_parser.dart';
import '../services/stable_hash.dart';
import '../services/transfer_pairing.dart';
import '../utils/dates.dart';
import '../utils/figma_palette.dart';
import '../utils/fiscal_year.dart';

/// Most Paid to suggestions [FinanceProvider.recentPayees] offers.
const int kRecentPayeeLimit = 8;

/// What [FinanceProvider.recordCardPayment] did, so a snackbar Undo can
/// reverse all of it: delete [txId] (which unlinks the pair), restore
/// [bankLegBefore]'s pre-pair copy when non-null, and put [prevPaidMonth]
/// back via setCardBillPaidMonth.
typedef CardPaymentResult = ({
  String txId,
  String? pairId,
  Tx? bankLegBefore,
  String? prevPaidMonth,
});

/// What [FinanceProvider.moveToCash] did, so an Undo
/// ([FinanceProvider.undoCashMoves]) can reverse it: delete the Transfer in
/// leg [txId], restore the bank row's pre-pair copy [bankLegBefore], and
/// delete [createdAccountId] when the move made that Cash account and it is
/// still empty. [cashAccountId] is the Cash account the leg landed on.
typedef CashMove = ({
  String txId,
  Tx bankLegBefore,
  String cashAccountId,
  String? createdAccountId,
});

/// What [FinanceProvider.splitTransaction] or [FinanceProvider.mergeSplit]
/// changed, so a snackbar Undo can hand it to
/// [FinanceProvider.undoSplitChange]: copies of the rows as they were, and
/// the ids of the payment's rows after the change.
typedef SplitChange = ({List<Tx> before, List<String> afterIds});

/// What [FinanceProvider.deleteBudget] removed, so a snackbar Undo can hand
/// it to [FinanceProvider.restoreBudget]: the budget, its list position, and
/// the fired-alert marker's prefs key with its level (null when no alert had
/// fired this month).
typedef DeletedBudget = ({
  SpendBudget budget,
  int index,
  String alertKey,
  int? alertLevel,
});

/// What [FinanceProvider.deleteCategory] changed, so a snackbar Undo can
/// hand it to [FinanceProvider.restoreCategory]: the category and its place
/// in the custom list, pre-delete copies of the rows it moved and of the
/// reminders it remapped, the rules it removed with their old positions
/// (ascending), its group, the budgets that listed it, pre-delete copies
/// of the other legs of moved rows' transfer pairs, pre-delete copies of
/// the saved filters a merge pointed at the category the rows moved to, and
/// pre-delete copies of the favourites it remapped.
typedef DeletedCategory = ({
  TxCategory category,
  int index,
  List<Tx> movedRows,
  List<(int, ClassifierRule)> removedRules,
  String? groupId,
  List<String> budgetIds,
  List<Reminder> remindersBefore,
  List<Tx> pairPartners,
  List<SavedFilter> filtersBefore,
  List<Favourite> favouritesBefore,
});

/// What [FinanceProvider.deleteGroup] removed, so a snackbar Undo can hand
/// it to [FinanceProvider.restoreGroup]: the group, its list position and
/// the ids of the categories assigned to it.
typedef DeletedGroup = ({
  CategoryGroup group,
  int index,
  List<String> memberIds,
});

/// One alert in the import's fuzzy duplicate lookup: when it was dated, its
/// account key, and the balance it stated when it came from the inbox.
/// One alert in [FinanceProvider.addImported]'s duplicate buckets: its date,
/// when it reached the phone (null when not known), and whether it is a row
/// stored before arrival times were kept, dated by the old rule.
typedef _FuzzyEntry = ({
  DateTime date,
  DateTime? arrived,
  bool legacy,
  String? acct,
  double? bal,
});

/// One stored or incoming alert carrying a bank reference, for the
/// reference check in [FinanceProvider.addImported]. [text] is a legacy
/// row's alert text ([Tx.smsBody]); empty on every other entry.
typedef _RefEntry = ({DateTime date, bool legacy, double? bal, String text});

/// How far apart two alerts with the same bank reference and direction may
/// be dated and still be one alert. Copies of one alert reach the phone
/// minutes apart (the inbox and a notification), an SMS held up by the
/// network can arrive a day or two late, and a rescan reads each message
/// with its own date again. A payment that reuses its reference (a loan's
/// monthly EMI) recurs a week or more apart at the shortest, so a later
/// one imports, held for review as a possible duplicate unless it is a
/// repeat ([kRefRepeatMinDays]).
const Duration kRefDuplicateWindow = Duration(days: 3);

/// How many calendar days apart from every other row with its direction and
/// bank reference an import must have come in to count without review: a
/// loan instalment or mandate that quotes one reference every month (28 to
/// 31 days). Copies of one alert come minutes to a few days apart; a
/// weekly repeat (7 days) and anything up to 24 days still waits for review.
const int kRefRepeatMinDays = 25;

/// Income / expense / savings totals for one month, plus the per-category
/// expense breakdown and the transfer flows — all produced in a single pass.
class _MonthTotals {
  final double income;
  final double expense;

  /// Savings outflow ONLY while the savings category is a transfer — the
  /// balance formula subtracts this beside [expense], so it must be zero
  /// when the rows already count as expense.
  final double savings;

  /// Savings outflow regardless of transfer-ness — the DISPLAY figure. When
  /// the user un-transfers the savings category the money sits inside
  /// [expense], but the Saved card must keep showing it.
  final double savingsOutflow;
  final List<MapEntry<TxCategory, double>> byCategory;

  /// Money moved in/out via transfer categories — excluded from income and
  /// expense, but surfaced on their own for the transfers dashboard.
  final double transferIn;
  final double transferOut;
  final List<MapEntry<TxCategory, double>> transfersByCategory;

  /// Expense-DIRECTION transfer outflows only (row type, not category
  /// type) — what budget/group math may count. [transfersByCategory] stays
  /// gross both-directions for the Transfers display section.
  final List<MapEntry<TxCategory, double>> transferOutByCategory;

  const _MonthTotals({
    required this.income,
    required this.expense,
    required this.savings,
    required this.savingsOutflow,
    required this.byCategory,
    required this.transferIn,
    required this.transferOut,
    required this.transfersByCategory,
    required this.transferOutByCategory,
  });
}

/// Where an account's displayed balance currently comes from — surfaced on
/// the tile so "why is it showing this number" never has to be guessed.
enum BalanceSource { manual, alert, ledger }

/// Why a card's outstanding is unknowable, so the tile can offer the remedy
/// that actually works:
/// - [noAlert]: no row has ever stated a balance ("Avl Lmt") — only setting
///   the outstanding manually can help; a credit limit alone changes nothing.
/// - [limitUnknown]: alerts exist but state only the AVAILABLE limit, and the
///   estimated total collapsed to it — entering the real credit limit fixes
///   it.
enum OutstandingBlocker { noAlert, limitUnknown }

/// Every figure the UI shows for one account, produced in a single pass over
/// that account's transactions instead of one pass per figure.
class _AccountFigures {
  final double balance;
  final BalanceSource balanceSource;
  final DateTime? balanceAsOf;
  final double? creditLimit;
  final bool limitIsEstimated;
  final double? outstanding;

  /// [outstanding] as its source stated it, before the rows since that
  /// source: the typed figure, or the one a bank alert gave. Null with
  /// [outstanding].
  final double? sourceOutstanding;

  /// Cards only: the rows counted on top of that source, by id, so
  /// [outstanding] is [sourceOutstanding] plus their movement.
  final Map<String, Tx> idsAfterSource;

  /// Cards with EMI plans only: this card's rows the figures do not count
  /// yet, by id: waiting for review, or dated after today.
  final Map<String, Tx> idsNotCounted;
  final double? available;
  final double spentThisMonth;
  final int txCount;

  /// Rows that contribute on top of the figure's source: after the anchor
  /// (alert), strictly after the manual timestamp (manual), or every counted
  /// row (ledger). Powers the "+ N txns since" provenance suffix.
  final int rowsSinceSource;

  /// Non-null exactly when [outstanding] is null on a card.
  final OutstandingBlocker? outstandingBlocker;

  /// The figure comes from a bank alert that stated more available than the
  /// user-entered limit: a real credit, or a limit the bank has since raised.
  final bool alertAboveLimit;

  /// A card's available limit by its newest alert and the rows since; null
  /// with no alert.
  final double? statedLeft;

  /// What the recent alerts prove a card's limit is at least, and the alert
  /// that does ([FinanceProvider.cardLimitAtLeast]).
  final ({double amount, DateTime on})? limitAtLeast;

  const _AccountFigures({
    required this.balance,
    required this.balanceSource,
    required this.balanceAsOf,
    required this.creditLimit,
    required this.limitIsEstimated,
    required this.outstanding,
    required this.sourceOutstanding,
    required this.idsAfterSource,
    required this.idsNotCounted,
    required this.available,
    required this.spentThisMonth,
    required this.txCount,
    required this.rowsSinceSource,
    required this.outstandingBlocker,
    required this.alertAboveLimit,
    required this.statedLeft,
    required this.limitAtLeast,
  });
}

/// Memoised views over the provider's raw lists.
///
/// Thrown away wholesale whenever the provider notifies — see
/// [FinanceProvider.notifyListeners] — so there is no per-field invalidation to
/// forget. Every field is computed lazily on first read, which matters because
/// all three tabs stay mounted and re-read the same figures on every change.
class _Derived {
  /// Confirmed transactions paired with their insertion index in
  /// `_transactions`, ordered oldest → newest by `(date, insertionIndex)`.
  ///
  /// The insertion index is the tie-break for transactions sharing a
  /// timestamp. It is stable across every id scheme in play (generated,
  /// `csv_…` rows, ids restored from a backup), which a string compare on
  /// `Tx.id` is not — `…_9` sorts after `…_10`. Bank alerts among them then
  /// go by when they reached the phone ([Tx.receivedAt]).
  List<(Tx, int)>? ordered;
  List<Tx>? confirmed;

  /// [confirmed] less the wallet rows that don't count.
  List<Tx>? counted;
  List<Tx>? pending;
  int? pendingCount;
  int? unseenCount;

  /// Row to [FinanceProvider.merchantLabelFor], null included. Keyed by
  /// the row object, as the two maps below are, never its id: a list row
  /// still holding the copy from before an edit asks again right after the
  /// change, and under the id its answer would stand for the edited row.
  final Map<Tx, String?> merchantLabels = Map.identity();

  /// Row to [FinanceProvider.rowTitleFor], null included.
  final Map<Tx, String?> rowTitles = Map.identity();

  /// Row to [FinanceProvider.rewardMerchantFor], null included.
  final Map<Tx, String?> rewardMerchants = Map.identity();

  /// Card id to merchant to the newest reward pick on that card that still
  /// resolves: [FinanceProvider.rememberedRewardPick].
  final Map<String, Map<String, String>> rewardPicks = {};

  /// Per type, [FinanceProvider.recentPayees]: the Add sheet's Paid to
  /// suggestions.
  final Map<TxType, List<String>> recentPayees = {};
  Map<String, List<Tx>>? byAccount;

  /// [byAccount] with each linked debit card's rows also on its bank, in
  /// [ordered] order: the rows a bank's balance runs over.
  Map<String, List<Tx>>? byBalanceAccount;

  /// Bank id to the ids of the debit cards linked to it, sorted.
  Map<String, List<String>>? cardLinks;
  Map<String, Account>? accountById;

  /// Confirmed transactions bucketed by `year*12 + month`, in [ordered]
  /// order. Lets [FinanceProvider._monthTotals] walk one month's rows
  /// instead of the whole ledger — the dashboard, the six-month chart and
  /// the budget monitor together ask for ~8 months per change.
  Map<int, List<Tx>>? byMonth;
  final Map<int, _MonthTotals> months = {};

  /// Totals for part of a month, keyed `'<monthKey>|<throughDay>'` — the
  /// day-aligned spending comparisons ask for "August as far as the 17th".
  /// A complete month short-circuits to [months]. Playing a month on the
  /// money map adds one entry per day before its last, kept until the next
  /// ledger change.
  final Map<String, _MonthTotals> partialMonths = {};
  final Map<String, _AccountFigures> accountFigures = {};
  _MonthTotals? allTime;

  /// Whole-ledger weekday averages — the heatmap card re-requests this on
  /// every rebuild (scroll re-entry recreates the element), and it was the
  /// one full-ledger fold without a slot here.
  List<double>? weekdayAvg;

  /// [weekdayAvg] for one heatmap filter, by [HeatmapFilter.stored].
  final Map<String, List<double>> weekdayAvgBy = {};

  /// Gross per category over the last ~3 months — the "Most used" category
  /// picker ordering asks for this on every add-sheet open.
  Map<String, double>? categoryGross;

  /// Tags in use and their all-time totals — the add sheet's suggestions,
  /// the filter sheet and the Tags tab read these on every rebuild.
  List<TagUse>? tagUses;
  List<TagSummary>? tagSummaries;

  /// [FinanceProvider.pendingTagCounts].
  Map<String, int>? pendingTags;

  /// [FinanceProvider.heatmapTagKeys].
  Set<String>? heatmapTagKeys;

  /// Rule id to [FinanceProvider.ruleUses]: one rule match per SMS row, so
  /// only the Rules tab asks for it.
  Map<String, RuleUse>? ruleUses;

  /// Spend per tag per month, keyed `year*12 + month`, and per year, keyed
  /// `year*100 + startMonth` — Breakdown's By tags.
  final Map<int, List<TagSpend>> tagSpendByMonth = {};
  final Map<int, List<TagSpend>> tagSpendByYear = {};

  /// Who owes what: the People page, the Overview card and every split row's
  /// "to get back" line read these.
  List<PersonBalance>? people;
  Map<String, double>? billOwed;
  List<String>? knownPeople;

  /// The valid refund links ([FinanceProvider.isLinkedRefund]): every
  /// period figure reads these, so they are worked out once per change.
  _RefundLinks? refunds;

  /// [Tx.splitId] to its rows in ledger order, the anchor first
  /// ([FinanceProvider.splitPartsOf]).
  Map<String, List<Tx>>? splitGroups;

  /// [FinanceProvider.refundReviewIds], filtered to rows still waiting.
  Set<String>? refundReview;

  /// [FinanceProvider.reviewQueue], and a copy of the dismissed suggestion
  /// keys it was built with.
  ReviewQueue? reviewQueue;
  Set<String>? reviewQueueDismissed;

  /// [FinanceProvider.refHeldPending].
  Map<String, Tx>? refHeld;

  /// [FinanceProvider.cardSpendWindow] and [FinanceProvider.cardRewardsFor],
  /// keyed by the card's basis ([FinanceProvider._cardBasis]) and the
  /// periods asked for. Rewards hold null for a card without them.
  final Map<Object, CardSpendWindow> cardWindows = {};
  final Map<Object, RewardEstimate?> cardRewards = {};

  /// Every bank's gaps whatever their age: [FinanceProvider.balanceGaps].
  List<BalanceGap>? balanceGaps;
}

/// An open [FinanceProvider._batch]: whether a mutation inside it notified,
/// and which collections its mutations asked [FinanceProvider._persist] to
/// save.
class _Batch {
  bool open = true;
  bool notified = false;
  bool saves = false;
  bool tx = false;
  bool rules = false;
  bool accounts = false;
  bool importRules = false;
  bool categories = false;
  bool overrides = false;
  bool groups = false;
  bool budgets = false;
  bool aliases = false;
  bool reminders = false;
  bool marks = false;
  bool discards = false;
  bool accountsFirst = false;
}

/// What went with a row deleted in this session, so its Undo leaves the
/// ledger as it was.
class _Taken {
  /// Its place in the ledger. Rows that share a moment count in this order:
  /// it decides which stated balance is the latest and which refund is
  /// taken first.
  final int place;

  /// The other leg of its transfer pair, which stayed and was unlinked.
  final String? partner;

  /// The discard records the delete added ([FinanceProvider._discardKeysOf]);
  /// not one that was there for an alert just like it.
  final Set<String> discards = {};

  _Taken(this.place, [this.partner]);
}

/// One sorting of the past payments under a rule list, as a rule save does
/// it: the [rules], the ones being [saved], and what each purchase had been
/// [refunded] when the sorting starts.
class _RuleSort {
  final _RuleMatcher rules;
  final Set<ClassifierRule> saved;
  final Map<String, double> refunded;

  const _RuleSort(this.rules, {required this.saved, required this.refunded});

  /// Whether a rule of [rules] files where a refund can keep a row out
  /// ([FinanceProvider.refundStopsMove]).
  static bool asksRefunds(List<ClassifierRule> rules) =>
      rules.any((r) => r.categoryId == kPaidBackCategoryId);
}

/// The refund links that hold, from one pass over the confirmed rows.
class _RefundLinks {
  /// Refund row id to the purchase it validly refunds.
  final Map<String, Tx> purchaseOf;

  /// Purchase id to the total of its valid refunds.
  final Map<String, double> refunded;

  /// Purchase id to its valid refunds, oldest first.
  final Map<String, List<Tx>> refundsOf;

  const _RefundLinks(this.purchaseOf, this.refunded, this.refundsOf);
}

/// One debt between the user and a person, and how much of it is still to
/// pay after the repayments: their share of a split bill or money lent to
/// them, or, where [bill] holds a [Tx.owedTo], money the user owes them.
typedef ShareLeft = ({Tx bill, double share, double left});

/// A person's running balance over confirmed rows, one net figure: [owed]
/// while they owe the user, [credit] while the user owes them, and neither
/// once it is even. What they repaid pays off their oldest open debts
/// first, and what the user paid back the user's own.
typedef PersonBalance = ({
  String name,
  String key,
  double owed,
  double credit,

  /// Their open debts, then the user's.
  List<ShareLeft> open,
  List<ShareLeft> mine,

  /// What they repaid beyond their debts, which the user owes them, and
  /// what the user paid back beyond the user's, which they owe.
  double paidExtra,
  double paidExtraToThem,
  List<ShareLeft> settled,

  /// Repaid to me and Paid back rows, newest first.
  List<Tx> repayments,
  DateTime last,
});

/// A tag in use: its spelling, how many rows carry it (pending included)
/// and the newest of those rows' dates.
typedef TagUse = ({String tag, int count, DateTime lastUsed});

/// What a classifier rule reaches among the rows on the device: how many
/// alerts it wins and the newest of their dates, null with none.
typedef RuleUse = ({int count, DateTime? last});

/// The rules of one list, ready to be matched against many alerts.
class _RuleMatcher {
  _RuleMatcher(Iterable<ClassifierRule> rules)
    : rules = List.of(rules, growable: false) {
    for (final (i, rule) in this.rules.indexed) {
      for (final p in rule.loweredPatterns) {
        if (p.length < 3) {
          _always.add(i);
          continue;
        }
        var start = 0;
        for (var c = 0; c < 3; c++) {
          start = _next(start, p.codeUnitAt(c));
        }
        (_byStart[start] ??= []).add(i);
      }
    }
  }

  final List<ClassifierRule> rules;

  /// The rules with a pattern that starts with three given characters, by
  /// [_next] over them. A text that nowhere has a pattern's first three
  /// characters cannot hold the pattern, so few rules need a search of the
  /// text.
  final List<List<int>?> _byStart = List.filled(1 << 15, null);

  /// The rules with a shorter pattern: always searched for.
  final List<int> _always = [];

  /// The number of the last three characters read, once [unit] follows the
  /// ones [last] stands for. Two threes can share a number: that costs one
  /// more search, never a match.
  static int _next(int last, int unit) =>
      (last << 5 | unit & 31) & ((1 << 15) - 1);

  /// Whether this was made from [list] as it is now.
  bool isFor(List<ClassifierRule> list) {
    if (list.length != rules.length) return false;
    for (var i = 0; i < rules.length; i++) {
      if (!identical(list[i], rules[i])) return false;
    }
    return true;
  }

  /// First rule that matches the [lowered] text AND can apply to a row of
  /// [type]: spam rules always can; a category rule only when its category's
  /// direction agrees. Type-mismatched matches are skipped rather than
  /// returned: one mis-targeted rule ("swiggy → Salary") used to shadow
  /// every later correct rule for the same text, silently.
  ClassifierRule? first(String lowered, TxType type) {
    Set<int>? found;
    var last = 0;
    for (var i = 0; i < lowered.length; i++) {
      last = _next(last, lowered.codeUnitAt(i));
      final at = _byStart[last];
      if (at != null) (found ??= {}).addAll(at);
    }
    if (_always.isNotEmpty) (found ??= {}).addAll(_always);
    if (found == null) return null;
    for (final i in found.toList()..sort()) {
      final r = rules[i];
      if (!r.matchesLowered(lowered)) continue;
      if (r.isSpamRule || categoryById(r.categoryId).type == type) return r;
    }
    return null;
  }
}

/// A tag's all-time figures over confirmed rows: money out as the totals
/// engine counts it (own share of a split, transfers left out), how many
/// rows carry it, and the first and last of their dates.
typedef TagSummary = ({
  String tag,
  double spent,
  int count,
  DateTime first,
  DateTime last,
});

/// A tag's spend over a period, as [TagSummary] counts it.
typedef TagSpend = ({String tag, double spent});

class FinanceProvider extends ChangeNotifier {
  static const _txKey = 'transactions_v1';
  static const _rulesKey = 'classifier_rules_v1';
  static const _rulesSeededKey = 'builtin_rules_seeded_v1';
  static const _accountsKey = 'accounts_v1';
  static const _accountsMigratedKey = 'accounts_migrated_v1';
  static const _accountsMigratedV2Key = 'accounts_migrated_v2';
  static const _accountsMigratedV3Key = 'accounts_migrated_v3';
  static const _accountsMigratedV4Key = 'accounts_migrated_v4';
  static const _accountsMigratedV5Key = 'accounts_migrated_v5';
  static const _smsBodyMigratedKey = 'sms_body_migrated_v1';
  static const _importRulesKey = 'import_rules_v1';
  static const _importRulesSeededKey = 'import_rules_seeded_v1';
  static const _importRulesPrunedKey = 'import_rules_pruned_v1';
  static const _importRulesSeededV2Key = 'import_rules_seeded_v2';
  static const _importRulesSeededV3Key = 'import_rules_seeded_v3';
  static const _customCategoriesKey = 'custom_categories_v1';
  static const _builtinOverridesKey = 'builtin_category_overrides_v1';
  static const _groupsKey = 'category_groups_v1';
  static const _groupsSeededKey = 'category_groups_seeded_v1';
  static const _feesGroupedKey = 'fees_category_grouped_v1';
  static const _budgetsKey = 'spend_budgets_v1';
  static const _merchantAliasesKey = 'merchant_aliases_v1';
  static const _tagColorsKey = 'tag_colors_v1';
  static const _tagNamesKey = 'tag_names_v1';
  static const _savedFiltersKey = 'saved_filters_v1';
  static const _favouritesKey = 'favourites_v1';
  static const _subscriptionPinsKey = 'subscription_pins_v1';
  static const _patternPaidKey = 'pattern_paid_v1';
  static const _remindersKey = 'reminders_v1';
  static const _remindersEarlyRescanKey = 'reminders_early_rescan_v1';
  static const _importsCountFirstKey = 'imports_count_first_v1';
  static const _debitCardsDetectedKey = 'debit_cards_detected_v1';
  static const _refundsLinkedKey = 'refunds_linked_v1';
  static const _refundSuggestIdsKey = 'refund_suggest_ids_v1';
  static const _discardedImportsKey = 'discarded_imports_v1';
  static const _atmAutoMoveKey = 'atm_auto_move_v1';

  final List<Tx> _transactions = [];
  final List<ClassifierRule> _rules = [];
  final List<Account> _accounts = [];
  final List<ImportRule> _importRules = [];
  final List<CategoryGroup> _groups = [];

  /// categoryId → groupId. Kept separate from [TxCategory] so the const
  /// built-in categories can be grouped with the same mechanism as custom
  /// ones.
  final Map<String, String> _groupAssignments = {};
  final List<SpendBudget> _budgets = [];

  /// merchant identity ([merchantIdentityOf]) → user-chosen display name.
  final Map<String, String> _merchantAliases = {};

  /// Tag colours by [tagKey], as ARGB. Tags themselves stay plain strings
  /// on the rows; a tag with no entry uses the theme's default.
  final Map<String, int> _tagColors = {};

  /// Tags made with New tag, in the order made: shown with no payments
  /// until a row carries them, and kept until deleted.
  final List<String> _savedTags = [];

  /// Filters saved from the Transactions filters sheet, in the order saved.
  final List<SavedFilter> _savedFilters = [];

  /// Payments saved to start a new entry from, in the order saved; at most
  /// [kMaxFavourites].
  final List<Favourite> _favourites = [];

  /// Merchants the user marked as subscriptions, by [recurringKeyOf] key.
  final Map<String, SubscriptionCycle> _subscriptionPins = {};

  /// A detected payment's key → `yyyy-MM-dd` of the due date marked paid
  /// by hand (its alert never came): that occurrence and earlier ones are
  /// not due.
  final Map<String, String> _patternPaid = {};
  final List<Reminder> _reminders = [];

  /// Row id to the paid mark the row set on a reminder
  /// ([_markRemindersPaidBy]): the reminder, its [Reminder.lastPaidMonth]
  /// before and the month set. Lets deleting the row, or sending it back to
  /// review, put the reminder back, and Undo bring the mark back. In memory
  /// only: after a restart a delete leaves the mark.
  final Map<String, ({String reminderId, String? prior, String marked})>
  _reminderMarks = {};
  bool _loaded = false;

  bool get loaded => _loaded;

  _Derived _d = _Derived();

  /// Identity token that is replaced on every notification. Screens compare
  /// it with [identical] to memoise their own derived pipelines (filtering,
  /// grouping, sorting) across rebuilds that didn't change any data — e.g.
  /// selection taps and scroll-driven setStates.
  Object get revision => _d;

  /// Clearing the derived cache here — rather than in each mutation — makes it
  /// impossible to forget: every mutation already notifies.
  ///
  /// The one invariant to preserve: never mutate `_transactions`, `_accounts`
  /// or `_keyIndex` without notifying afterwards.
  @override
  void notifyListeners() {
    _d = _Derived();
    // Every change to the import rules notifies, so the parser's sender
    // lists never lag them.
    _syncSenderLists();
    // Inside a [_batch] the cache still resets at once, so the action reads
    // fresh figures, but listeners hear once, when the action ends.
    final batch = _openBatch;
    if (batch != null) {
      batch.notified = true;
      return;
    }
    super.notifyListeners();
  }

  /// Marks this provider's open [_batch] in the zone the action runs in.
  /// A zone value, not a flag on the provider, so only the action's own
  /// calls are held back: a mutation from elsewhere that runs while the
  /// action waits still notifies and saves at once.
  final Object _batchKey = Object();

  _Batch? get _openBatch => switch (Zone.current[_batchKey]) {
    final _Batch b when b.open => b,
    _ => null,
  };

  /// Runs [action], an action made of several mutations, as one change:
  /// listeners hear once and the collections it changed are saved once,
  /// when it ends, rather than after each mutation inside it. Each
  /// mutation still resets the derived cache at once. A batch inside a
  /// batch joins the outer one. Ends the same way when [action] throws.
  /// The save is awaited, so a caller that awaits this finds the data
  /// saved, as after a single mutation.
  Future<T> _batch<T>(Future<T> Function() action) async {
    if (_openBatch != null) return action();
    final batch = _Batch();
    try {
      return await runZoned(action, zoneValues: {_batchKey: batch});
    } finally {
      batch.open = false;
      // The cache was reset by the last mutation already: only listeners
      // are left to tell.
      if (batch.notified) super.notifyListeners();
      if (batch.saves) {
        await _persist(
          tx: batch.tx,
          rules: batch.rules,
          accounts: batch.accounts,
          importRules: batch.importRules,
          categories: batch.categories,
          overrides: batch.overrides,
          groups: batch.groups,
          budgets: batch.budgets,
          aliases: batch.aliases,
          reminders: batch.reminders,
          marks: batch.marks,
          discards: batch.discards,
          accountsFirst: batch.accountsFirst,
        );
      }
    }
  }

  /// [_batch] for tests, which run actions of their own inside it.
  @visibleForTesting
  Future<T> batchForTest<T>(Future<T> Function() action) => _batch(action);

  /// Confirmed transactions with their insertion index, oldest first.
  /// See [_Derived.ordered] for why the index is the tie-break.
  List<(Tx, int)> get _ordered => _d.ordered ??= _orderedOf(_transactions);

  /// [_ordered] over [rows]: the ledger, or a copy a rule save is tried on
  /// ([ruleOutcome]).
  List<(Tx, int)> _orderedOf(List<Tx> rows) {
    final list = <(Tx, int)>[];
    for (var i = 0; i < rows.length; i++) {
      if (!rows[i].pending) list.add((rows[i], i));
    }
    list.sort((a, b) {
      final d = a.$1.date.compareTo(b.$1.date);
      return d != 0 ? d : a.$2.compareTo(b.$2);
    });
    // Alerts sharing a date take their own places among the tied rows in the
    // order they reached the phone: the inbox hands them over newest first,
    // and the older one's balance would stand as the latest. Rows with no
    // arrival time keep their place, so this can't be part of the sort. Each
    // account's rows trade places among themselves only (a debit card's with
    // its bank's): another bank's alerts say nothing about what this one's
    // balance holds. A split's parts arrived with their alert.
    DateTime? arrived(Tx t) => t.receivedAt ?? splitAnchorOf(t).receivedAt;
    for (var start = 0, end = 1; end <= list.length; end++) {
      if (end < list.length &&
          list[end].$1.date.isAtSameMomentAs(list[start].$1.date)) {
        continue;
      }
      if (end - start > 1) {
        final places = <String?, List<int>>{};
        for (var i = start; i < end; i++) {
          if (arrived(list[i].$1) == null) continue;
          final a = accountForKey(list[i].$1.acctKey);
          (places[(linkedAccountOf(a) ?? a)?.id] ??= []).add(i);
        }
        for (final own in places.values) {
          final alerts = [for (final i in own) list[i]]
            ..sort((a, b) {
              final d = arrived(a.$1)!.compareTo(arrived(b.$1)!);
              return d != 0 ? d : a.$2.compareTo(b.$2);
            });
          for (final (k, i) in own.indexed) {
            list[i] = alerts[k];
          }
        }
      }
      start = end;
    }
    return list;
  }

  /// Confirmed transactions, newest first. Pending SMS imports are excluded —
  /// they live in [pendingTransactions] until reviewed.
  ///
  /// This and the other lists and maps kept in [_d] are handed out as
  /// unmodifiable views, made once when the value is cached: one caller's
  /// in-place sort would otherwise reorder the list for every reader, and
  /// a view made per call would break callers that cache on identity.
  List<Tx> get transactions => _d.confirmed ??= UnmodifiableListView([
    for (final (t, _) in _ordered.reversed) t,
  ]);

  /// SMS imports awaiting user review, newest first.
  List<Tx> get pendingTransactions {
    final cached = _d.pending;
    if (cached != null) return cached;
    final list = _transactions.where((t) => t.pending).toList();
    list.sort((a, b) => b.date.compareTo(a.date));
    return _d.pending = UnmodifiableListView(list);
  }

  /// Number of pending imports, without materialising or sorting the list —
  /// the app bar badge reads this on every change.
  int get pendingCount =>
      _d.pendingCount ??= _transactions.where((t) => t.pending).length;

  /// What the imports waiting in review add up to, suspected spam left
  /// out. The home screen widgets show it beside the review count.
  double get pendingAmount => _paise(
    pendingTransactions.fold(0.0, (s, t) => t.suspectedSpam ? s : s + t.amount),
  );

  /// Imports that counted at once and still carry the "new" marker
  /// ([Tx.unseen]).
  int get unseenCount =>
      _d.unseenCount ??= _transactions.where((t) => t.unseen).length;

  /// How many rows the most recent [addImported] counted at once rather
  /// than sending to review. App code reads the figure from the call's own
  /// result instead: another import can start while one awaits its save
  /// and reset this.
  @visibleForTesting
  int get lastImportCounted => _lastImportCounted;
  int _lastImportCounted = 0;

  /// Whether [addImported] moves ATM withdrawals to Cash on its own. Off
  /// until the person taps Move on the review sheet's ATM card once; off
  /// again from the Settings switch ([setAtmAutoMove]).
  bool get atmAutoMove => _atmAutoMove;
  bool _atmAutoMove = false;

  /// Moves [addImported] made since the last [takeAtmMoves], for the import
  /// toast's Undo.
  final List<CashMove> _atmMoves = [];

  /// The moves imports made since the last call, oldest first; clears them.
  List<CashMove> takeAtmMoves() {
    final moves = List<CashMove>.of(_atmMoves);
    _atmMoves.clear();
    return moves;
  }

  /// Waiting rows the last confirm let count ([_countNowSure]), as they
  /// were before, for that confirm's Undo.
  final List<Tx> _released = [];

  /// The rows the last confirm let count, as they were (still pending);
  /// clears them. A confirm's Undo restores these with its own rows through
  /// [restoreEditedTransactions].
  List<Tx> takeReleased() {
    final rows = List<Tx>.of(_released);
    _released.clear();
    return rows;
  }

  /// Turns automatic ATM moves on or off ([atmAutoMove]).
  Future<void> setAtmAutoMove(bool on) async {
    if (on == _atmAutoMove) return;
    _atmAutoMove = on;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_atmAutoMoveKey, on);
  }

  /// Hashed identities ([_discardKeysOf]) of imported alerts the user
  /// deleted or discarded, oldest first, so a rescan does not bring them
  /// back. Hashes only: backups carry this, and they never carry SMS text.
  final Set<String> _discardedImports = <String>{};

  /// How many discarded alerts [_discardedImports] remembers.
  static const int kMaxDiscardedImports = 5000;

  /// The keys an alert is known by in [_discardedImports]: its text when
  /// known, else its bank reference, else its amount, each with the sender
  /// and the moment it arrived. A discarded row records the first that
  /// applies ([_discardKeysOf]); an incoming alert is checked against all
  /// three, so a row restored without its text still matches its alert.
  ///
  /// [received] says [arrived] is the moment the alert reached the phone
  /// ([Tx.receivedAt]); otherwise it is the row's date as v2.3.3 and
  /// earlier worked it out ([Tx.smsArrivedAt], [ParsedTxn.legacyDate]). The
  /// two kinds of key never equal each other, so each only meets its own.
  static List<String> _alertKeys({
    required String sender,
    required DateTime arrived,
    required TxType type,
    required double amount,
    required String body,
    required String? ref,
    bool all = false,
    bool received = false,
  }) {
    final at = received
        ? '$sender|@${arrived.millisecondsSinceEpoch}'
        : '$sender|${arrived.millisecondsSinceEpoch}';
    final keys = <String>[
      if (body.isNotEmpty) stableHash('m|$at|$body'),
      if (ref != null && (all || body.isEmpty))
        stableHash('r|$at|${type.name}|$ref'),
      if (all || (body.isEmpty && ref == null))
        stableHash('a|$at|${type.name}|${(amount * 100).round()}'),
    ];
    return keys;
  }

  /// A notification copy's bank, direction, amount and arrival minute. Its
  /// inbox twin has another sender, time and often a ref, so no
  /// [_alertKeys] key matches it; the duplicate check would have dropped
  /// the twin within 3 minutes, and [_nearDiscardedCopy] does the same.
  /// [received] as in [_alertKeys]. A received key also names the calendar
  /// day of the row's date ([day]): two alerts arriving minutes apart are
  /// one alert only when they name one day, and a late alert of yesterday
  /// is not today's payment of the same amount.
  static String _copyKey(
    String bank,
    TxType type,
    double amount,
    int minute, {
    bool received = false,
    DateTime? day,
  }) => stableHash(
    received
        ? 'N|$bank|${type.name}|${(amount * 100).round()}|$minute|'
              '${_dayKey(day!)}'
        : 'n|$bank|${type.name}|${(amount * 100).round()}|$minute',
  );

  static int _minuteOf(DateTime d) =>
      d.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;

  /// A row imported since v2.3.4 is known by when its alert reached the
  /// phone; an older one by its date as the old rule worked it out.
  static List<String> _discardKeysOf(Tx t) {
    final received = t.receivedAt != null;
    final at = t.receivedAt ?? t.smsArrivedAt;
    return [
      ..._alertKeys(
        sender: t.sender,
        arrived: at,
        type: t.type,
        amount: t.amount,
        body: t.smsBody,
        ref: t.externalRef,
        received: received,
      ),
      if (t.sender.isNotEmpty && !SmsTxnParser.isDltSender(t.sender))
        _copyKey(
          SmsTxnParser.dedupBankOf(t.sender),
          t.type,
          t.amount,
          _minuteOf(at),
          received: received,
          day: t.smsArrivedAt,
        ),
    ];
  }

  /// Whether a discarded notification copy of the same bank, direction and
  /// amount arrived within about 3 minutes of [p]: by arrival time and the
  /// day of the date against rows imported since v2.3.4, by the old rule's
  /// date against older ones.
  bool _nearDiscardedCopy(ParsedTxn p) {
    final bank = SmsTxnParser.dedupBankOf(p.sender);
    if (bank.isEmpty) return false;
    bool near(DateTime at, bool received) {
      final minute = _minuteOf(at);
      for (var m = minute - 3; m <= minute + 3; m++) {
        if (_discardedImports.contains(
          _copyKey(bank, p.type, p.amount, m, received: received, day: p.date),
        )) {
          return true;
        }
      }
      return false;
    }

    final arrived = p.arrivedAt;
    return (arrived != null && near(arrived, true)) ||
        near(p.legacyDate ?? p.date, false);
  }

  /// Records the SMS rows among [rows] as discarded. True when the set
  /// changed (the caller persists with `discards: true`).
  bool _rememberDiscarded(Iterable<Tx> rows) {
    var changed = false;
    for (final t in rows) {
      if (t.source != TxSource.sms) continue;
      for (final k in _discardKeysOf(t)) {
        // Re-added at the end: a second discard makes it the newest.
        if (!_discardedImports.remove(k)) _taken[t.id]?.discards.add(k);
        _discardedImports.add(k);
        changed = true;
      }
    }
    _capDiscarded();
    return changed;
  }

  /// Forgets [rows]' discard records: an Undo brought them back. Only the
  /// ones their delete added, when that is known ([_taken]): an alert just
  /// like it, deleted before, stays forgotten.
  bool _forgetDiscarded(Iterable<Tx> rows) {
    if (_discardedImports.isEmpty) return false;
    var changed = false;
    for (final t in rows) {
      if (t.source != TxSource.sms) continue;
      for (final k in _taken[t.id]?.discards ?? _discardKeysOf(t)) {
        changed = _discardedImports.remove(k) || changed;
      }
    }
    return changed;
  }

  void _capDiscarded() {
    final over = _discardedImports.length - kMaxDiscardedImports;
    if (over <= 0) return;
    final oldest = _discardedImports.take(over).toList();
    _discardedImports.removeAll(oldest);
  }

  /// How many discarded alerts are remembered; for tests.
  @visibleForTesting
  int get discardedImportCount => _discardedImports.length;

  /// Clears the "new" marker on [id], as opening the row does.
  Future<void> markSeen(String id) async {
    final i = _transactions.indexWhere((t) => t.id == id);
    if (i == -1 || !_transactions[i].unseen) return;
    _transactions[i] = _transactions[i].copyWith(unseen: false);
    notifyListeners();
    await _persist(tx: true);
  }

  /// Clears every "new" marker in one write.
  Future<void> markAllSeen() async {
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      if (_transactions[i].unseen) {
        _transactions[i] = _transactions[i].copyWith(unseen: false);
        changed = true;
      }
    }
    if (!changed) return;
    notifyListeners();
    await _persist(tx: true);
  }

  /// Total entries held, confirmed and pending. Cheap: no filtering or sorting.
  int get transactionCount => _transactions.length;

  bool get hasTransactions => _transactions.isNotEmpty;

  List<ClassifierRule> get rules => List.unmodifiable(_rules);

  List<Account> get accounts => List.unmodifiable(_accounts);

  /// Accounts shown in lists, pickers and totals. Closed accounts are only
  /// dropped HERE — [accounts] stays complete so "does the user have
  /// accounts at all" checks (dashboard mode, balance breakdown) don't flip
  /// when the last open account closes, and [accountById]/[accountForKey]
  /// keep resolving history.
  List<Account> get openAccounts =>
      List.unmodifiable(_accounts.where((a) => !a.isClosed));

  List<Account> get closedAccounts =>
      List.unmodifiable(_accounts.where((a) => a.isClosed));

  List<ImportRule> get importRules => List.unmodifiable(_importRules);

  /// Active ignore phrases, passed to the SMS parser on every scan.
  List<String> get ignorePhrases => [
    for (final r in _importRules)
      if (r.kind == ImportRuleKind.ignore) r.pattern,
  ];

  /// Active spam signals, passed to the SMS parser on every scan.
  List<String> get spamSignals => [
    for (final r in _importRules)
      if (r.kind == ImportRuleKind.spamSignal) r.pattern,
  ];

  double get totalIncome => _allTime.income;
  double get totalExpense => _allTime.expense;

  /// All-time money moved into savings instruments (`savings_out`).
  double get totalSavingsTransfers => _allTime.savings;

  /// Ledger fallback balance: savings transfers are not expenses, but the
  /// money is no longer disposable, so they subtract here too.
  double get balance => totalIncome - totalExpense - totalSavingsTransfers;

  _MonthTotals get _allTime =>
      _d.allTime ??= _totals([for (final (t, _) in _ordered) t]);

  /// Gross amount moved per category over the last 90 days of confirmed
  /// rows, every type included — feeds the "Most used" ordering of the
  /// add/edit sheet's category picker.
  Map<String, double> categoryGrossRecent() => _d.categoryGross ??= () {
    final cutoff = DateTime.now().subtract(const Duration(days: 90));
    final gross = <String, double>{};
    for (final (t, _) in _ordered) {
      if (t.date.isBefore(cutoff)) continue;
      gross[t.categoryId] = (gross[t.categoryId] ?? 0) + t.amount;
    }
    return UnmodifiableMapView(gross);
  }();

  /// Confirmed transactions bucketed by month — see [_Derived.byMonth].
  /// Keyed on [Tx.effectiveDate]: a row counted in another month is that
  /// month's for every period figure.
  Map<int, List<Tx>> get _byMonth => _d.byMonth ??= () {
    final buckets = <int, List<Tx>>{};
    for (final (t, _) in _ordered) {
      final d = t.effectiveDate;
      (buckets[d.year * 12 + d.month] ??= []).add(t);
    }
    // [confirmedInMonth] hands the buckets out.
    return buckets..updateAll((_, rows) => UnmodifiableListView(rows));
  }();

  /// Confirmed rows whose [Tx.effectiveDate] falls in [month], oldest first.
  /// Uncounted wallet rows are included: filter with [countsInTotals].
  List<Tx> confirmedInMonth(DateTime month) =>
      _byMonth[month.year * 12 + month.month] ?? const [];

  /// Months holding at least one confirmed transaction, newest first — the
  /// dashboard's month jump offers these.
  List<DateTime> get monthsWithData {
    final keys = _byMonth.keys.toList()..sort((a, b) => b.compareTo(a));
    return keys.map((k) {
      final m = k % 12 == 0 ? 12 : k % 12;
      return DateTime((k - m) ~/ 12, m);
    }).toList();
  }

  /// Totals for [month], memoised per month — the dashboard and the six-month
  /// chart between them ask for the same months repeatedly on every change.
  _MonthTotals _monthTotals(DateTime month) =>
      _d.months[month.year * 12 + month.month] ??= _totals(
        _byMonth[month.year * 12 + month.month] ?? const [],
      );

  /// Totals for [month] counting only days 1..[day].
  ///
  /// Comparing a part-elapsed month against full ones makes the current month
  /// look cheap every time, so the comparisons line months up by day. A [day]
  /// covering the whole month delegates to [_monthTotals]: same cache, same
  /// figures, so a partial reading can never drift from the full one.
  _MonthTotals _monthTotalsThrough(DateTime month, int day) {
    if (day >= daysInMonth(month.year, month.month)) return _monthTotals(month);
    final key = month.year * 12 + month.month;
    return _d.partialMonths['$key|$day'] ??= _totals([
      for (final t in _byMonth[key] ?? const <Tx>[])
        if (t.effectiveDate.day <= day) t,
    ]);
  }

  /// Spend in [month] up to and including day-of-month [day].
  double expenseInMonthThrough(DateTime month, int day) =>
      _monthTotalsThrough(month, day).expense;

  /// Per-category spend in [month] up to and including [day], largest first.
  /// Transfer-free and raw-id keyed, exactly like [expenseByCategory].
  List<MapEntry<TxCategory, double>> expenseByCategoryThrough(
    DateTime month,
    int day,
  ) => _monthTotalsThrough(month, day).byCategory;

  /// Date of the earliest confirmed transaction, or null on an empty ledger:
  /// when the records start. The real date, not [Tx.effectiveDate]: a row
  /// counted in earlier says nothing about the days before it being on
  /// record. No cache slot: `_ordered` is memoised and sorted by date.
  DateTime? get firstTransactionDate =>
      _ordered.isEmpty ? null : _ordered.first.$1.date;

  /// Guards the bound stated on [_Derived.partialMonths].
  @visibleForTesting
  int get partialMonthCacheSize => _d.partialMonths.length;

  /// One pass producing every income/expense/savings figure for [rows].
  ///
  /// Own-account transfers (card bills/payments, bank-to-bank moves) are
  /// excluded from the income and expense sides: the money never left the
  /// user, so counting it inflates both. They remain in the ledger and in
  /// per-account views for auditing. `savings_out` is a transfer too, but is
  /// additionally surfaced on its own — it reduces disposable income.
  _MonthTotals _totals(List<Tx> rows) {
    var income = 0.0;
    var expense = 0.0;
    var savings = 0.0;
    var savingsOutflow = 0.0;
    var transferIn = 0.0;
    var transferOut = 0.0;
    final byCategory = <String, double>{};
    final transfersBy = <String, double>{};
    final transfersOutBy = <String, double>{};
    for (final t in rows) {
      // A wallet row left uncounted is in no figure at all, transfers too.
      if (!countsInTotals(t)) continue;
      // Only money moving OUT counts as saved — an income-typed row in this
      // category (import-reachable) would otherwise inflate `savings` and
      // make `balance` subtract money that actually came in.
      // A linked refund is in no figure, whatever its category: it and the
      // part of its purchase it pays back count as nothing.
      if (t.type == TxType.income && isLinkedRefund(t)) continue;
      // A money-out row counts only what its refunds left ([netAmountOf]).
      final moved = netAmountOf(t);
      if (t.categoryId == kSavingsTransferCategoryId &&
          t.type == TxType.expense) {
        // Display figure: the Saved card shows savings whether or not the
        // category is (still) a transfer.
        savingsOutflow += moved;
        // Balance figure: only while a transfer — un-transferred rows land
        // in `expense` below, and `balance = income − expense − savings`
        // must not subtract them twice.
        if (isTransferCategory(t.categoryId)) savings += moved;
      }
      if (isTransferCategory(t.categoryId)) {
        // Refunded in full: no zero bucket in the transfer lists. Within
        // half a paisa: refunds in parts can sum to a hair under the amount.
        if (moved < 0.005 && refundedFor(t) > 0) continue;
        if (t.type == TxType.income) {
          transferIn += moved;
        } else {
          transferOut += moved;
          // Row-direction bucket for budget/group math — must agree with
          // countsTowardBudget's per-row checks.
          if (!t.isMoneyToPerson) {
            transfersOutBy[t.categoryId] =
                (transfersOutBy[t.categoryId] ?? 0) + moved;
          }
        }
        transfersBy[t.categoryId] = (transfersBy[t.categoryId] ?? 0) + moved;
        continue; // byCategory stays transfer-free — income/expense untouched
      }
      if (t.type == TxType.income) {
        // (A linked refund left above: it takes its purchase down instead,
        // in the purchase's own period.)
        income += t.amount;
      } else {
        // Group splits: only the user's own share is spend; the fronted
        // remainder is money owed back, attributed to Paid for Others so it
        // stays tracked (transfers section) without inflating expense.
        // Display buckets ONLY (transferOut + transfersBy): the remainder
        // has no backing row, so it must stay out of transfersOutBy — the
        // row-direction bucket budget/group math folds. An include-mode
        // budget with the Paid for Others chip used to show ₹375 "spent"
        // while its tap-through list (countsTowardBudget, which can only
        // test the row's real category) came back empty.
        final spend = netSpendOf(t);
        // A purchase refunded in full adds no zero bucket: the category
        // lists and charts would show a ₹0 row for it. Within half a
        // paisa: refunds in parts can sum to a hair under the amount.
        if (spend >= 0.005 || refundedFor(t) == 0) {
          expense += spend;
          byCategory[t.categoryId] = (byCategory[t.categoryId] ?? 0) + spend;
        }
        final fronted = t.frontedAmount;
        if (fronted > 0) {
          transferOut += fronted;
          transfersBy[kPaidForOthersCategoryId] =
              (transfersBy[kPaidForOthersCategoryId] ?? 0) + fronted;
        }
      }
    }
    List<MapEntry<TxCategory, double>> sorted(
      Map<String, double> m, {
      TxType? fallbackType,
    }) {
      final entries = m.entries.map((e) {
        final cat = categoryById(e.key, fallbackType: fallbackType);
        // Keep the RAW bucket id even when the definition fell back to
        // "Other": dashboard rows deep-link a category filter by this id,
        // and the ledger rows still carry the dangling id — resolving the
        // key would send the tap to a filter that matches nothing.
        final key = cat.id == e.key
            ? cat
            : TxCategory(
                id: e.key,
                label: cat.label,
                icon: cat.icon,
                color: cat.color,
                type: cat.type,
                isTransfer: cat.isTransfer,
              );
        return MapEntry(key, e.value);
      }).toList();
      entries.sort((a, b) => b.value.compareTo(a.value));
      // [expenseByCategory] and its kin hand these out.
      return UnmodifiableListView(entries);
    }

    return _MonthTotals(
      income: income,
      expense: expense,
      savings: savings,
      savingsOutflow: savingsOutflow,
      byCategory: sorted(byCategory, fallbackType: TxType.expense),
      transferIn: transferIn,
      transferOut: transferOut,
      transfersByCategory: sorted(transfersBy),
      transferOutByCategory: sorted(transfersOutBy),
    );
  }

  double incomeInMonth(DateTime month) => _monthTotals(month).income;

  double expenseInMonth(DateTime month) => _monthTotals(month).expense;

  /// Monthly spend for budget purposes. Transfers are already excluded from
  /// [expenseInMonth]; this alias survives for call sites and future
  /// budget-specific exclusions.
  double budgetSpentInMonth(DateTime month) => expenseInMonth(month);

  /// Money moved into savings instruments during [month].
  double savingsTransfersInMonth(DateTime month) => _monthTotals(month).savings;

  /// Savings-category outflow during [month] regardless of the category's
  /// transfer flag — the Saved card's display figure. Differs from
  /// [savingsTransfersInMonth] only when the user un-transferred the
  /// category (the money then also counts inside expense).
  double savingsOutflowInMonth(DateTime month) =>
      _monthTotals(month).savingsOutflow;

  /// Spend per day-of-month for [month] — the heatmap's cells. Uses the
  /// canonical money-out predicate (expense-typed, non-transfer), so the
  /// days sum to the Spent card. Confirmed rows only. With [only], just the
  /// rows it [HeatmapFilter.matches].
  Map<int, double> expenseByDayInMonth(DateTime month, {HeatmapFilter? only}) {
    final rows = _byMonth[month.year * 12 + month.month];
    if (rows == null) return const {};
    final byDay = <int, double>{};
    for (final t in rows) {
      if (t.type != TxType.expense ||
          isTransferCategory(t.categoryId) ||
          !countsInTotals(t) ||
          (only != null && !only.matches(t))) {
        continue;
      }
      final spend = netSpendOf(t);
      // Refunded in full, to within half a paisa: no spend that day from
      // this row.
      if (spend < 0.005 && refundedFor(t) > 0) continue;
      final day = t.effectiveDate.day;
      byDay[day] = (byDay[day] ?? 0) + spend;
    }
    return byDay;
  }

  /// Spend and payment count on one calendar [day], by the same rule as
  /// [expenseByDayInMonth] (the user's own share of split bills, linked
  /// refunds taken off).
  ({double spent, int count}) spendOnDay(DateTime day) {
    final rows = _byMonth[day.year * 12 + day.month];
    var spent = 0.0;
    var count = 0;
    for (final t in rows ?? const <Tx>[]) {
      if (t.effectiveDate.day != day.day ||
          t.type != TxType.expense ||
          isTransferCategory(t.categoryId) ||
          !countsInTotals(t)) {
        continue;
      }
      final spend = netSpendOf(t);
      // Refunded in full: no payment that day, as in [expenseByDayInMonth].
      if (spend < 0.005 && refundedFor(t) > 0) continue;
      spent += spend;
      count++;
    }
    return (spent: spent, count: count);
  }

  /// Confirmed money-out rows counted on one calendar [day], for the
  /// heatmap's day-tap sheet. A refunded purchase stays listed, even when
  /// refunded in full; what it adds to the day is [netSpendOf]. With
  /// [only], just the rows it [HeatmapFilter.matches].
  List<Tx> expensesOnDay(DateTime day, {HeatmapFilter? only}) => [
    for (final t in transactions)
      if (t.type == TxType.expense &&
          !isTransferCategory(t.categoryId) &&
          countsInTotals(t) &&
          (only == null || only.matches(t)) &&
          t.effectiveDate.year == day.year &&
          t.effectiveDate.month == day.month &&
          t.effectiveDate.day == day.day)
        t,
  ];

  /// Average money-out per weekday (index 0 = Monday … 6 = Sunday) across
  /// the whole confirmed history. Each weekday's total is divided by how
  /// many times that weekday OCCURRED between the first transaction and
  /// today — quiet Mondays drag the Monday average down, so this answers
  /// "which days do I usually spend more", not "which days have I ever
  /// spent on". With [only], just the rows it [HeatmapFilter.matches],
  /// still divided over the whole history's weekdays.
  List<double> avgExpenseByWeekday({HeatmapFilter? only}) => only == null
      ? _d.weekdayAvg ??= UnmodifiableListView(_weekdayAvg())
      : _d.weekdayAvgBy[only.stored] ??= UnmodifiableListView(
          _weekdayAvg(only),
        );

  List<double> _weekdayAvg([HeatmapFilter? only]) {
    final rows = _ordered;
    if (rows.isEmpty) return List.filled(7, 0);
    final totals = List<double>.filled(7, 0);
    // The day a row counts on, like the heatmap cells beside this strip.
    var first = rows.first.$1.effectiveDate;
    for (final (t, _) in rows) {
      final d = t.effectiveDate;
      if (d.isBefore(first)) first = d;
      if (t.type != TxType.expense ||
          isTransferCategory(t.categoryId) ||
          !countsInTotals(t) ||
          (only != null && !only.matches(t))) {
        continue;
      }
      totals[d.weekday - 1] += netSpendOf(t);
    }
    final start = DateTime(first.year, first.month, first.day);
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day);
    final days = calendarDaysBetween(start, end) + 1;
    // Occurrences of each weekday in [start, end]: every weekday appears
    // days ~/ 7 times, plus one for each weekday in the leftover span.
    final counts = List<int>.filled(7, days ~/ 7);
    for (var i = 0; i < days % 7; i++) {
      counts[(start.weekday - 1 + i) % 7]++;
    }
    return [
      for (var w = 0; w < 7; w++) counts[w] == 0 ? 0 : totals[w] / counts[w],
    ];
  }

  /// Expense totals per category for the given month, largest first.
  List<MapEntry<TxCategory, double>> expenseByCategory(DateTime month) =>
      _monthTotals(month).byCategory;

  // --- Year aggregates (dashboard Year view) --------------------------------
  //
  // Built from the memoised month totals rather than a separate pass: the
  // twelve lookups are cached individually, so flipping between the month
  // and year views costs nothing after the first paint.
  //
  // A year is named by its first calendar year and starts in [startMonth]
  // (1 is the calendar year, 4 the April to March financial year).

  static Iterable<DateTime> _monthsOf(int year, [int startMonth = 1]) =>
      yearMonths(year, startMonth);

  double incomeInYear(int year, {int startMonth = 1}) =>
      _monthsOf(year, startMonth).fold(0.0, (s, m) => s + incomeInMonth(m));

  double expenseInYear(int year, {int startMonth = 1}) =>
      _monthsOf(year, startMonth).fold(0.0, (s, m) => s + expenseInMonth(m));

  double transferOutInYear(int year, {int startMonth = 1}) => _monthsOf(
    year,
    startMonth,
  ).fold(0.0, (s, m) => s + transferOutInMonth(m));

  double savingsOutflowInYear(int year, {int startMonth = 1}) => _monthsOf(
    year,
    startMonth,
  ).fold(0.0, (s, m) => s + savingsOutflowInMonth(m));

  /// [savingsTransfersInMonth] summed over the year: savings outflow only
  /// while the category is a transfer, the part not already in expense.
  double savingsTransfersInYear(int year, {int startMonth = 1}) => _monthsOf(
    year,
    startMonth,
  ).fold(0.0, (s, m) => s + savingsTransfersInMonth(m));

  /// Expense totals per category across [year], largest first.
  List<MapEntry<TxCategory, double>> expenseByCategoryInYear(
    int year, {
    int startMonth = 1,
  }) {
    final totals = <String, (TxCategory, double)>{};
    for (final m in _monthsOf(year, startMonth)) {
      for (final e in _monthTotals(m).byCategory) {
        final prev = totals[e.key.id];
        totals[e.key.id] = (e.key, (prev?.$2 ?? 0) + e.value);
      }
    }
    final out = [for (final (cat, total) in totals.values) MapEntry(cat, total)]
      ..sort((a, b) => b.value.compareTo(a.value));
    return out;
  }

  /// Income and expense per month of [year], its first month first.
  List<({DateTime month, double income, double expense})> monthlySeries(
    int year, {
    int startMonth = 1,
  }) => [
    for (final m in _monthsOf(year, startMonth))
      (month: m, income: incomeInMonth(m), expense: expenseInMonth(m)),
  ];

  /// Money that arrived via transfer categories during [month].
  double transferInInMonth(DateTime month) => _monthTotals(month).transferIn;

  /// Money that left via transfer categories during [month].
  double transferOutInMonth(DateTime month) => _monthTotals(month).transferOut;

  /// Transfer totals per category (both directions) for [month], largest
  /// first.
  List<MapEntry<TxCategory, double>> transfersByCategoryInMonth(
    DateTime month,
  ) => _monthTotals(month).transfersByCategory;

  /// Spending per parent group for [month], largest first. The null group is
  /// the "Other" bucket: expense categories with no assignment (ungrouped
  /// transfer categories are left out entirely).
  ///
  /// Only money-out rows count — plain expenses plus expense-typed transfer
  /// rows whose category is grouped (per the user's rule, a grouped transfer
  /// simply adds to its group's sum). Money-in transfers are not spend and
  /// are ignored here. Plain income categories are never groupable.
  List<(CategoryGroup?, double)> groupSpendInMonth(DateTime month) {
    final t = _monthTotals(month);
    final byId = {for (final g in _groups) g.id: g};
    final sums = <String?, double>{};
    for (final e in t.byCategory) {
      final g = _groupAssignments[e.key.id];
      sums[g] = (sums[g] ?? 0) + e.value;
    }
    // Row-direction bucket, not the gross transfersByCategory filtered by
    // the CATEGORY's type: an income-typed row in an expense transfer
    // category (import-reachable) must not inflate its group's spend.
    // Ungrouped transfers stay out of "Other": savings moves and card
    // payments are not spending the user filed anywhere.
    for (final e in t.transferOutByCategory) {
      final g = _groupAssignments[e.key.id];
      if (g == null || !byId.containsKey(g)) continue;
      sums[g] = (sums[g] ?? 0) + e.value;
    }
    final result = <(CategoryGroup?, double)>[
      for (final e in sums.entries)
        // An expense category's dangling assignment (group deleted) lands
        // in "Other" too; a dangling transfer was skipped above.
        (e.key == null ? null : byId[e.key], e.value),
    ];
    result.sort((a, b) => b.$2.compareTo(a.$2));
    return result;
  }

  /// What counts as spent toward [b] during [month].
  ///
  /// Include mode: only the picked categories, and a picked money-out
  /// transfer category counts too. Exclude mode: all non-transfer spending
  /// except the picked categories — transfers never count unless explicitly
  /// included via include mode.
  /// Whether one transaction counts toward [b] — the row-level twin of
  /// [budgetSpentFor]; the two must stay in agreement.
  /// A tag budget counts every money-out row carrying its tag, in any
  /// category and money-out transfers too, on the days its dates cover.
  /// Money lent or paid back counts toward none ([Tx.isMoneyToPerson]).
  bool countsTowardBudget(Tx t, SpendBudget b) {
    if (t.type != TxType.expense || t.isMoneyToPerson || !countsInTotals(t)) {
      return false;
    }
    if (b.tag case final tag?) {
      return b.coversDay(t.effectiveDate) &&
          t.tags.any((x) => tagKey(x) == tagKey(tag));
    }
    switch (b.mode) {
      case BudgetMode.include:
        return b.categoryIds.contains(t.categoryId);
      case BudgetMode.exclude:
        return !isTransferCategory(t.categoryId) &&
            !b.categoryIds.contains(t.categoryId);
    }
  }

  double budgetSpentFor(SpendBudget b, DateTime month) {
    var sum = 0.0;
    for (final e in budgetBreakdownFor(b, month)) {
      sum += e.value;
    }
    return sum;
  }

  /// The part of [budgetSpentFor] that rests on guessed categories
  /// ([Tx.categoryGuessed]). Budget alerts leave it out until the user
  /// confirms or changes those rows.
  double guessedSpendFor(SpendBudget b, DateTime month) {
    var sum = 0.0;
    for (final t in _budgetRows(b, month)) {
      if (t.categoryGuessed && countsTowardBudget(t, b)) sum += netSpendOf(t);
    }
    return _paise(sum);
  }

  /// The confirmed rows [b] can count in [month]: that month's rows, or for
  /// a dated budget the rows of every month its dates touch, whatever
  /// [month] is. [countsTowardBudget] still decides each row.
  List<Tx> _budgetRows(SpendBudget b, DateTime month) {
    final r = b.range;
    if (r == null) return confirmedInMonth(month);
    return [
      for (
        var m = DateTime(r.start.year, r.start.month);
        !m.isAfter(r.end);
        m = DateTime(m.year, m.month + 1)
      )
        ...confirmedInMonth(m),
    ];
  }

  /// The guessed part of [categoryId]'s spend in [month], as
  /// [expenseByCategory] counts it.
  double guessedSpendIn(DateTime month, String categoryId) => _guessedSpend(
    month,
    (t) =>
        t.type == TxType.expense &&
        t.categoryId == categoryId &&
        !isTransferCategory(t.categoryId) &&
        countsInTotals(t),
  );

  /// The guessed part of [budgetSpentInMonth], for the overall cap.
  double guessedSpendInMonth(DateTime month) => _guessedSpend(
    month,
    (t) =>
        t.type == TxType.expense &&
        !isTransferCategory(t.categoryId) &&
        countsInTotals(t),
  );

  double _guessedSpend(DateTime month, bool Function(Tx) counts) {
    var sum = 0.0;
    for (final t in confirmedInMonth(month)) {
      if (t.categoryGuessed && counts(t)) sum += netSpendOf(t);
    }
    return _paise(sum);
  }

  /// Per-category composition of [budgetSpentFor] — the budget detail
  /// sheet's pie. Built from the same buckets, so its sum always equals
  /// the bar's figure by construction. Uses the row-direction transfer
  /// bucket (not the gross one filtered by category type), keeping the
  /// figure in agreement with [countsTowardBudget]'s per-row semantics.
  List<MapEntry<TxCategory, double>> budgetBreakdownFor(
    SpendBudget b,
    DateTime month,
  ) {
    if (b.tag != null) {
      // Totals over exactly the rows the budget's list shows, so the bar,
      // the pie and the Transactions filter stay equal.
      final t = _totals([
        for (final r in _budgetRows(b, month))
          if (countsTowardBudget(r, b)) r,
      ]);
      return [...t.byCategory, ...t.transferOutByCategory]
        ..sort((a, b) => b.value.compareTo(a.value));
    }
    final t = _monthTotals(month);
    final entries = switch (b.mode) {
      BudgetMode.include => <MapEntry<TxCategory, double>>[
        for (final e in t.byCategory)
          if (b.categoryIds.contains(e.key.id)) e,
        for (final e in t.transferOutByCategory)
          if (b.categoryIds.contains(e.key.id)) e,
      ],
      BudgetMode.exclude => <MapEntry<TxCategory, double>>[
        for (final e in t.byCategory)
          if (!b.categoryIds.contains(e.key.id)) e,
      ],
    };
    entries.sort((a, b) => b.value.compareTo(a.value));
    return entries;
  }

  /// A dated budget's spend for each day of its range, first day first;
  /// empty for a monthly budget. Counted as [budgetBreakdownFor] counts:
  /// transfers at [netAmountOf], other rows at [netSpendOf].
  List<double> budgetSpendByDay(SpendBudget b) {
    final r = b.range;
    if (r == null) return const [];
    final days = List<double>.filled(daysCovered(r.start, r.end), 0.0);
    for (final t in _budgetRows(b, r.start)) {
      if (!countsTowardBudget(t, b)) continue;
      final i = daysCovered(r.start, t.effectiveDate) - 1;
      days[i] += isTransferCategory(t.categoryId)
          ? netAmountOf(t)
          : netSpendOf(t);
    }
    return [for (final d in days) _paise(d)];
  }

  /// Collection names whose stored blob failed to decode during [load] and
  /// was skipped. Non-empty means the user should be told (the home screen
  /// shows a banner) — the alternative used to be an unhandled throw and a
  /// permanent loading spinner on every launch. A name starting "some " (as
  /// 'some transactions') means the collection loaded with unreadable
  /// entries left out; 'setup' means a step after the decodes failed.
  final List<String> _loadWarnings = [];
  List<String> get loadWarnings => List.unmodifiable(_loadWarnings);

  /// Whether the 'some transactions' warning stands because the ledger was
  /// read from an older copy (the backup, a temporary file, the copy made
  /// at the move), so the newest rows may be missing. Gone with the warning.
  bool get loadedFromOlderCopy =>
      _fromOlderCopy && _loadWarnings.contains('some transactions');
  bool _fromOlderCopy = false;

  /// Whether the collection [name] loaded whole: it did not fail, and no
  /// entry of it was left out. A step that prunes, links or saves on the
  /// strength of a complete collection runs only then; on a partial one it
  /// would, for example, unlink a transfer whose other leg was the row left
  /// out, and save that.
  bool _loadedWhole(String name) =>
      !_loadWarnings.contains(name) && !_loadWarnings.contains('some $name');

  /// Whether the balances of the accounts here can be trusted: every row
  /// loaded, and so did the accounts, but for ones that are set aside.
  bool get balancesLoaded =>
      _loadedWhole('transactions') && !_loadWarnings.contains('accounts');

  /// The stored account entries [load] could not read, as decoded JSON.
  /// Every write of the accounts appends them unchanged, so a save never
  /// drops them; only Delete all data and a replace restore let them go.
  final List<Object?> _setAsideAccounts = [];

  /// The keys the [_setAsideAccounts] entries hold, where readable. No
  /// account is made for one ([_ensureAccount]): its rows wait for their
  /// own account rather than move to a new one.
  /// Whether [entry] encodes back to JSON.
  static bool _writable(Object? entry) {
    try {
      jsonEncode(entry);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The stored names of the [_setAsideAccounts] entries, null where none
  /// reads: what the warning banner names.
  List<String?> get setAsideAccountNames => [
    for (final e in _setAsideAccounts)
      if (e is Map && e['name'] is String && (e['name'] as String).isNotEmpty)
        e['name'] as String
      else
        null,
  ];

  Set<String> get _setAsideKeys => {
    for (final e in _setAsideAccounts)
      if (e is Map && e['keys'] is List)
        for (final k in e['keys'] as List)
          if (k is String) k,
  };

  /// Runs one collection's decode; on ANY failure the collection is left in
  /// [reset]'s state and the name is recorded, so a single corrupted blob
  /// can never prevent the rest of the data from loading.
  Future<void> _guardedLoad(
    String name,
    Future<void> Function() decode,
    void Function() reset, {
    Future<void> Function()? quarantine,
  }) async {
    try {
      await decode();
    } catch (_) {
      reset();
      _loadWarnings.add(name);
      // Keep the unreadable bytes under a side key: the next successful
      // save overwrites the live key with the reset (empty) state, and
      // without a copy the original data would be gone for good — even an
      // out-of-band repair becomes impossible.
      try {
        await quarantine?.call();
      } catch (_) {}
    }
  }

  /// Reads [raw]'s entries one at a time: an entry [read] throws on is left
  /// out and counted, so one bad row does not cost the rest; [onSkip] is
  /// handed each entry left out. Throws when [raw] is not a list.
  static (List<T>, int) _decodeEach<T>(
    Object? raw,
    T Function(Map<String, dynamic>) read, {
    void Function(Object? entry)? onSkip,
  }) {
    final out = <T>[];
    var skipped = 0;
    for (final e in raw as List) {
      try {
        out.add(read(e as Map<String, dynamic>));
      } catch (_) {
        skipped++;
        onSkip?.call(e);
      }
    }
    return (out, skipped);
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _loadWarnings.clear();
    _reminderMarks.clear();
    _owedFlags.clear();
    // The stored bytes of a collection that did not load, or loaded with
    // entries left out, go under a side key before anything can save over
    // them. The next save writes only what loaded, and without the copy the
    // rest would be gone for good. Like the ledger's copy has always been,
    // it is rewritten on every load that fails.
    // The ledger's copy goes where the ledger lives: its own folder once
    // the ledger has moved there.
    Future<void> Function() copyOf(String key, String raw) => key == _txKey
        ? () => _ledger.quarantine(prefs, raw)
        : () => prefs.setString('${key}_corrupt', raw);
    // Some entries were left out: the user is told, and the bytes are kept.
    // Called last in a decode, so a later throw cannot add a second warning.
    Future<void> partly(String name, String key, String raw) async {
      _loadWarnings.add(name);
      try {
        await copyOf(key, raw)();
      } catch (_) {}
    }

    // The store settles where the ledger is read from (its own files, or
    // the preferences key until they hold it) before anything decodes, so
    // the copy of unreadable bytes goes to the right place.
    final ledger = await _ledger.open(prefs);
    if (ledger.failed) {
      // No readable copy, or the files cannot be reached: never an empty
      // ledger that looks whole.
      _transactions.clear();
      _loadWarnings.add('transactions');
    }
    final txRaw = ledger.payload;
    if (txRaw != null) {
      await _guardedLoad(
        'transactions',
        () async {
          final (decoded, skipped) = _decodeEach(
            await _decodeTxBlob(txRaw),
            Tx.fromJson,
          );
          _transactions
            ..clear()
            ..addAll(decoded);
          if (skipped > 0) await partly('some transactions', _txKey, txRaw);
        },
        _transactions.clear,
        quarantine: copyOf(_txKey, txRaw),
      );
      // Read from a copy other than ledger.json (the backup, a temporary
      // file, the copy made at the move): rows saved after it are missing,
      // as with a partly read ledger. Added once: a copy that also had
      // rows left out already carries the warning. Its file stays, so no
      // second copy is made.
      _fromOlderCopy = ledger.stale;
      if (ledger.stale && _loadedWhole('transactions')) {
        _loadWarnings.add('some transactions');
      }
    }
    final rulesRaw = prefs.getString(_rulesKey);
    if (rulesRaw != null) {
      await _guardedLoad(
        'rules',
        () async {
          final decoded = (jsonDecode(rulesRaw) as List)
              .map((e) => ClassifierRule.fromJson(e as Map<String, dynamic>))
              .toList();
          _rules
            ..clear()
            ..addAll(decoded);
        },
        _rules.clear,
        quarantine: copyOf(_rulesKey, rulesRaw),
      );
    }
    final accountsRaw = prefs.getString(_accountsKey);
    _setAsideAccounts.clear();
    if (accountsRaw != null) {
      // Entry by entry: an account that does not read is set aside, and
      // every later save writes it back as stored ([_setAsideAccounts]), so
      // the list stays 'some accounts' on each launch. The passes that check
      // links skip while it does ([_loadedWhole]): with the account left
      // out they would unlink reminders and cards from it for good.
      await _guardedLoad(
        'accounts',
        () async {
          final setAside = <Object?>[];
          // One that cannot be written back (a number too large to store,
          // read as Infinity) would fail every save: it stays in the
          // corrupt copy only.
          final (decoded, skipped) = _decodeEach(
            jsonDecode(accountsRaw),
            Account.fromJson,
            onSkip: (e) {
              if (_writable(e)) setAside.add(e);
            },
          );
          _accounts
            ..clear()
            ..addAll(decoded);
          _setAsideAccounts.addAll(setAside);
          if (skipped > 0) {
            await partly('some accounts', _accountsKey, accountsRaw);
          }
        },
        () {
          _accounts.clear();
          _setAsideAccounts.clear();
        },
        quarantine: copyOf(_accountsKey, accountsRaw),
      );
    }
    final importRulesRaw = prefs.getString(_importRulesKey);
    if (importRulesRaw != null) {
      await _guardedLoad(
        'import rules',
        () async {
          final decoded = (jsonDecode(importRulesRaw) as List)
              .map((e) => ImportRule.fromJson(e as Map<String, dynamic>))
              .toList();
          _importRules
            ..clear()
            ..addAll(decoded);
          // Before any import reads them, notified or not.
          _syncSenderLists();
        },
        _importRules.clear,
        quarantine: copyOf(_importRulesKey, importRulesRaw),
      );
    }
    final customCatsRaw = prefs.getString(_customCategoriesKey);
    if (customCatsRaw != null) {
      await _guardedLoad(
        'categories',
        () async {
          setCustomCategories(
            (jsonDecode(customCatsRaw) as List)
                .map((e) => TxCategory.fromJson(e as Map<String, dynamic>))
                .toList(),
          );
        },
        () => setCustomCategories(const []),
        quarantine: copyOf(_customCategoriesKey, customCatsRaw),
      );
    }
    final overridesRaw = prefs.getString(_builtinOverridesKey);
    if (overridesRaw != null) {
      await _guardedLoad(
        'category styles',
        () async {
          setBuiltinOverrides({
            for (final e in jsonDecode(overridesRaw) as List)
              (e as Map<String, dynamic>)['id'] as String: TxCategory.fromJson(
                e,
              ),
          });
        },
        () => setBuiltinOverrides(const {}),
        quarantine: copyOf(_builtinOverridesKey, overridesRaw),
      );
    }
    final groupsRaw = prefs.getString(_groupsKey);
    if (groupsRaw != null) {
      await _guardedLoad(
        'groups',
        () async {
          final blob = jsonDecode(groupsRaw) as Map<String, dynamic>;
          final (groups, skipped) = _decodeEach(
            blob['groups'] ?? const [],
            CategoryGroup.fromJson,
          );
          final assignments = Map<String, String>.from(
            blob['assignments'] as Map? ?? const {},
          );
          _groups
            ..clear()
            ..addAll(groups);
          _groupAssignments
            ..clear()
            ..addAll(assignments);
          if (skipped > 0) await partly('some groups', _groupsKey, groupsRaw);
        },
        () {
          _groups.clear();
          _groupAssignments.clear();
        },
        quarantine: copyOf(_groupsKey, groupsRaw),
      );
    }
    final budgetsRaw = prefs.getString(_budgetsKey);
    if (budgetsRaw != null) {
      await _guardedLoad(
        'budgets',
        () async {
          final (decoded, skipped) = _decodeEach(
            jsonDecode(budgetsRaw),
            SpendBudget.fromJson,
          );
          _budgets
            ..clear()
            ..addAll(decoded);
          if (skipped > 0) {
            await partly('some budgets', _budgetsKey, budgetsRaw);
          }
        },
        _budgets.clear,
        quarantine: copyOf(_budgetsKey, budgetsRaw),
      );
    }
    final aliasesRaw = prefs.getString(_merchantAliasesKey);
    if (aliasesRaw != null) {
      await _guardedLoad(
        'merchantAliases',
        () async {
          _merchantAliases
            ..clear()
            ..addAll(_decodeAliases(jsonDecode(aliasesRaw)));
        },
        _merchantAliases.clear,
        quarantine: copyOf(_merchantAliasesKey, aliasesRaw),
      );
    }
    final tagColorsRaw = prefs.getString(_tagColorsKey);
    if (tagColorsRaw != null) {
      await _guardedLoad(
        'tag colours',
        () async {
          _tagColors
            ..clear()
            ..addAll(_decodeTagColors(jsonDecode(tagColorsRaw)));
        },
        _tagColors.clear,
        quarantine: copyOf(_tagColorsKey, tagColorsRaw),
      );
    }
    final tagNamesRaw = prefs.getString(_tagNamesKey);
    if (tagNamesRaw != null) {
      await _guardedLoad(
        'tag names',
        () async {
          _savedTags
            ..clear()
            ..addAll(_decodeTagNames(jsonDecode(tagNamesRaw)));
        },
        _savedTags.clear,
        quarantine: copyOf(_tagNamesKey, tagNamesRaw),
      );
    }
    final savedFiltersRaw = prefs.getString(_savedFiltersKey);
    if (savedFiltersRaw != null) {
      await _guardedLoad(
        'saved filters',
        () async {
          _savedFilters
            ..clear()
            ..addAll(_decodeSavedFilters(jsonDecode(savedFiltersRaw)));
        },
        _savedFilters.clear,
        quarantine: copyOf(_savedFiltersKey, savedFiltersRaw),
      );
    }
    final favouritesRaw = prefs.getString(_favouritesKey);
    if (favouritesRaw != null) {
      await _guardedLoad(
        'favourites',
        () async {
          _favourites
            ..clear()
            ..addAll(_decodeFavourites(jsonDecode(favouritesRaw)));
        },
        _favourites.clear,
        quarantine: copyOf(_favouritesKey, favouritesRaw),
      );
    }
    final pinsRaw = prefs.getString(_subscriptionPinsKey);
    if (pinsRaw != null) {
      await _guardedLoad(
        'subscription marks',
        () async {
          _subscriptionPins
            ..clear()
            ..addAll(_decodePins(jsonDecode(pinsRaw)));
        },
        _subscriptionPins.clear,
        quarantine: copyOf(_subscriptionPinsKey, pinsRaw),
      );
    }
    final patternPaidRaw = prefs.getString(_patternPaidKey);
    if (patternPaidRaw != null) {
      await _guardedLoad(
        'payment marks',
        () async {
          _patternPaid
            ..clear()
            ..addAll(_decodePatternPaid(jsonDecode(patternPaidRaw)));
        },
        _patternPaid.clear,
        quarantine: copyOf(_patternPaidKey, patternPaidRaw),
      );
    }
    final remindersRaw = prefs.getString(_remindersKey);
    if (remindersRaw != null) {
      await _guardedLoad(
        'reminders',
        () async {
          final (decoded, skipped) = _decodeEach(
            jsonDecode(remindersRaw),
            Reminder.fromJson,
          );
          _reminders
            ..clear()
            ..addAll(decoded);
          if (skipped > 0) {
            await partly('some reminders', _remindersKey, remindersRaw);
          }
        },
        _reminders.clear,
        quarantine: copyOf(_remindersKey, remindersRaw),
      );
    }
    // Every step from here on is best-effort, as the migration block below
    // is: a throw in one is recorded under 'setup' and the next step still
    // runs, so the app always finishes loading. A step that throws on the
    // stored data would otherwise throw again on every launch and leave the
    // app on its loading spinner for good.
    Future<void> step(FutureOr<void> Function() body) async {
      try {
        await body();
      } catch (_) {
        if (!_loadWarnings.contains('setup')) _loadWarnings.add('setup');
      }
    }

    // Index must be live before backfill so _ensureAccount sees existing keys.
    await step(_rebuildKeyIndex);
    // The steps below that read the ledger or the reminders and then prune,
    // link or save run only when that collection loaded whole: on a partial
    // one their reading is wrong, and the save or the done-flag would make
    // it final.
    final ledgerWhole = _loadedWhole('transactions');
    // Seeding + migrations are best-effort: a failure mid-way (disk full,
    // an isolate dying during a persist) must not prevent the app from
    // opening — flags follow data, so an aborted pass simply re-runs. A
    // flag is stored only once its pass's save has landed
    // ([_flagOnceSaved]).
    try {
      // One-time seeding of the built-in keyword classifications as editable
      // rules. Appended after any existing user rules so user rules keep
      // priority (first match wins). Existing history is left untouched — it
      // was already categorised by the same keywords at import time.
      // Seed data is persisted BEFORE the done-flag is recorded (the same
      // crash-safety invariant the migrations below follow): a crash in
      // between re-runs the seed instead of leaving built-ins permanently
      // absent behind a flag that says they exist.
      if (!(prefs.getBool(_rulesSeededKey) ?? false)) {
        _seedDefaultRules();
        final landed = await _persist(rules: true);
        await _flagOnceSaved(prefs, _rulesSeededKey, landed, {'rules'});
      }
      // One-time seeding of the parser's ignore phrases and spam signals as
      // editable import rules.
      if (!(prefs.getBool(_importRulesSeededKey) ?? false)) {
        _seedDefaultImportRules();
        final landed = await _persist(importRules: true);
        await _flagOnceSaved(prefs, _importRulesSeededKey, landed, {
          'importRules',
        });
      }
      // One-shot removal of retired built-in ignore phrases: 'reversed'
      // dropped refund alerts (leaving the original debit uncancelled) and
      // 'is due'/'due on' rejected completed-EMI debits with a "next due"
      // footer. Only rules still in factory form (built-in id AND unchanged
      // pattern) are removed — anything the user edited is theirs.
      if (!(prefs.getBool(_importRulesPrunedKey) ?? false)) {
        const retired = ['reversed', 'is due', 'due on'];
        final before = _importRules.length;
        _importRules.removeWhere(
          (r) =>
              r.kind == ImportRuleKind.ignore &&
              retired.contains(r.pattern) &&
              r.id == _builtinImportRuleId(r.pattern, ImportRuleKind.ignore),
        );
        final landed =
            _importRules.length == before || await _persist(importRules: true);
        await _flagOnceSaved(prefs, _importRulesPrunedKey, landed, {
          'importRules',
        });
      }
      // One-time top-up with the ignore phrases added in 1.28. Only those:
      // re-running the full seed would bring back built-ins the user deleted.
      if (!(prefs.getBool(_importRulesSeededV2Key) ?? false)) {
        final existingIds = _importRules.map((r) => r.id).toSet();
        var added = false;
        for (final pattern in kIgnorePhrasesAddedV128) {
          final id = _builtinImportRuleId(pattern, ImportRuleKind.ignore);
          if (existingIds.contains(id)) continue;
          _importRules.add(
            ImportRule(id: id, pattern: pattern, kind: ImportRuleKind.ignore),
          );
          added = true;
        }
        final landed = !added || await _persist(importRules: true);
        await _flagOnceSaved(prefs, _importRulesSeededV2Key, landed, {
          'importRules',
        });
      }
      // The same one-time top-up for the ignore phrases added in 2.3.1.
      if (!(prefs.getBool(_importRulesSeededV3Key) ?? false)) {
        final existingIds = _importRules.map((r) => r.id).toSet();
        var added = false;
        for (final pattern in kIgnorePhrasesAddedV231) {
          final id = _builtinImportRuleId(pattern, ImportRuleKind.ignore);
          if (existingIds.contains(id)) continue;
          _importRules.add(
            ImportRule(id: id, pattern: pattern, kind: ImportRuleKind.ignore),
          );
          added = true;
        }
        final landed = !added || await _persist(importRules: true);
        await _flagOnceSaved(prefs, _importRulesSeededV3Key, landed, {
          'importRules',
        });
      }
      // One-time seeding of the starter parent groups. The flag — not the data —
      // gates reseeding, so deleting or renaming Needs/Wants sticks.
      // Not over groups that failed to load or loaded in part: they only
      // look empty. The flag stays unset, so a later launch decides.
      if (!(prefs.getBool(_groupsSeededKey) ?? false) &&
          _loadedWhole('groups')) {
        var landed = true;
        if (_groups.isEmpty && _groupAssignments.isEmpty) {
          _seedDefaultGroups();
          landed = await _persist(groups: true);
        }
        await _flagOnceSaved(prefs, _groupsSeededKey, landed, {'groups'});
      }
      // Once, on the first launch of 2.3.9: Fees & Charges joins the group
      // Bills & Utilities is in, so card EMI charges, which moved there,
      // stay in that group and its budgets. A later unassign sticks. Not
      // over groups that failed to load or loaded in part.
      if (!(prefs.getBool(_feesGroupedKey) ?? false) &&
          _loadedWhole('groups')) {
        final billsGroup = _groupAssignments['bills'];
        if (!_groupAssignments.containsKey(kFeesCategoryId) &&
            billsGroup != null &&
            _groups.any((g) => g.id == billsGroup)) {
          _groupAssignments[kFeesCategoryId] = billsGroup;
          await _persist(groups: true);
        }
        if (!_persistFailed) await prefs.setBool(_feesGroupedKey, true);
      }
      // The migration passes below mark what they touched instead of each
      // persisting; one combined write at the end replaces the up-to-five full
      // ledger re-encodes a first launch after an upgrade used to cost. The
      // done-flags are only recorded after that write lands, so a crash
      // mid-load re-runs the passes instead of silently skipping them. Each
      // reads the ledger: on one that did not load whole they wait, their
      // flags unset, for a launch that reads it whole.
      var migrationTxDirty = false;
      var migrationAccountsDirty = false;
      final migrationFlags = <String>[];
      // One-time backfill: derive account keys + balances for SMS transactions
      // imported before account tracking existed, by re-reading their stored
      // SMS body. Auto-creates the discovered accounts.
      if (ledgerWhole && !(prefs.getBool(_accountsMigratedKey) ?? false)) {
        var changed = false;
        for (var i = 0; i < _transactions.length; i++) {
          final t = _transactions[i];
          if (t.source != TxSource.sms || t.acctKey != null) continue;
          final (key, isCard) = SmsTxnParser.accountKeyOf(t.sender, t.smsText);
          final bal = SmsTxnParser.balanceAfterOf(t.smsText);
          if (key == null && bal == null) continue;
          _transactions[i] = t.copyWith(acctKey: key, balanceAfter: bal);
          if (key != null) _ensureAccount(key, isCard: isCard);
          changed = true;
        }
        migrationFlags.add(_accountsMigratedKey);
        if (changed || _accounts.isNotEmpty) {
          migrationTxDirty = true;
          migrationAccountsDirty = true;
        }
      }
      // One-time re-derivation: account-key, balance and timestamp extraction all
      // widened after existing data was imported (digit-prefixed card masks like
      // "4xxx7031", "ending with 1234", "AVAILABLE LIMIT IS RS. X", single-digit
      // months, and body clock times). Re-read every stored SMS body and fill in
      // what was missed — never overwriting a value that is already set, since an
      // acctKey may have been assigned by hand. Without this pass, card payments
      // already in the ledger would stay attached to no account.
      if (ledgerWhole && !(prefs.getBool(_accountsMigratedV2Key) ?? false)) {
        var changed = false;
        for (var i = 0; i < _transactions.length; i++) {
          final t = _transactions[i];
          if (t.source != TxSource.sms || t.smsText.isEmpty) continue;
          String? key;
          var isCard = false;
          if (t.acctKey == null) {
            final derived = SmsTxnParser.accountKeyOf(t.sender, t.smsText);
            key = derived.$1;
            isCard = derived.$2;
          }
          final bal = t.balanceAfter == null
              ? SmsTxnParser.balanceAfterOf(t.smsText)
              : null;
          // Midnight means no time was ever recorded. Only a body clock time is
          // recoverable — the SMS arrival time was never stored.
          final stamped = (t.date.hour == 0 && t.date.minute == 0)
              ? SmsTxnParser.dateWithBodyTime(t.date, t.smsText)
              : null;
          if (key == null && bal == null && stamped == null) continue;
          _transactions[i] = t.copyWith(
            acctKey: key,
            balanceAfter: bal,
            date: stamped,
          );
          if (key != null) _ensureAccount(key, isCard: isCard);
          changed = true;
        }
        migrationFlags.add(_accountsMigratedV2Key);
        if (changed) {
          migrationTxDirty = true;
          migrationAccountsDirty = true;
        }
      }
      // One-time re-key. Two classes of machine-derived keys went wrong:
      //  * chimera keys — accountKeyOf now skips fragments naming another bank
      //    ("credited to ICICI Bank Account XXX246" inside an Indian Bank alert
      //    used to become "INDBNK:246");
      //  * squash keys — brand senders missing from the bank-code map fell back
      //    to an alphanumeric squash ("Indian Bank" → "INDIANBANK:7316"),
      //    splitting one real account across two tiles.
      // Re-derive the key for every SMS transaction still carrying one of those
      // machine-derived forms. A key matching neither was assigned by hand and
      // is never touched.
      if (ledgerWhole && !(prefs.getBool(_accountsMigratedV3Key) ?? false)) {
        var changed = false;
        for (var i = 0; i < _transactions.length; i++) {
          final t = _transactions[i];
          if (t.source != TxSource.sms ||
              t.smsText.isEmpty ||
              t.acctKey == null) {
            continue;
          }
          final (legacyKey, _) = SmsTxnParser.legacyAccountKeyOf(
            t.sender,
            t.smsText,
          );
          if (legacyKey == null) continue;
          final squashKey =
              '${t.sender.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '')}'
              ':${legacyKey.split(':').last}';
          if (t.acctKey != legacyKey && t.acctKey != squashKey) continue;
          final (key, isCard) = SmsTxnParser.accountKeyOf(t.sender, t.smsText);
          if (key == t.acctKey) continue;
          _transactions[i] = t.copyWith(
            acctKey: key,
            clearAcctKey: key == null,
          );
          if (key != null) _ensureAccount(key, isCard: isCard);
          changed = true;
        }
        migrationFlags.add(_accountsMigratedV3Key);
        if (changed) {
          migrationTxDirty = true;
          migrationAccountsDirty = true;
        }
      }
      // One-time repair: rows hand-assigned to an account used to keep the SMS's
      // "Avl Bal" figure when the row had no derived key at assign time (the
      // "RD account adopts the ICICI balance" bug). Strip the figure from every
      // hand-moved row whose own SMS does not derive a key owned by the account
      // it now resolves to — that figure describes some other account and must
      // not anchor this one.
      if (ledgerWhole && !(prefs.getBool(_accountsMigratedV4Key) ?? false)) {
        var changed = false;
        for (var i = 0; i < _transactions.length; i++) {
          final t = _transactions[i];
          if (t.balanceAfter == null) continue;
          // No SMS text (e.g. restored from a body-less backup) = no
          // evidence either way — never destroy a balance on absence of
          // proof. v2/v3 have the same guard; this pass is the destructive
          // one so it needs it most.
          if (t.smsText.isEmpty) continue;
          final key = t.acctKey;
          if (key == null || !key.startsWith('manual:')) continue;
          final ownerId = _keyIndex[key];
          if (ownerId == null) continue;
          // The keys accounts held then are v1.27's (v5 below adds the new
          // ones), so compare against v1.27's derivation.
          final (derivedKey, _) = SmsTxnParser.accountKeyOfV127(
            t.sender,
            t.smsText,
          );
          final owner = _accounts.firstWhere((a) => a.id == ownerId);
          if (derivedKey != null && owner.keys.contains(derivedKey)) continue;
          _transactions[i] = t.copyWith(clearBalanceAfter: true);
          changed = true;
        }
        migrationFlags.add(_accountsMigratedV4Key);
        if (changed) migrationTxDirty = true;
      }
      // One-time re-derivation after 1.28 widened the SMS patterns ("Acc
      // XX246", long mask tails, BOBCARD, bare masks, RRN/UTR refs) and
      // stopped reading "Indian Overseas Bank" and "South Indian Bank"
      // senders as Indian Bank:
      //  * an unkeyed row gets the key it now derives, and its stated
      //    balance when v1.27 could not read one (a figure v1.27 had and
      //    the row lacks was cleared by an edit, on purpose);
      //  * a key equal to what 1.27 derived was machine-made and follows the
      //    new derivation. A key 1.27 never derived was set by hand and
      //    stays. The old key's account takes the new key, keeping its name,
      //    manual balance and limit, only when that is unambiguous: every
      //    row leaves the old key, and most of them for this one new key.
      //    Otherwise the old key named two real accounts, or is still in
      //    use, and the new key gets an account of its own;
      //  * the stored ref follows the new pattern, so another copy of the
      //    same alert still pairs with it.
      // A keyed row's balance is left alone: it was cleared on purpose when
      // the row moved to another account or day.
      if (ledgerWhole && !(prefs.getBool(_accountsMigratedV5Key) ?? false)) {
        var txChanged = false;
        var accountsChanged = false;
        final moves = <int, (String, String, bool)>{}; // row → old, new, card
        final stillUsed = <String>{};
        final newKeyCounts = <String, Map<String, int>>{};
        final unkeyed = <(String, bool)>[];
        for (var i = 0; i < _transactions.length; i++) {
          final original = _transactions[i];
          final current = original.acctKey;
          if (original.source != TxSource.sms || original.smsText.isEmpty) {
            if (current != null) stillUsed.add(current);
            continue;
          }
          var t = original;
          final body = t.smsText;
          final (key, isCard) = SmsTxnParser.accountKeyOf(t.sender, body);
          final keyV127 = SmsTxnParser.accountKeyOfV127(t.sender, body).$1;
          if (current == null) {
            // Only where 1.27 found nothing: an unkeyed row 1.27 could key
            // was taken off its account by hand.
            if (key != null && keyV127 == null) {
              final hadFigure = SmsTxnParser.balanceAfterOfV127(body) != null;
              t = t.copyWith(
                acctKey: key,
                balanceAfter: t.balanceAfter != null || hadFigure
                    ? null
                    : SmsTxnParser.balanceAfterOf(body),
              );
              // Its account is made after the joins below: made now, it
              // would take the key an old account is about to adopt.
              unkeyed.add((key, isCard));
              stillUsed.add(key);
            }
          } else if (key != current && keyV127 == current) {
            if (key == null) {
              // A chimera 1.27 minted from another bank's fragment.
              t = t.copyWith(clearAcctKey: true);
            } else {
              moves[i] = (current, key, isCard);
              final counts = newKeyCounts[current] ??= {};
              counts[key] = (counts[key] ?? 0) + 1;
            }
          } else {
            stillUsed.add(current);
          }
          final ref = SmsTxnParser.refOf(body);
          if (ref != null && ref != t.externalRef) {
            t = t.copyWith(externalRef: ref);
          }
          if (!identical(t, original)) {
            _transactions[i] = t;
            txChanged = true;
          }
        }
        // Accounts first, so the order of rows can't decide who joins what.
        for (final e in newKeyCounts.entries) {
          if (stillUsed.contains(e.key)) continue;
          final ranked = e.value.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));
          // A tie means two real accounts shared the old key: neither wins.
          if (ranked.length > 1 && ranked[0].value == ranked[1].value) {
            continue;
          }
          if (_joinMachineKey(e.key, ranked.first.key)) accountsChanged = true;
        }
        for (final (key, isCard) in unkeyed) {
          _ensureAccount(key, isCard: isCard);
          accountsChanged = true;
        }
        for (final e in moves.entries) {
          final (_, newKey, isCard) = e.value;
          _ensureAccount(newKey, isCard: isCard);
          _transactions[e.key] = _transactions[e.key].copyWith(acctKey: newKey);
          accountsChanged = true;
          txChanged = true;
        }
        migrationFlags.add(_accountsMigratedV5Key);
        if (txChanged) migrationTxDirty = true;
        if (accountsChanged) migrationAccountsDirty = true;
      }
      // One-time move: the raw SMS body historically lived in `note`; it now has
      // its own field so `note` can hold user text. Runs after v1–v4, which were
      // written against body-in-note data (their reads go through smsText and
      // work either way).
      if (ledgerWhole && !(prefs.getBool(_smsBodyMigratedKey) ?? false)) {
        var changed = false;
        for (var i = 0; i < _transactions.length; i++) {
          final moved = _transactions[i].migrateSmsBodyFromNote();
          if (identical(moved, _transactions[i])) continue;
          _transactions[i] = moved;
          changed = true;
        }
        migrationFlags.add(_smsBodyMigratedKey);
        if (changed) migrationTxDirty = true;
      }
      // Every launch, no done-flag: a restored older backup brings the rows
      // back, and the flags outlive a restore.
      if (ledgerWhole && _moveOldEmiCharges()) migrationTxDirty = true;
      // Accounts first: a ledger that lands without the accounts its new
      // keys need cannot be repaired by a rerun (pass v1 skips keyed rows,
      // v5 takes a held key as in use); accounts without the ledger can.
      final landed =
          !(migrationTxDirty || migrationAccountsDirty) ||
          await _persist(
            tx: migrationTxDirty,
            accounts: migrationAccountsDirty,
            accountsFirst: true,
          );
      for (final flag in migrationFlags) {
        await _flagOnceSaved(prefs, flag, landed, {
          if (migrationTxDirty) 'tx',
          if (migrationAccountsDirty) 'accounts',
        });
      }
    } catch (_) {
      if (!_loadWarnings.contains('setup')) _loadWarnings.add('setup');
    }
    await step(_rebuildKeyIndex);
    final remindersWhole = _loadedWhole('reminders');
    // Category registry is final now: reminders can be validated and any
    // half-pair (a leg deleted by an older build, a hand-edited backup)
    // unlinked.
    await step(() async {
      if (remindersWhole && _sanitizeReminders()) {
        await _persist(reminders: true);
      }
    });
    // Once: payments already imported that paid a reminder 4 to 15 days
    // early, which the narrower window of older builds missed. Forward-only
    // like every mark, so it never reopens an occurrence.
    await step(() async {
      if (!(prefs.getBool(_remindersEarlyRescanKey) ?? false) &&
          ledgerWhole &&
          remindersWhole) {
        final since = DateTime.now().subtract(const Duration(days: 31));
        final rows = [
          for (final t in _transactions)
            if (!t.date.isBefore(since)) t,
        ]..sort((a, b) => a.date.compareTo(b.date));
        if (_markRemindersPaidBy(rows, replay: true)) {
          await _persist(reminders: true);
        }
        // A save that failed leaves the marks in memory only: try again on
        // the next launch.
        if (!_persistFailed) {
          await prefs.setBool(_remindersEarlyRescanKey, true);
        }
      }
    });
    // A pair or split whose other row was left out only looks orphaned.
    await step(() async {
      if (ledgerWhole && _clearOrphanPairs()) await _persist(tx: true);
    });
    // Also final for the split rules: older builds left shares on rows that
    // later became income or transfers. Not when the category registry
    // failed to load: a reset override would make a category the user
    // un-transferred a transfer again, and clear its real splits for good.
    final registryIntact =
        !_loadWarnings.contains('categories') &&
        !_loadWarnings.contains('category styles');
    await step(() async {
      if (ledgerWhole && registryIntact && _sanitizeAllSplits()) {
        await _persist(tx: true);
      }
    });
    // Once: imports waiting in review get a rule's category, a guess or To
    // sort, and those that would now count at once ([_isSureImport]) count,
    // marked new ([_countSurePendingImports]). Not when the ledger, rules,
    // accounts or category registry failed to load, or the ledger or the
    // reminders it marks paid loaded in part: the test would read the
    // wrong data and the flag would make that final.
    await step(() async {
      if (!(prefs.getBool(_importsCountFirstKey) ?? false) &&
          registryIntact &&
          ledgerWhole &&
          remindersWhole &&
          !_loadWarnings.contains('rules') &&
          _loadedWhole('accounts')) {
        final counted = _countSurePendingImports();
        if (counted.rows > 0) {
          await _persist(
            tx: true,
            reminders: counted.reminders,
            accounts: counted.accounts,
          );
        }
        // A save that failed leaves the rows counted in memory only: try
        // again on the next launch.
        if (!_persistFailed) await prefs.setBool(_importsCountFirstKey, true);
      }
    });
    // Once, on the first launch of 1.41.0: Bank accounts that only ever had
    // debit card alerts become debit cards ([_detectDebitCards]). Not when
    // the ledger or the accounts failed to load: the flag would make a
    // reading of the wrong data final.
    await step(() async {
      if (!(prefs.getBool(_debitCardsDetectedKey) ?? false) &&
          ledgerWhole &&
          _loadedWhole('accounts')) {
        if (_detectDebitCards()) await _persist(accounts: true);
        // A save that failed leaves the change in memory only: try again on
        // the next launch.
        if (!_persistFailed) await prefs.setBool(_debitCardsDetectedKey, true);
      }
    });
    await step(() {
      _refundReviewIds
        ..clear()
        ..addAll(prefs.getStringList(_refundSuggestIdsKey) ?? const []);
    });
    await step(() {
      _discardedImports
        ..clear()
        ..addAll(prefs.getStringList(_discardedImportsKey) ?? const []);
    });
    await step(() {
      _atmAutoMove = prefs.getBool(_atmAutoMoveKey) ?? false;
    });
    // Once, on the first launch of 1.42.0: refunds from the last 90 days
    // are linked to their purchase when sure, or offered for review
    // ([_linkPastRefunds]). Not when the ledger, the accounts or the
    // category registry failed to load: the flag would make a reading of
    // the wrong data final.
    await step(() async {
      if (!(prefs.getBool(_refundsLinkedKey) ?? false) &&
          registryIntact &&
          ledgerWhole &&
          _loadedWhole('accounts')) {
        final reviewBefore = _refundReviewIds.length;
        final txLanded = _linkPastRefunds() == 0 || await _persist(tx: true);
        // A review list that did not save is lost with this session: no
        // later write carries it, so the pass runs again on the next
        // launch. Links that did not save are stored by the next ledger
        // write that lands ([_flagOnceSaved]).
        if (_refundReviewIds.length == reviewBefore ||
            await _saveRefundReviewIds()) {
          await _flagOnceSaved(prefs, _refundsLinkedKey, txLanded, {'tx'});
        }
      }
    });
    // Colours of tags no row carries any more: the Undo that could bring
    // such a tag back does not outlive the app session. A saved tag keeps
    // its colour with no payments.
    await step(() async {
      if (_tagColors.isNotEmpty &&
          ledgerWhole &&
          !_loadWarnings.contains('tag names')) {
        final live = {
          for (final t in _transactions)
            for (final tag in t.tags) tagKey(tag),
          for (final t in _savedTags) tagKey(t),
        };
        final before = _tagColors.length;
        _tagColors.removeWhere((k, _) => !live.contains(k));
        if (_tagColors.length != before) await _persist(marks: true);
      }
    });
    // A mark whose merchant has no payment left inside detection's 24-month
    // reach never shows as a subscription, so it could not be removed. The
    // prune uses the key the Subscription switch saves ([subscriptionKeyOf]),
    // so a savings mark on a transfer survives.
    await step(() async {
      if (_subscriptionPins.isNotEmpty && ledgerWhole) {
        final now = DateTime.now();
        final reach = DateTime(now.year - 2, now.month, now.day);
        final seen = <String>{};
        for (final t in _transactions) {
          if (t.pending || t.date.isBefore(reach)) continue;
          final key = subscriptionKeyOf(t);
          if (key != null && _subscriptionPins.containsKey(key)) seen.add(key);
        }
        final before = _subscriptionPins.length;
        _subscriptionPins.removeWhere((k, _) => !seen.contains(k));
        if (_subscriptionPins.length != before) await _persist(marks: true);
      }
    });
    // A payment mark only matters until the payment's next date passes it.
    await step(() async {
      if (_patternPaid.isNotEmpty) {
        final cutoff = DateTime.now().subtract(const Duration(days: 70));
        final before = _patternPaid.length;
        _patternPaid.removeWhere(
          (_, v) => DateTime.tryParse(v)?.isBefore(cutoff) ?? true,
        );
        if (_patternPaid.length != before) await _persist(marks: true);
      }
    });
    // Card bills paid by a transfer the app saw: their cycle is paid, not
    // overdue. Not when the ledger or the accounts failed to load.
    await step(() async {
      if (ledgerWhole && _loadedWhole('accounts') && _markCardCyclesPaid()) {
        await _persist(accounts: true);
      }
    });
    _loaded = true;
    notifyListeners();
    // A launch after the move that read ledger.json and every row whole
    // no longer needs the copy the move kept of the old preferences string,
    // unless the copy holds a row that does not decode: then it may be the
    // only place that row is kept. After the listeners hear the load ended:
    // the check parses the copy and decodes each row, once.
    if (_loadWarnings.isEmpty) {
      await _ledger.removeMoveCopy(
        (text) => _decodeEach(jsonDecode(text), Tx.fromJson).$2 == 0,
      );
    }
  }

  // --- Persistence ----------------------------------------------------------

  /// When true (the default), the transaction blob — the one collection that
  /// grows unbounded, ~4 MB of JSON at 10k SMS rows — is encoded/decoded via
  /// [compute] so per-mutation writes and the initial [load] don't freeze the
  /// UI. Small payloads stay on the main isolate where spawning would cost
  /// more than it saves — which also keeps plain test fixtures on the
  /// synchronous path. `testWidgets` files whose fake clock can't complete
  /// real-isolate futures should set this to false in their setUp. (On web
  /// [compute] already runs inline, so this changes nothing there.)
  static bool useIsolateCodec = true;

  /// Payloads below this many characters aren't worth an isolate round-trip.
  static const _kIsolateCodecMinChars = 200000;

  /// The ledger encode each save awaits; a test holds it to decide when a
  /// save's encode finishes.
  @visibleForTesting
  static Future<String> Function(List<Map<String, dynamic>> maps)
  txBlobEncoder = _encodeTxBlob;

  static Future<String> _encodeTxBlob(List<Map<String, dynamic>> maps) async {
    // Rough size probe without encoding: ~120–300 chars per SMS row. Cheaper
    // than encoding twice; only the order of magnitude matters here.
    if (!useIsolateCodec || maps.length < 800) return jsonEncode(maps);
    return compute(jsonEncode, maps, debugLabel: 'encodeTxBlob');
  }

  static Future<List<dynamic>> _decodeTxBlob(String raw) async {
    if (!useIsolateCodec || raw.length < _kIsolateCodecMinChars) {
      return jsonDecode(raw) as List;
    }
    return await compute(jsonDecode, raw, debugLabel: 'decodeTxBlob') as List;
  }

  /// Where the ledger's files are kept: the app's folder on a phone. Tests
  /// set an in-memory set of files (test/flutter_test_config.dart), and
  /// change it to fail or stop file operations one at a time.
  static LedgerFilesSource ledgerFiles = DiskLedgerFiles.app;

  /// The transactions ledger's store (lib/services/ledger_store.dart). It
  /// reads [ledgerFiles] on each use, so a test's change applies at once.
  late final LedgerStore _ledger = LedgerStore((prefs) => ledgerFiles(prefs));

  /// Monotonic sequence for transaction-blob writes; see the ordering guard
  /// in _persistOrThrow.
  int _txWriteSeq = 0;
  int _txWriteDispatched = 0;

  /// The last transaction write whose rows were taken before Delete all
  /// data emptied memory ([clearAll]). Such a write saves nothing to the
  /// ledger: its rows were deleted on purpose.
  int _txVoidThrough = 0;

  /// The newest dispatched transaction write. A skipped older write waits
  /// for it, so "persisted" on return means on disk: an import acks its
  /// notification buffer right after.
  Future<bool>? _txWriteInFlight;

  /// True after a storage write failed — the UI shows a persistent banner,
  /// because the alternative is an optimistic screen whose edits silently
  /// evaporate on the next launch. Cleared by the first successful write
  /// (any mutation, or [retryPersist]).
  bool _persistFailed = false;
  bool get persistFailed => _persistFailed;

  /// Done-flags of [load]'s one-time passes whose save did not land, each
  /// with the collections still to land and the count of
  /// [_persistOrThrow] calls begun when it was recorded. A later write
  /// begun after that carries the pass's result: once every one of those
  /// collections has landed, the flag is stored ([_settleOwedFlags]).
  /// Closed before then, the flag stays unset and the pass runs again on
  /// the next launch, as after a crash in the middle of [load].
  final Map<String, ({Set<String> waiting, int after})> _owedFlags = {};

  /// How many [_persistOrThrow] calls have begun.
  int _writesBegun = 0;

  /// Stores the done-[flag] of a [load] pass: now when [landed] (its save
  /// landed, or it had nothing to save), else once later writes of
  /// [collections] have landed.
  Future<void> _flagOnceSaved(
    SharedPreferences prefs,
    String flag,
    bool landed,
    Set<String> collections,
  ) async {
    if (landed) {
      await prefs.setBool(flag, true);
    } else {
      _owedFlags[flag] = (waiting: {...collections}, after: _writesBegun);
    }
  }

  /// A write that began as call [begun] landed [wrote]: the owed flags it
  /// completes are stored. A failed flag write is not retried; that pass
  /// runs again on the next launch.
  Future<void> _settleOwedFlags(
    SharedPreferences prefs,
    int begun,
    Set<String> wrote,
  ) async {
    final done = <String>[];
    for (final MapEntry(key: flag, value: owed) in _owedFlags.entries) {
      if (begun <= owed.after) continue;
      owed.waiting.removeAll(wrote);
      if (owed.waiting.isEmpty) done.add(flag);
    }
    done.forEach(_owedFlags.remove);
    for (final flag in done) {
      try {
        await prefs.setBool(flag, true);
      } catch (_) {}
    }
  }

  /// Rewrites every collection; the banner's Retry action.
  Future<void> retryPersist() => _persist(
    tx: true,
    rules: true,
    accounts: true,
    importRules: true,
    categories: true,
    overrides: true,
    groups: true,
    budgets: true,
    aliases: true,
    reminders: true,
    marks: true,
    discards: true,
  );

  /// Writes only the collections the caller says it changed.
  ///
  /// Every mutation used to rewrite all five blobs, so renaming an account
  /// re-encoded the entire transaction ledger — by far the largest of them.
  ///
  /// The write is immediate rather than debounced, deliberately: callers await
  /// this and then construct a second provider and [load], so the durability
  /// has to hold on return. (A timer-coalesced version deadlocks under
  /// `testWidgets`, whose fake clock never advances while a test awaits.)
  ///
  /// Never throws: callers mutate-then-persist optimistically and many don't
  /// await, so an error here surfaces via [persistFailed] instead of
  /// vanishing (or worse, aborting a caller halfway through a batch).
  /// Answers whether this call's write landed: false when it failed, and
  /// when it was left to the end of an open [_batch].
  Future<bool> _persist({
    bool tx = false,
    bool rules = false,
    bool accounts = false,
    bool importRules = false,
    bool categories = false,
    bool overrides = false,
    bool groups = false,
    bool budgets = false,
    bool aliases = false,
    bool reminders = false,
    bool marks = false,
    bool discards = false,
    bool accountsFirst = false,
  }) async {
    // Inside a [_batch], the save waits for the action's end and covers
    // every collection the action's mutations asked for.
    final batch = _openBatch;
    if (batch != null) {
      batch.saves = true;
      batch.accountsFirst |= accountsFirst;
      batch.tx |= tx;
      batch.rules |= rules;
      batch.accounts |= accounts;
      batch.importRules |= importRules;
      batch.categories |= categories;
      batch.overrides |= overrides;
      batch.groups |= groups;
      batch.budgets |= budgets;
      batch.aliases |= aliases;
      batch.reminders |= reminders;
      batch.marks |= marks;
      batch.discards |= discards;
      return false;
    }
    try {
      final ledgerSaved = await _persistOrThrow(
        tx: tx,
        rules: rules,
        accounts: accounts,
        importRules: importRules,
        categories: categories,
        overrides: overrides,
        groups: groups,
        budgets: budgets,
        aliases: aliases,
        reminders: reminders,
        marks: marks,
        discards: discards,
        accountsFirst: accountsFirst,
      );
      // A voided ledger write says nothing about whether Delete all data's
      // own saves landed, so it leaves the banner as it is.
      if (_persistFailed && ledgerSaved) {
        _persistFailed = false;
        notifyListeners();
      }
      return true;
    } catch (_) {
      if (!_persistFailed) {
        _persistFailed = true;
        notifyListeners();
      }
      return false;
    }
  }

  /// Answers false only when the ledger write was voided ([_txVoidThrough]).
  Future<bool> _persistOrThrow({
    bool tx = false,
    bool rules = false,
    bool accounts = false,
    bool importRules = false,
    bool categories = false,
    bool overrides = false,
    bool groups = false,
    bool budgets = false,
    bool aliases = false,
    bool reminders = false,
    bool marks = false,
    bool discards = false,
    // A hand assignment gives an account the key a row then points to
    // ([_assignInPlace]). Written ledger first, an app killed between the
    // two writes leaves the row on a key no account holds, silently
    // unassigned; accounts first, it leaves at worst a key no row uses yet.
    // Deletes keep the ledger first: there the row going matters more than
    // the key it leaves behind.
    bool accountsFirst = false,
  }) async {
    final begun = ++_writesBegun;
    // While a load pass's flag waits on the accounts, the ledger it
    // re-keyed must not land without them: any ledger write takes the
    // accounts along, first, whatever the caller asked.
    if (tx && _owedFlags.values.any((o) => o.waiting.contains('accounts'))) {
      accounts = true;
      accountsFirst = true;
    }
    final prefs = await SharedPreferences.getInstance();
    // The plugin reports a write it could not make (Android's commit()
    // returning false) as false, not as an exception, so it is turned into
    // one here for [_persist] to see.
    Future<void> saved(Future<bool> write) async {
      if (!await write) throw StateError('A storage write failed');
    }

    // The entries load set aside go back as they were read.
    Future<void> writeAccounts() => saved(
      prefs.setString(
        _accountsKey,
        jsonEncode([
          for (final a in _accounts) a.toJson(),
          ..._setAsideAccounts,
        ]),
      ),
    );
    if (accounts && accountsFirst) await writeAccounts();
    var txVoided = false;
    if (tx) {
      // Ordering guard: two rapid mutations both persist, and with the
      // isolate codec the OLDER encode can finish LAST — writing it would
      // roll the newer mutation back on the next launch. Each write takes a
      // sequence number at snapshot time and is skipped if a newer write
      // has already been dispatched (dispatch marks the sequence before
      // awaiting, so a stale job can never slip in between).
      final seq = ++_txWriteSeq;
      final blob = await txBlobEncoder(
        _transactions.map((t) => t.toJson()).toList(),
      );
      // From here to the store's save call there is no await: the store
      // takes the save's place in its queue at the call, so a write that
      // passed this check lands before a Delete all data begun after it.
      if (seq <= _txVoidThrough) {
        // Rows taken before Delete all data emptied memory: deleted on
        // purpose, and the delete saves the ledger itself.
        txVoided = true;
      } else if (seq > _txWriteDispatched) {
        _txWriteDispatched = seq;
        // The store answers false or throws when the save did not land.
        final write = _ledger.save(prefs, blob);
        _txWriteInFlight = write;
        await saved(write);
      } else {
        // A newer write carries these rows too; return once it has landed,
        // and fail as it fails.
        await saved(_txWriteInFlight!);
      }
    }
    if (rules) {
      await saved(
        prefs.setString(
          _rulesKey,
          jsonEncode(_rules.map((r) => r.toJson()).toList()),
        ),
      );
    }
    if (accounts && !accountsFirst) await writeAccounts();
    if (importRules) {
      await saved(
        prefs.setString(
          _importRulesKey,
          jsonEncode(_importRules.map((r) => r.toJson()).toList()),
        ),
      );
    }
    if (categories) {
      await saved(
        prefs.setString(
          _customCategoriesKey,
          jsonEncode(customCategories.map((c) => c.toJson()).toList()),
        ),
      );
    }
    if (overrides) {
      await saved(
        prefs.setString(
          _builtinOverridesKey,
          jsonEncode(builtinOverrides.values.map((c) => c.toJson()).toList()),
        ),
      );
    }
    if (groups) {
      await saved(
        prefs.setString(
          _groupsKey,
          jsonEncode({
            'groups': _groups.map((g) => g.toJson()).toList(),
            'assignments': _groupAssignments,
          }),
        ),
      );
    }
    if (budgets) {
      await saved(
        prefs.setString(
          _budgetsKey,
          jsonEncode(_budgets.map((b) => b.toJson()).toList()),
        ),
      );
    }
    if (aliases) {
      await saved(
        prefs.setString(_merchantAliasesKey, jsonEncode(_merchantAliases)),
      );
    }
    if (reminders) {
      await saved(
        prefs.setString(
          _remindersKey,
          jsonEncode(_reminders.map((r) => r.toJson()).toList()),
        ),
      );
    }
    // One flag, several keys: a collection that failed to load stays as
    // stored (it loaded empty), so a change to another cannot overwrite it.
    if (marks && !_loadWarnings.contains('tag colours')) {
      await saved(prefs.setString(_tagColorsKey, jsonEncode(_tagColors)));
    }
    if (marks && !_loadWarnings.contains('tag names')) {
      await saved(prefs.setString(_tagNamesKey, jsonEncode(_savedTags)));
    }
    if (marks && !_loadWarnings.contains('saved filters')) {
      await saved(
        prefs.setString(
          _savedFiltersKey,
          jsonEncode(_savedFilters.map((f) => f.toJson()).toList()),
        ),
      );
    }
    if (marks && !_loadWarnings.contains('favourites')) {
      await saved(
        prefs.setString(
          _favouritesKey,
          jsonEncode(_favourites.map((f) => f.toJson()).toList()),
        ),
      );
    }
    if (marks && !_loadWarnings.contains('subscription marks')) {
      await saved(
        prefs.setString(
          _subscriptionPinsKey,
          jsonEncode({
            for (final e in _subscriptionPins.entries) e.key: e.value.name,
          }),
        ),
      );
    }
    if (marks && !_loadWarnings.contains('payment marks')) {
      await saved(prefs.setString(_patternPaidKey, jsonEncode(_patternPaid)));
    }
    if (discards) {
      await saved(
        prefs.setStringList(_discardedImportsKey, _discardedImports.toList()),
      );
    }
    // Every collection asked for has landed. The marks are left out: they
    // skip keys that failed to load, and no load pass waits on them.
    if (_owedFlags.isNotEmpty) {
      await _settleOwedFlags(prefs, begun, {
        if (tx && !txVoided) 'tx',
        if (rules) 'rules',
        if (accounts) 'accounts',
        if (importRules) 'importRules',
        if (categories) 'categories',
        if (overrides) 'overrides',
        if (groups) 'groups',
        if (budgets) 'budgets',
        if (aliases) 'aliases',
        if (reminders) 'reminders',
        if (discards) 'discards',
      });
    }
    return !txVoided;
  }

  /// Tolerant decode for payment marks: only `yyyy-MM-dd` dates are kept.
  static Map<String, String> _decodePatternPaid(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final e in raw.entries)
        if (e.key is String &&
            e.value is String &&
            DateTime.tryParse(e.value as String) != null)
          e.key as String: e.value as String,
    };
  }

  /// Tolerant decode for tag colours: non-int values are dropped.
  static Map<String, int> _decodeTagColors(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final e in raw.entries)
        if (e.key is String && (e.key as String).isNotEmpty && e.value is int)
          e.key as String: e.value as int,
    };
  }

  /// Tolerant decode for saved tags: strings only, each normalised as a
  /// tag, duplicates by [tagKey] dropped (the first spelling wins).
  static List<String> _decodeTagNames(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final s in raw) {
      if (s is! String) continue;
      final tag = normalizeTags([s]).firstOrNull;
      if (tag != null && seen.add(tagKey(tag))) out.add(tag);
    }
    return out;
  }

  /// Tolerant decode for saved filters and favourites: an entry [read] hands
  /// back null for (no id or name) is skipped, and so is a second entry with
  /// an id already seen.
  static List<T> _decodeById<T>(
    Object? raw,
    T? Function(Object? entry) read,
    String Function(T item) idOf,
  ) {
    if (raw is! List) return const [];
    final seen = <String>{};
    return [
      for (final e in raw)
        if (read(e) case final item? when seen.add(idOf(item))) item,
    ];
  }

  static List<SavedFilter> _decodeSavedFilters(Object? raw) =>
      _decodeById(raw, SavedFilter.fromJson, (f) => f.id);

  static List<Favourite> _decodeFavourites(Object? raw) =>
      _decodeById(raw, Favourite.fromJson, (f) => f.id);

  /// Tolerant decode for subscription marks: unknown cycles are dropped.
  static Map<String, SubscriptionCycle> _decodePins(Object? raw) {
    if (raw is! Map) return const {};
    final cycles = SubscriptionCycle.values.asNameMap();
    return {
      for (final e in raw.entries)
        if (e.key is String && cycles[e.value] != null)
          e.key as String: cycles[e.value]!,
    };
  }

  /// Tolerant decode for the alias map: non-string entries and blank names
  /// are dropped rather than failing the whole collection.
  static Map<String, String> _decodeAliases(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final e in raw.entries)
        if (e.key is String &&
            (e.key as String).isNotEmpty &&
            e.value is String &&
            (e.value as String).trim().isNotEmpty)
          e.key as String: (e.value as String).trim(),
    };
  }

  // Monotonic counter: the timestamp alone collides when two ids are minted
  // inside one clock tick (Windows granularity is ~1ms), and the transaction
  // count doesn't move between e.g. two rule creations — a shared id then
  // makes deleteRule silently remove both.
  int _idSeq = 0;
  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_transactions.length}'
      '_${_idSeq++}';

  // Monotonic counter so accounts created in the same microsecond (e.g. during
  // a batch import or backfill) never collide on id.
  int _acctSeq = 0;
  String _newAccountId() =>
      'acct_${DateTime.now().microsecondsSinceEpoch}_${_acctSeq++}';

  /// Adds a manual transaction and returns its new id (so callers can assign
  /// it to an account).
  Future<String> addTransaction({
    required TxType type,
    required String categoryId,
    required double amount,
    required String note,
    required DateTime date,
    String sender = '',
    double? myShare,
    List<String> tags = const [],
    List<SplitShare> people = const [],
    String? repaidBy,
    SplitShare? owedTo,
    DateTime? countIn,
    bool walletCounted = false,
    String payee = '',
    bool cashbackOff = false,
    String? rewardGroup,
    DateTime? rewardPickedAt,
  }) async {
    final id = _newId();
    _transactions.add(
      _sanitizeSplit(
        Tx(
          id: id,
          type: type,
          categoryId: categoryId,
          amount: amount,
          note: note,
          date: date,
          sender: sender,
          myShare: myShare,
          tags: normalizeTags(tags),
          people: people,
          repaidBy: repaidBy,
          owedTo: owedTo,
          countIn: Tx.normalizeCountIn(countIn, date),
          walletCounted: walletCounted,
          payee: normalizePayee(payee),
          cashbackOff: cashbackOff,
          rewardGroup: rewardGroup,
          rewardPickedAt: rewardGroup == null ? null : rewardPickedAt,
        ),
      ),
    );
    // A cash payment typed in for a reminder pays it too.
    final paid = _markRemindersPaidBy([_transactions.last]);
    final cards = _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: paid, accounts: cards);
    return id;
  }

  Future<void> updateTransaction(Tx updated) async {
    // Whatever happens below, [takeReleased] hands out this call's rows.
    _released.clear();
    final i = _transactions.indexWhere((t) => t.id == updated.id);
    if (i == -1) return;
    final old = _transactions[i];
    // A repayment corrected downwards loses what was let go of it first:
    // that part was never needed for a debt.
    if (updated.letGo > 0 && updated.owedTo == old.owedTo) {
      final kept = _paise(old.letGo - math.max(0, old.amount - updated.amount));
      updated = updated.copyWith(
        owedTo: updated.owedTo!.copyWith(amount: kept),
        clearOwedTo: kept <= 0,
      );
    }
    final clean = _sanitizeSplit(updated);
    // A hand-picked category is a correction rules must never undo. So is a
    // person named on a loan or pay back a rule filed: a rule moving it on
    // would drop them, and the debt with them.
    final categoryChanged =
        old.categoryId != updated.categoryId ||
        (old.person == null &&
            clean.person != null &&
            clean.categoryId != kRepaidToMeCategoryId);
    // A stated "Avl Bal" is the truth at the moment its SMS arrived; moving
    // the row to another DAY makes the anchor lie about when that truth
    // held — a salary re-dated to the 1st of next month otherwise anchors
    // the balance in the future, swallowing every spend dated before it and
    // out-ranking "Set balance…". Same-day time fixes (e.g. correcting the
    // midnight "time unknown" sentinel) keep it. Same invariant as
    // _assignInPlace, which clears the figure when a row changes accounts.
    final dayChanged =
        old.date.year != updated.date.year ||
        old.date.month != updated.date.month ||
        old.date.day != updated.date.day;
    _transactions[i] = clean.copyWith(
      userCategorized: categoryChanged ? true : null,
      categoryGuessed: categoryChanged ? false : null,
      clearBalanceAfter: dayChanged && updated.balanceAfter != null,
    );
    // A pair whose leg left the transfer categories is no longer a transfer.
    if (updated.pairId != null) _clearOrphanPairs();
    // Confirming an import (Save and confirm) lets it pay a reminder, and
    // lets the imports that waited only for it count ([takeReleased]); a
    // row put back in review takes its payment back.
    var reminders = false;
    if (old.pending && !updated.pending) {
      reminders = _markRemindersPaidBy([_transactions[i]]);
      reminders = _countNowSure() || reminders;
    } else if (!old.pending && updated.pending) {
      reminders = _unmarkRemindersPaidBy([updated.id]);
    }
    final cards = _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: cards);
  }

  /// Removes one row. When it was one leg of a transfer pair, the other leg
  /// is unlinked and its PRE-unlink copy returned, so an Undo can put both
  /// the row and the link back via [restoreEditedTransactions]. Null for
  /// unpaired rows (and unknown ids).
  ///
  /// A split part takes its whole payment with it ([deleteTransactions])
  /// and returns null: the caller deletes and restores the parts itself
  /// ([splitPartsOf], [restoreTransactions]).
  Future<Tx?> deleteTransaction(String id) async {
    final i = _transactions.indexWhere((t) => t.id == id);
    if (i == -1) return null;
    final victim = _transactions[i];
    final sid = victim.splitId;
    if (sid != null && _rowsOfSplit(sid).length > 1) {
      await deleteTransactions([id]);
      return null;
    }
    Tx? partner;
    if (victim.pairId != null) {
      final pi = _transactions.indexWhere(
        (t) => t.id != id && t.pairId == victim.pairId,
      );
      if (pi != -1) {
        partner = _transactions[pi];
        _transactions[pi] = partner.copyWith(clearPairId: true);
      }
    }
    _taken[id] = _Taken(i, partner?.id);
    _transactions.removeAt(i);
    // An Add sheet Undo, or a discarded import: its reminder payment goes.
    final reminders = _unmarkRemindersPaidBy([id]);
    // A deleted import stays gone on a rescan.
    final discards = _rememberDiscarded([victim]);
    final accounts = _dropManualKeys([victim]);
    notifyListeners();
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
    );
    return partner;
  }

  /// The account each hand-assigned row deleted in this session sat on, by
  /// row id, so an Undo puts its key back ([_restoreManualKeys]). An Undo
  /// does not outlive the session, so neither does this.
  final Map<String, String> _manualKeyOwners = {};

  /// Takes each of [rows]' hand-assignment key (`manual:<row id>`, see
  /// [_assignInPlace]) off the account holding it: the row is gone, and a
  /// key left behind would stay in that account's key set for good.
  /// Returns whether an account changed; the caller notifies and persists.
  bool _dropManualKeys(Iterable<Tx> rows) {
    var changed = false;
    for (final t in rows) {
      final key = t.acctKey;
      if (key == null || key != 'manual:${t.id}') continue;
      final ai = _accounts.indexWhere((a) => a.keys.contains(key));
      if (ai == -1) continue;
      _manualKeyOwners[t.id] = _accounts[ai].id;
      _accounts[ai] = _accounts[ai].copyWith(
        keys: {..._accounts[ai].keys}..remove(key),
      );
      _keyIndex.remove(key);
      changed = true;
    }
    return changed;
  }

  /// The undo half of [_dropManualKeys]: each of [rows]' hand-assignment key
  /// goes back on the account it was taken from, while that account exists
  /// and no other account holds the key. Returns whether an account
  /// changed; the caller notifies and persists.
  bool _restoreManualKeys(Iterable<Tx> rows) {
    var changed = false;
    for (final t in rows) {
      final key = t.acctKey;
      final owner = _manualKeyOwners.remove(t.id);
      if (key == null || owner == null || _keyIndex.containsKey(key)) {
        continue;
      }
      final ai = _accounts.indexWhere((a) => a.id == owner);
      if (ai == -1) continue;
      _accounts[ai] = _accounts[ai].copyWith(
        keys: {..._accounts[ai].keys, key},
      );
      _keyIndex[key] = owner;
      changed = true;
    }
    return changed;
  }

  /// What each row deleted in this session took with it, by row id, for its
  /// Undo ([_seat], [_linkAgain], [_forgetDiscarded]). An Undo does not
  /// outlive the session, so neither does this.
  final Map<String, _Taken> _taken = {};

  /// Removes the rows whose id is in [gone], keeping what their Undo needs
  /// ([_taken]), and unlinks the legs that stay behind.
  void _takeOut(Set<String> gone) {
    final staying = <String, String>{
      for (final t in _transactions)
        if (t.pairId != null && !gone.contains(t.id)) t.pairId!: t.id,
    };
    for (final (i, t) in _transactions.indexed) {
      if (gone.contains(t.id)) _taken[t.id] = _Taken(i, staying[t.pairId]);
    }
    _transactions.removeWhere((t) => gone.contains(t.id));
    _clearOrphanPairs();
  }

  /// Moves the rows an Undo added at the end of the ledger, from [start] on,
  /// to where their delete took them from. One with no record stays last,
  /// and so does a row added since.
  void _seat(int start) {
    final back = _transactions.sublist(start);
    final seated = [
      for (final t in back)
        if (_taken[t.id] case final taken?) (taken.place, t),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (seated.isEmpty) return;
    final rows = <Tx>[];
    var k = 0;
    for (final t in _transactions.take(start)) {
      while (k < seated.length && seated[k].$1 <= rows.length) {
        rows.add(seated[k++].$2);
      }
      rows.add(t);
    }
    rows
      ..addAll([for (final (_, t) in seated.skip(k)) t])
      ..addAll([
        for (final t in back)
          if (!_taken.containsKey(t.id)) t,
      ]);
    _transactions.setAll(0, rows);
  }

  /// Links each of [back], rows an Undo brought back, with the other leg its
  /// delete left behind, while that leg could still be paired with it
  /// ([pairTransactions]). A link that no longer describes a transfer goes
  /// again in [_clearOrphanPairs].
  void _linkAgain(List<Tx> back) {
    for (final t in back) {
      final partner = _taken[t.id]?.partner;
      if (t.pairId == null || partner == null) continue;
      final i = _transactions.indexWhere((x) => x.id == partner);
      if (i == -1) continue;
      final other = _transactions[i];
      if (other.pairId != null ||
          other.splitId != null ||
          other.isFriendPaid ||
          accountForKey(other.acctKey)?.isWallet == true) {
        continue;
      }
      _transactions[i] = other.copyWith(pairId: t.pairId);
    }
  }

  /// Bulk delete for the selection bar: removes every row whose id is in
  /// [ids] and returns the removed rows so the caller can offer Undo (via
  /// [restoreTransactions]). One notify + persist for the whole batch.
  /// Surviving halves of pairs are unlinked; the Undo links them again. A
  /// split part takes every part of its payment with it.
  Future<List<Tx>> deleteTransactions(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final splits = {
      for (final t in _transactions)
        if (t.splitId != null && wanted.contains(t.id)) t.splitId!,
    };
    final removed = [
      for (final t in _transactions)
        if (wanted.contains(t.id) || splits.contains(t.splitId)) t,
    ];
    if (removed.isEmpty) return removed;
    final gone = {for (final t in removed) t.id};
    _takeOut(gone);
    final reminders = _unmarkRemindersPaidBy(gone);
    final discards = _rememberDiscarded(_atSplitTotals(removed, removed));
    final accounts = _dropManualKeys(removed);
    notifyListeners();
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
    );
    return removed;
  }

  // --- Category splits ------------------------------------------------------

  Map<String, List<Tx>> get _splitGroups => _d.splitGroups ??= () {
    final groups = <String, List<Tx>>{};
    for (final t in _transactions) {
      final sid = t.splitId;
      if (sid != null) (groups[sid] ??= []).add(t);
    }
    for (final rows in groups.values) {
      rows.sort(compareSplitParts);
    }
    // [splitPartsOf] hands the groups out.
    return groups..updateAll((_, rows) => UnmodifiableListView(rows));
  }();

  /// Every row of [t]'s split payment in [compareSplitParts] order, the
  /// anchor (the row that holds the alert) first; just [t] when it is not
  /// split.
  List<Tx> splitPartsOf(Tx t) {
    final sid = t.splitId;
    if (sid == null) return [t];
    return _splitGroups[sid] ?? [t];
  }

  /// The row of [t]'s split payment that holds the alert, or [t] itself.
  Tx splitAnchorOf(Tx t) => splitPartsOf(t).first;

  /// Whether [t] is a split part other than the anchor.
  bool isSplitPart(Tx t) => t.splitId != null && splitAnchorOf(t).id != t.id;

  /// The whole payment [t] belongs to: its parts summed, or its own amount.
  double splitTotalOf(Tx t) {
    if (t.splitId == null) return t.amount;
    return _paise(splitPartsOf(t).fold(0.0, (s, p) => s + p.amount));
  }

  /// [sid]'s rows read from the ledger itself, in [splitPartsOf] order.
  /// Code that changes rows reads this: [splitPartsOf] is cached until the
  /// next notify.
  List<Tx> _rowsOfSplit(String sid) => [
    for (final t in _transactions)
      if (t.splitId == sid) t,
  ]..sort(compareSplitParts);

  /// Every split payment's anchor and total, read from the ledger itself
  /// like [_rowsOfSplit].
  Map<String, ({Tx anchor, double total})> _splitAnchorsAndTotals() {
    final out = <String, ({Tx anchor, double total})>{};
    for (final t in _transactions) {
      final sid = t.splitId;
      if (sid == null) continue;
      final s = out[sid];
      out[sid] = s == null
          ? (anchor: t, total: t.amount)
          : (
              anchor: compareSplitParts(t, s.anchor) < 0 ? t : s.anchor,
              total: _paise(s.total + t.amount),
            );
    }
    return out;
  }

  /// [rows] as their alerts reported them: an imported row of a split
  /// payment at the payment's total, summed over [pool]. The alert named
  /// the whole payment, and its discard keys ([_discardKeysOf]) may hold
  /// the amount.
  static List<Tx> _atSplitTotals(Iterable<Tx> rows, Iterable<Tx> pool) {
    final totals = <String, double>{};
    for (final t in pool) {
      final sid = t.splitId;
      if (sid != null) totals[sid] = (totals[sid] ?? 0) + t.amount;
    }
    if (totals.isEmpty) return rows.toList();
    return [
      for (final t in rows)
        if (t.splitId != null && t.source == TxSource.sms)
          t.copyWith(amount: _paise(totals[t.splitId] ?? t.amount))
        else
          t,
    ];
  }

  /// Whether [t] can be split by category ([splitTransaction]): confirmed
  /// money out or money in, not a transfer leg, not a refund or refunded,
  /// with no group split share, and not money lent, borrowed or paid back,
  /// a friend's repayment or a refund-worded credit. A row already split is
  /// judged by its whole payment: a re-split may drop a part, and a part's
  /// group split would go with it.
  bool canSplit(Tx t) {
    if (t.splitId != null) {
      return splitPartsOf(t).every(
        (p) =>
            !p.pending &&
            p.pairId == null &&
            p.myShare == null &&
            refundedFor(p) == 0,
      );
    }
    return !t.pending &&
        t.pairId == null &&
        t.myShare == null &&
        t.refundOf == null &&
        refundedFor(t) == 0 &&
        // A debt or its repayment is the whole payment, and so is a refund.
        t.person == null &&
        !(t.type == TxType.income && isRefundWorded(t.smsText));
  }

  /// Divides payment or credit [id] into rows of several categories of its
  /// direction that share one [Tx.splitId]. The first of [parts] goes to the row holding
  /// the alert (the anchor), which keeps its id, text, reference and
  /// balance; the rest become plain rows on its account, date and counted
  /// month. On a payment already split, [parts] replace its parts: the
  /// existing rows are reused in order, then added or removed.
  ///
  /// Throws [ArgumentError] unless the row can split ([canSplit]), there
  /// are at least 2 parts, each above 0 in a category of the row's
  /// direction ([isSplitPartCategory]), and they add up to the payment to
  /// the paisa.
  Future<SplitChange> splitTransaction(
    String id,
    List<({String categoryId, double amount})> parts,
  ) async {
    final i = _transactions.indexWhere((t) => t.id == id);
    if (i == -1) throw ArgumentError.value(id, 'id', 'No such row');
    final row = _transactions[i];
    if (!canSplit(row)) throw ArgumentError.value(id, 'id', 'Cannot split');
    if (parts.length < 2) {
      throw ArgumentError.value(parts.length, 'parts', 'Needs 2 parts');
    }
    final sid = row.splitId;
    final group = sid == null ? [row] : _rowsOfSplit(sid);
    var sum = 0;
    for (final p in parts) {
      if (!p.amount.isFinite || p.amount <= 0) {
        throw ArgumentError.value(p.amount, 'parts', 'Must be above 0');
      }
      final cat = categoryById(p.categoryId);
      if (cat.id != p.categoryId || !isSplitPartCategory(cat, row.type)) {
        throw ArgumentError.value(
          p.categoryId,
          'parts',
          row.type == TxType.income ? 'Not money in' : 'Not money out',
        );
      }
      sum += _inPaise(p.amount);
    }
    final total = group.fold(0, (s, t) => s + _inPaise(t.amount));
    if (sum != total) {
      throw ArgumentError.value(
        sum / 100,
        'parts',
        'Must add up to the payment',
      );
    }
    final anchor = group.first;
    final splitId = sid ?? 'split_${_newId()}';
    final payee = normalizePayee(merchantLabelOrNull(anchor) ?? '');
    Tx asPart(Tx t, ({String categoryId, double amount}) p) => _sanitizeSplit(
      t.copyWith(
        categoryId: p.categoryId,
        amount: p.amount,
        splitId: splitId,
        userCategorized: true,
        categoryGuessed: false,
      ),
    );
    final afterIds = <String>[];
    for (var k = 0; k < parts.length; k++) {
      if (k < group.length) {
        final j = _transactions.indexWhere((t) => t.id == group[k].id);
        _transactions[j] = asPart(group[k], parts[k]);
        afterIds.add(group[k].id);
        continue;
      }
      final part = Tx(
        // Led by the anchor's id, so [compareSplitParts] puts the anchor
        // first and the parts in the order they were added, whatever the
        // anchor's own id looks like.
        id: '${anchor.id}.${_newId()}',
        type: anchor.type,
        categoryId: parts[k].categoryId,
        amount: parts[k].amount,
        note: '',
        date: anchor.date,
        payee: payee,
        acctKey: anchor.acctKey,
        countIn: anchor.countIn,
        walletCounted: anchor.walletCounted,
        tags: anchor.tags,
        // A card EMI's charges stay its charges when split.
        emiPlanId: anchor.emiPlanId,
      );
      _transactions.add(asPart(part, parts[k]));
      afterIds.add(part.id);
    }
    final droppedRows = group.skip(parts.length).toList();
    final dropped = {for (final t in droppedRows) t.id};
    _transactions.removeWhere((t) => dropped.contains(t.id));
    final refunds = _repointRefunds(dropped, anchor.id);
    final reminders = _unmarkRemindersPaidBy(dropped);
    final accounts = _dropManualKeys(droppedRows);
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: accounts);
    return (before: [...group, ...refunds], afterIds: afterIds);
  }

  /// Puts split payment [splitId] back into one row: the anchor takes the
  /// total and keeps its category, and the other parts go. A refund linked
  /// to a part moves to the anchor. Throws [ArgumentError] when a part
  /// other than the anchor has a group split, which would go with it.
  Future<SplitChange> mergeSplit(String splitId) async {
    final group = _rowsOfSplit(splitId);
    if (group.isEmpty) {
      return (before: const <Tx>[], afterIds: const <String>[]);
    }
    if (group.skip(1).any((t) => t.myShare != null)) {
      throw ArgumentError.value(splitId, 'splitId', 'A part is shared');
    }
    final anchor = group.first;
    final total = group.fold(0, (s, t) => s + _inPaise(t.amount)) / 100;
    final i = _transactions.indexWhere((t) => t.id == anchor.id);
    _transactions[i] = _sanitizeSplit(
      anchor.copyWith(amount: total, clearSplitId: true),
    );
    final dropped = {for (final t in group.skip(1)) t.id};
    _transactions.removeWhere((t) => dropped.contains(t.id));
    final refunds = _repointRefunds(dropped, anchor.id);
    final reminders = _unmarkRemindersPaidBy(dropped);
    final accounts = _dropManualKeys(group.skip(1));
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: accounts);
    return (before: [...group, ...refunds], afterIds: [anchor.id]);
  }

  /// Points refunds linked to the [dropped] parts at the payment's anchor
  /// [anchorId], so none names a row that is gone. Returns their copies
  /// from before, for the change's Undo.
  List<Tx> _repointRefunds(Set<String> dropped, String anchorId) {
    final before = <Tx>[];
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (t.refundOf == null || !dropped.contains(t.refundOf)) continue;
      before.add(t);
      _transactions[i] = t.copyWith(refundOf: anchorId);
    }
    return before;
  }

  /// The undo half of [splitTransaction] and [mergeSplit]: removes the rows
  /// the change added and puts every row back as it was, refunds it moved
  /// included. A row still there is replaced where it stands.
  Future<void> undoSplitChange(SplitChange change) async {
    final beforeIds = {for (final t in change.before) t.id};
    final added = {
      for (final id in change.afterIds)
        if (!beforeIds.contains(id)) id,
    };
    // Rows whose `manual:` key goes ([_dropManualKeys]): an added part moved
    // to an account by hand since holds one of its own, and so does a row
    // moved since whose earlier copy, put back here, sat elsewhere.
    final keyless = [
      for (final t in _transactions)
        if (added.contains(t.id)) t,
    ];
    _transactions.removeWhere((t) => added.contains(t.id));
    final readded = <Tx>[];
    final replaced = <String>{};
    for (final snap in change.before) {
      final old = _sanitizeSplit(snap);
      final i = _transactions.indexWhere((t) => t.id == old.id);
      if (i == -1) {
        _transactions.add(old);
        readded.add(old);
      } else {
        final now = _transactions[i];
        if (now.acctKey == 'manual:${now.id}' && old.acctKey != now.acctKey) {
          keyless.add(now);
          replaced.add(now.id);
        }
        _transactions[i] = old;
      }
    }
    _clearOrphanPairs();
    var reminders = _unmarkRemindersPaidBy(added);
    reminders = _remarkRemindersPaidBy(readded) || reminders;
    final discards = _forgetDiscarded(_atSplitTotals(readded, _transactions));
    var accounts = _dropManualKeys(keyless);
    // A row still here keeps no claim on the key it no longer carries.
    replaced.forEach(_manualKeyOwners.remove);
    // Parts a merge or a re-split dropped get their keys back. A key a row
    // points to again is written before the ledger ([_persistOrThrow]).
    final restored = _restoreManualKeys(readded);
    accounts = restored || accounts;
    notifyListeners();
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
      accountsFirst: restored,
    );
  }

  // --- Transfer pairing -----------------------------------------------------

  /// The other leg of [t]'s transfer pair, or null.
  Tx? pairPartnerOf(Tx t) {
    final pid = t.pairId;
    if (pid == null) return null;
    return _transactions
        .where((x) => x.pairId == pid && x.id != t.id)
        .firstOrNull;
  }

  /// Links an expense row and an income row as the two legs of one
  /// own-account transfer. Both are re-categorised into the transfer
  /// categories for the move's kind (receiver savings → "To savings" /
  /// transfer_in; receiver card → card_bill / card_payment; else
  /// transfer_out / transfer_in), marked user-categorised and confirmed,
  /// and lose any group-split share. Returns the new pair id, or null when
  /// the rows are missing, same-typed or already paired.
  Future<String?> pairTransactions(String idA, String idB) async {
    final ia = _transactions.indexWhere((t) => t.id == idA);
    final ib = _transactions.indexWhere((t) => t.id == idB);
    if (ia == -1 || ib == -1) return null;
    final a = _transactions[ia];
    final b = _transactions[ib];
    if (a.type == b.type || a.pairId != null || b.pairId != null) return null;
    // A split part is one share of a payment, never a whole transfer leg.
    if (a.splitId != null || b.splitId != null) return null;
    // What someone else paid moved no account of the user's.
    if (a.isFriendPaid || b.isFriendPaid) return null;
    // A wallet top-up stays two rows: the bank debit keeps counting as
    // spend, the wallet credit doesn't, so nothing counts twice.
    if (accountForKey(a.acctKey)?.isWallet == true ||
        accountForKey(b.acctKey)?.isWallet == true) {
      return null;
    }
    final out = a.type == TxType.expense ? a : b;
    final inn = a.type == TxType.expense ? b : a;
    // A manual pairing of a card-side debit is still honoured as a plain
    // transfer; only the suggestion engine refuses it.
    final kind =
        pairKindFor(
          send: accountForKey(out.acctKey),
          recv: accountForKey(inn.acctKey),
        ) ??
        PairKind.transfer;
    final cats = pairCategoriesFor(kind);
    // Built-ins are editable: a flipped target would mint a row violating
    // type == category.type, so verify and fall back.
    String guarded(String wanted, String fallback, Tx leg) {
      if (categoryById(wanted).type == leg.type) return wanted;
      if (categoryById(fallback).type == leg.type) return fallback;
      return leg.categoryId;
    }

    final wasPending = [if (out.pending) out.id, if (inn.pending) inn.id];
    final pairId = 'pair_${_newId()}';
    // The sanitizer drops the split's people with the share, and a
    // repayment's payer once the row leaves Repaid to me.
    Tx link(Tx t, String cat) => _sanitizeSplit(
      t.copyWith(
        pairId: pairId,
        categoryId: cat,
        userCategorized: true,
        categoryGuessed: false,
        pending: false,
        // Linking the legs is looking at them.
        unseen: false,
        clearMyShare: true,
      ),
    );
    _transactions[_transactions.indexWhere((t) => t.id == out.id)] = link(
      out,
      guarded(cats.out, 'transfer_out', out),
    );
    _transactions[_transactions.indexWhere((t) => t.id == inn.id)] = link(
      inn,
      guarded(cats.incoming, 'transfer_in', inn),
    );
    // Linking confirms a leg still in review, so it may pay a reminder.
    final reminders = _markRemindersPaidBy([
      for (final t in _transactions)
        if (wasPending.contains(t.id)) t,
    ]);
    final cards = _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: cards);
    return pairId;
  }

  /// Removes the link from both legs. Categories stay as they are (still
  /// transfers); the user recategorises if the pairing was wrong.
  Future<void> unpair(String pairId) async {
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      if (_transactions[i].pairId != pairId) continue;
      _transactions[i] = _transactions[i].copyWith(clearPairId: true);
      changed = true;
    }
    if (!changed) return;
    notifyListeners();
    await _persist(tx: true);
  }

  /// Drops links that no longer describe a transfer: a pair id not held by
  /// exactly two rows, two legs of the same direction, or a leg outside the
  /// transfer categories. Also drops a [Tx.splitId] held by fewer than two
  /// rows (left by a delete, a restore or a bad backup). Caller persists
  /// when this returns true.
  bool _clearOrphanPairs() {
    final changed = _clearOrphanPairsIn(_transactions);
    // Split groups are read again from the ledger as it now stands.
    _d.splitGroups = null;
    return changed;
  }

  /// [_clearOrphanPairs] over [rows]: the ledger, or a copy a rule save is
  /// tried on ([ruleOutcome]).
  static bool _clearOrphanPairsIn(List<Tx> rows) {
    final legs = <String, List<int>>{};
    final splits = <String, List<int>>{};
    for (var i = 0; i < rows.length; i++) {
      final pid = rows[i].pairId;
      if (pid != null) (legs[pid] ??= []).add(i);
      final sid = rows[i].splitId;
      if (sid != null) (splits[sid] ??= []).add(i);
    }
    var changed = false;
    for (final idx in splits.values) {
      if (idx.length > 1) continue;
      rows[idx.single] = rows[idx.single].copyWith(clearSplitId: true);
      changed = true;
    }
    legs.forEach((pid, idx) {
      final valid =
          idx.length == 2 &&
          rows[idx[0]].type != rows[idx[1]].type &&
          idx.every((i) => isTransferCategory(rows[i].categoryId));
      if (valid) return;
      for (final i in idx) {
        rows[i] = rows[i].copyWith(clearPairId: true);
      }
      changed = true;
    });
    return changed;
  }

  /// The undo half of [deleteTransaction]: reinserts the captured object
  /// verbatim (same id, flags and account key) where it stood.
  Future<void> restoreTransaction(Tx tx) async {
    if (_transactions.any((t) => t.id == tx.id)) return;
    // Categories may have changed since the snapshot was taken.
    _transactions.add(_sanitizeSplit(tx));
    _seat(_transactions.length - 1);
    final reminders = _remarkRemindersPaidBy([tx]);
    final discards = _forgetDiscarded(_atSplitTotals([tx], _transactions));
    final accounts = _restoreManualKeys([tx]);
    _taken.remove(tx.id);
    notifyListeners();
    // The key the row points to again is written first ([_persistOrThrow]).
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
      accountsFirst: accounts,
    );
  }

  /// Batch [restoreTransaction]: the undo half of [deleteTransactions] and
  /// [discardAllPending]. Rows whose id meanwhile reappeared are skipped.
  /// A pair leg is linked again with the partner the delete left behind
  /// ([_linkAgain]); one whose partner stays deleted comes back unlinked.
  Future<void> restoreTransactions(List<Tx> rows) async {
    final existing = {for (final t in _transactions) t.id};
    final back = <Tx>[];
    for (final tx in rows) {
      if (existing.contains(tx.id)) continue;
      _transactions.add(_sanitizeSplit(tx));
      back.add(tx);
    }
    if (back.isEmpty) return;
    _seat(_transactions.length - back.length);
    _linkAgain(back);
    _clearOrphanPairs();
    final reminders = _remarkRemindersPaidBy(back);
    final discards = _forgetDiscarded(_atSplitTotals(back, _transactions));
    final accounts = _restoreManualKeys(back);
    for (final t in back) {
      _taken.remove(t.id);
    }
    notifyListeners();
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
      accountsFirst: accounts,
    );
  }

  /// The undo half of edits that only rewrite row fields (bulk category,
  /// bulk date & time, tags, confirming a pending import): puts the
  /// captured pre-edit copies back by id. A row deleted in the meantime
  /// stays deleted: undoing a tag edit must not bring back a transaction
  /// removed after it. [reAddMissing] is for the Undos whose own action
  /// removed the rows (a single delete, a spam rule's drops), which put
  /// them back. Not suitable for account assignment, which also rewrites
  /// account key sets.
  Future<void> restoreEditedTransactions(
    List<Tx> snapshot, {
    bool reAddMissing = false,
  }) async {
    var changed = 0;
    // Rows coming back or changing review state: a row back in review takes
    // its reminder payment back, a deleted or confirmed row puts it back.
    final reviewMoves = <Tx>[];
    final readded = <Tx>[];
    // One lookup built per call: a search of the ledger per row made the
    // Undo of a bulk edit cost rows times ledger. The first row with an id
    // wins, as the search found it.
    final indexOf = <String, int>{};
    for (var i = 0; i < _transactions.length; i++) {
      indexOf.putIfAbsent(_transactions[i].id, () => i);
    }
    for (final snap in snapshot) {
      final old = _sanitizeSplit(snap);
      final i = indexOf[old.id] ?? -1;
      if (i == -1) {
        if (!reAddMissing) continue;
        indexOf[old.id] = _transactions.length;
        _transactions.add(old);
        reviewMoves.add(old);
        readded.add(old);
      } else {
        if (_transactions[i].pending != old.pending) reviewMoves.add(old);
        _transactions[i] = old;
      }
      changed++;
    }
    if (changed > 0) {
      _seat(_transactions.length - readded.length);
      // A pair leg whose partner was deleted after the edit comes back with
      // its old pairId; unlink it rather than point at a missing row.
      _clearOrphanPairs();
      final reminders = _remarkRemindersPaidBy(reviewMoves);
      final discards = _forgetDiscarded(_atSplitTotals(readded, _transactions));
      // A row the delete or the spam rule took its `manual:` key from gets
      // it back ([_dropManualKeys]).
      final accounts = _restoreManualKeys(readded);
      for (final t in readded) {
        _taken.remove(t.id);
      }
      notifyListeners();
      await _persist(
        tx: true,
        reminders: reminders,
        discards: discards,
        accounts: accounts,
        accountsFirst: accounts,
      );
    }
  }

  // --- Refunds --------------------------------------------------------------
  //
  // A refund is an income row whose [Tx.refundOf] names the expense row it
  // pays back. Whether a link holds is worked out from the rows on every
  // change, never stored, so delete, Undo, restore and type edits need no
  // cleanup: a link that stops holding counts as income again.

  /// Worked out once per change from [_ordered]. A link holds when the
  /// refund is a counted money-in row ([_isRefundRow]) and its
  /// [Tx.refundOf] names a confirmed, counted money-out row that is not a
  /// split ([_isRefundablePurchase]), in any categories. Refunds are taken
  /// oldest first (in [_ordered]'s order) while they fit in the
  /// purchase's amount; one that would take it past the amount does not
  /// hold. The refunded part of the pair counts as nothing: the refund
  /// leaves every figure, and the purchase counts only what is left
  /// ([netAmountOf]) in whatever figure its category feeds.
  _RefundLinks get _refundLinks => _d.refunds ??= _refundLinksIn(_ordered);

  /// [_refundLinks] over rows in [_ordered]'s order.
  _RefundLinks _refundLinksIn(List<(Tx, int)> ordered) {
    final purchaseOf = <String, Tx>{};
    final refunded = <String, double>{};
    final refundsOf = <String, List<Tx>>{};
    Map<String, Tx>? purchases;
    for (final (t, _) in ordered) {
      final pid = t.refundOf;
      if (pid == null || !_isRefundRow(t)) continue;
      purchases ??= {
        for (final (p, _) in ordered)
          if (_isRefundablePurchase(p)) p.id: p,
      };
      final p = purchases[pid];
      if (p == null) continue;
      final taken = refunded[pid] ?? 0;
      if (taken + t.amount > p.amount + 0.005) continue;
      purchaseOf[t.id] = p;
      refunded[pid] = taken + t.amount;
      (refundsOf[pid] ??= []).add(t);
    }
    return _RefundLinks(purchaseOf, refunded, refundsOf);
  }

  /// The refund side of a link: confirmed money in that counts, in any
  /// category, transfers too: a refund pair is money that went out and came
  /// back, neither income nor spend, whatever each row is filed as. Not a
  /// transfer pair's leg, not a friend's repayment, which settles a split
  /// bill instead, not money borrowed, and not a part of a category split,
  /// which stays unlinked.
  bool _isRefundRow(Tx t) =>
      t.type == TxType.income &&
      t.splitId == null &&
      !t.pending &&
      t.pairId == null &&
      !t.isPersonMoney &&
      countsInTotals(t);

  /// The purchase side: confirmed money out that counts, in any category,
  /// transfers too. Not a split or the friends' part of one, which carry
  /// money owed back, not a debt paid back or what someone else paid, and
  /// not a transfer pair's leg.
  bool _isRefundablePurchase(Tx p) =>
      p.type == TxType.expense &&
      !p.pending &&
      p.myShare == null &&
      p.pairId == null &&
      p.categoryId != kPaidForOthersCategoryId &&
      p.categoryId != kPaidBackCategoryId &&
      !p.isFriendPaid &&
      countsInTotals(p);

  /// Whether [t] is a refund whose link holds: it is out of income, and
  /// its purchase's spend is down by it.
  bool isLinkedRefund(Tx t) =>
      t.refundOf != null && _refundLinks.purchaseOf.containsKey(t.id);

  /// The purchase [refund] validly refunds, or null.
  Tx? refundPurchaseOf(Tx refund) =>
      refund.refundOf == null ? null : _refundLinks.purchaseOf[refund.id];

  /// [t] is a confirmed, counted row that names a purchase, but the link
  /// does not hold: the purchase was deleted, changed or used up by older
  /// refunds, or [t] is no longer plain income. The edit sheet offers
  /// Unlink. A pending row is not broken (its link holds once confirmed),
  /// nor is a wallet row left out of the totals.
  bool refundLinkBroken(Tx t) =>
      t.refundOf != null &&
      !t.pending &&
      countsInTotals(t) &&
      !isLinkedRefund(t);

  /// The refunds whose link to [purchase] holds, oldest first.
  List<Tx> refundsOf(Tx purchase) =>
      List.unmodifiable(_refundLinks.refundsOf[purchase.id] ?? const <Tx>[]);

  /// Total of [refundsOf] for [purchase]; 0 when none.
  double refundedFor(Tx purchase) => _refundLinks.refunded[purchase.id] ?? 0;

  /// What [purchase] has left for refunds: its amount less [refundedFor],
  /// never below 0. The one figure every link and suggestion checks a
  /// refund's amount against.
  double refundableLeftOf(Tx purchase) {
    final left = purchase.amount - refundedFor(purchase);
    return left < 0 ? 0 : left;
  }

  /// What [t] adds to spend figures: [Tx.spendAmount] less its linked
  /// refunds, never below 0. Every period figure uses this in place of
  /// [Tx.spendAmount].
  double netSpendOf(Tx t) {
    if (t.type != TxType.expense) return t.spendAmount;
    final refunded = refundedFor(t);
    if (refunded == 0) return t.spendAmount;
    final net = t.spendAmount - refunded;
    return net < 0 ? 0 : net;
  }

  /// [t]'s amount less its linked refunds, never below 0: what a money-out
  /// row in a transfer or savings category still moves.
  double netAmountOf(Tx t) {
    if (t.type != TxType.expense) return t.amount;
    final refunded = refundedFor(t);
    if (refunded == 0) return t.amount;
    final net = t.amount - refunded;
    return net < 0 ? 0 : net;
  }

  /// [refund] linked to [purchaseId]: confirmed, and counted when it sits
  /// on a wallet, so its income and the purchase's spend change together.
  Tx _linkedRefund(Tx refund, String purchaseId, {required bool unseen}) =>
      refund.copyWith(
        refundOf: purchaseId,
        pending: false,
        unseen: unseen,
        walletCounted: accountForKey(refund.acctKey)?.isWallet == true
            ? true
            : null,
      );

  /// Links refund [refundId] to purchase [purchaseId], confirming the
  /// refund. False, changing nothing, when the link would not hold: the
  /// refund is not a money-in row [_isRefundRow] accepts, the purchase is
  /// not one [_isRefundablePurchase] accepts, the refund is dated before
  /// the purchase's day, or the purchase has less than the refund's amount
  /// left unrefunded.
  Future<bool> linkRefund(String refundId, String purchaseId) async {
    final ri = _transactions.indexWhere((t) => t.id == refundId);
    final pi = _transactions.indexWhere((t) => t.id == purchaseId);
    if (ri == -1 || pi == -1) return false;
    final current = _transactions[ri];
    final purchase = _transactions[pi];
    final linked = _linkedRefund(current, purchaseId, unseen: false);
    if (!_isRefundRow(linked) ||
        !_isRefundablePurchase(purchase) ||
        refundDayGap(purchase, linked) < 0) {
      return false;
    }
    // Re-linking a refund to the purchase it already holds must not count
    // its own amount against itself.
    final own = isLinkedRefund(current) && current.refundOf == purchaseId
        ? current.amount
        : 0.0;
    final left = refundableLeftOf(purchase) + own;
    if (left < linked.amount - 0.005) return false;
    _transactions[ri] = linked;
    final reviewed = _refundReviewIds.remove(refundId);
    notifyListeners();
    await _persist(tx: true);
    if (reviewed) await _saveRefundReviewIds();
    return true;
  }

  /// Clears [refundId]'s link: it counts as income again.
  Future<void> unlinkRefund(String refundId) async {
    final i = _transactions.indexWhere((t) => t.id == refundId);
    if (i == -1 || _transactions[i].refundOf == null) return;
    _transactions[i] = _transactions[i].copyWith(clearRefundOf: true);
    notifyListeners();
    await _persist(tx: true);
  }

  /// One suggestion per unlinked income row of [refunds]: its best
  /// candidate ([refundCandidatesFor]) over the confirmed rows whose key is
  /// not in [dismissed].
  List<RefundSuggestion> refundSuggestions(
    Iterable<Tx> refunds,
    Set<String> dismissed,
  ) {
    final out = <RefundSuggestion>[];
    for (final r in refunds) {
      if (r.type != TxType.income || r.refundOf != null) continue;
      final candidates = refundCandidatesFor(
        r,
        _refundWindowRows(r),
        remainingOf: refundableLeftOf,
        counts: countsInTotals,
      );
      for (final c in candidates) {
        final s = RefundSuggestion(refund: r, purchase: c.purchase);
        if (dismissed.contains(s.key)) continue;
        out.add(s);
        break;
      }
    }
    return out;
  }

  /// The confirmed rows [refundCandidatesFor] can take for [refund], newest
  /// first as in [transactions]: those dated from [kRefundWindowDays] days
  /// before the refund's day through that day, found by binary search in
  /// [_ordered] instead of a pass over every row. A day's margin on each
  /// side covers a date held in UTC, whose calendar day ([refundDayGap])
  /// can differ from the local one; [refundCandidatesFor] makes the exact
  /// cut, and the rows keep their order, so the candidates come out as
  /// from the whole list.
  List<Tx> _refundWindowRows(Tx refund) {
    final d = refund.date;
    final rows = _ordered;
    int firstFrom(DateTime x) {
      var lo = 0;
      var hi = rows.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (rows[mid].$1.date.isBefore(x)) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    final start = firstFrom(
      DateTime(d.year, d.month, d.day - kRefundWindowDays - 1),
    );
    final end = firstFrom(DateTime(d.year, d.month, d.day + 2));
    return [for (var i = end - 1; i >= start; i--) rows[i].$1];
  }

  /// Everything the review sheet lists: imports to review, suspected spam,
  /// every transfer suggestion and the refund suggestions, with the rows no
  /// suggestion shows and why each of those waits ([_holdReasonOf]), for
  /// the sheet's groups. The review sheet, the message icon badge and the
  /// Transactions nav badge all read it. Built once per change and kept
  /// while [dismissed] holds the same keys: the settings getter hands out a
  /// fresh copy on every call, so the set's identity says nothing.
  ReviewQueue reviewQueue(Set<String> dismissed) {
    final cached = _d.reviewQueue;
    if (cached != null && setEquals(_d.reviewQueueDismissed, dismissed)) {
      return cached;
    }
    _d.reviewQueueDismissed = Set.of(dismissed);
    final all = pendingTransactions;
    final reviewIds = refundReviewIds;
    if (all.isEmpty && reviewIds.isEmpty) {
      return _d.reviewQueue = ReviewQueue.empty;
    }
    final pending = [
      for (final t in all)
        if (!t.suspectedSpam) t,
    ];
    final spam = [
      for (final t in all)
        if (t.suspectedSpam) t,
    ];
    // A copy another row with its bank reference holds waits under
    // "Possible duplicates" only ([refHeldPending]), and a row for a closed
    // account in the group its hold reason names: Pair, Move or Link on a
    // card would count it.
    final sameRefAs = refHeldPending;
    final free = [
      for (final t in pending)
        if (!sameRefAs.containsKey(t.id) && !_onClosedAccount(t)) t,
    ];
    // Every pair has a pending leg and both legs share an amount, so only
    // rows on a pending row's amount can pair. Whole amounts are kept or
    // dropped, in order, which leaves the pairing's candidates as they
    // were while skipping the per-row checks over the rest of the ledger.
    int paise(Tx t) => (t.amount * 100).round();
    final pendingAmounts = {for (final t in free) paise(t)};
    final pairs = free.isEmpty
        ? const <PairSuggestion>[]
        : suggestTransferPairs(
            [
              for (final t in [...free, ...transactions])
                if (pendingAmounts.contains(paise(t))) t,
            ],
            dismissed: dismissed,
            accountFor: accountForKey,
          );
    bool open(Tx t) =>
        t.type == TxType.income &&
        t.refundOf == null &&
        t.pairId == null &&
        !isTransferCategory(t.categoryId);
    final paired = {
      for (final s in pairs) ...[s.out.id, s.incoming.id],
    };
    // A withdrawal a transfer suggestion shows gets that card instead.
    final atm = [
      for (final t in free)
        if (!paired.contains(t.id) && isAtmCandidate(t)) t,
    ];
    final refunds = [
      for (final s in refundSuggestions([
        for (final t in free)
          if (open(t)) t,
        if (reviewIds.isNotEmpty)
          for (final t in transactions)
            if (reviewIds.contains(t.id) && open(t)) t,
      ], dismissed))
        if (!paired.contains(s.refund.id)) s,
    ];
    final shown = {
      ...paired,
      for (final t in atm) t.id,
      for (final s in refunds) ...[s.refund.id, s.purchase.id],
    };
    final rows = [
      for (final t in pending)
        if (!shown.contains(t.id)) t,
    ];
    // Why each listed row waits ([_holdReasonOf]), for the sheet's groups.
    // A row nothing holds any more was sent back to review: "other".
    final held = <HoldReason, List<Tx>>{};
    if (rows.isNotEmpty) {
      final keysWithConfirmed = _keysWithConfirmedRows();
      Map<int, List<Tx>>? byPaise;
      Map<String, List<Tx>>? byRef;
      for (final t in rows) {
        final reason =
            _holdReasonOf(
              t,
              keysWithConfirmed: keysWithConfirmed,
              pairPool: () => byPaise ??= _rowsByPaise(_transactions),
              refPool: () => byRef ??= _rowsByRef(_transactions),
            ) ??
            HoldReason.other;
        (held[reason] ??= []).add(t);
      }
    }
    return _d.reviewQueue = ReviewQueue(
      pending: pending,
      spam: spam,
      pairs: pairs,
      refunds: refunds,
      rows: rows,
      atm: atm,
      held: held,
      sameRefAs: sameRefAs,
    );
  }

  /// The pending rows, spam aside, another row with their bank reference
  /// holds as a possible duplicate, by id, each with the holding row
  /// nearest in time. The review sheet keeps them off its cards and names
  /// that row on theirs ([ReviewQueue.sameRefAs]); their edit sheet offers
  /// no refund link. The import's test ([_refDuplicate], then [_refHolds]
  /// on the two alone), with one rule more: as the import holds only the
  /// newer alert, a pending holder counts only when it came in first, by
  /// arrival time for an SMS row and by date otherwise, a tie to the row
  /// stored first. Of two pending copies, the earlier keeps its card.
  Map<String, Tx> get refHeldPending => _d.refHeld ??= () {
    Map<String, List<Tx>>? byRef;
    Map<String, List<Tx>> refPool() => byRef ??= _rowsByRef(_transactions);
    DateTime at(Tx r) =>
        (r.source == TxSource.sms ? r.receivedAt : null) ?? r.date;
    bool cameFirst(Tx o, Tx t) {
      final c = at(o).compareTo(at(t));
      if (c != 0) return c < 0;
      return _transactions.indexOf(o) < _transactions.indexOf(t);
    }

    final out = <String, Tx>{};
    for (final t in pendingTransactions) {
      if (t.suspectedSpam || !_refDuplicate(t, refPool)) continue;
      final holders = [
        for (final o in refPool()['${t.type.name}|${t.externalRef}']!)
          if (o.id != t.id &&
              _refHolds(t, [o]) &&
              (!o.pending || cameFirst(o, t)))
            o,
      ];
      if (holders.isEmpty) continue;
      Duration gap(Tx r) => at(r).difference(at(t)).abs();
      out[t.id] = holders.reduce((a, b) => gap(b) < gap(a) ? b : a);
    }
    return UnmodifiableMapView(out);
  }();

  /// What the message icon badge and the Transactions nav badge show:
  /// [ReviewQueue.badgeCount], without building the queue unless a past
  /// refund waits. With none, every refund suggestion's refund row is a
  /// pending one, so the count is the pending rows, spam included.
  int reviewCount(Set<String> dismissed) => refundReviewIds.isEmpty
      ? pendingCount
      : reviewQueue(dismissed).badgeCount;

  /// Ids of past income rows the one-time pass found a likely purchase
  /// for, as stored; [refundReviewIds] filters them.
  final Set<String> _refundReviewIds = {};

  /// Past income rows the review sheet asks about ("Looks like a refund"):
  /// those the one-time refund pass found a likely purchase for, still
  /// confirmed income with no link.
  Set<String> get refundReviewIds => _d.refundReview ??= () {
    if (_refundReviewIds.isEmpty) return const <String>{};
    return Set<String>.unmodifiable({
      for (final (t, _) in _ordered)
        if (t.type == TxType.income &&
            t.refundOf == null &&
            _refundReviewIds.contains(t.id))
          t.id,
    });
  }();

  /// Takes [id] off [refundReviewIds], as "Not a refund" does.
  Future<void> dropRefundReviewId(String id) async {
    if (!_refundReviewIds.remove(id)) return;
    notifyListeners();
    await _saveRefundReviewIds();
  }

  /// Puts [id] back on [refundReviewIds]: the Undo of "Not a refund" and of
  /// Link on a suggestion the one-time pass offered.
  Future<void> restoreRefundReviewId(String id) async {
    if (!_refundReviewIds.add(id)) return;
    notifyListeners();
    await _saveRefundReviewIds();
  }

  /// Stores [_refundReviewIds]; answers whether the write landed.
  Future<bool> _saveRefundReviewIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_refundReviewIds.isEmpty) {
        return await prefs.remove(_refundSuggestIdsKey);
      }
      return await prefs.setStringList(
        _refundSuggestIdsKey,
        _refundReviewIds.toList(),
      );
    } catch (_) {
      return false;
    }
  }

  /// The one-time pass on load: confirmed, counted income rows from the
  /// last 90 days with no link. A sure match ([sureRefundPurchase]) is
  /// linked, its "new" marker left as it was; a row with any candidate goes
  /// to [refundReviewIds]. Oldest first, each link taking from what its
  /// purchase has left. Returns how many rows it linked.
  int _linkPastRefunds() {
    // Earlier load steps change rows without a notify: the derived views
    // may be stale. The links are worked out again here, before any link
    // below, so [refundableLeftOf] reads the ledger as it was and [taken]
    // adds this pass's links on top.
    _d = _Derived();
    _refundLinks;
    final cutoff = DateTime.now().subtract(const Duration(days: 90));
    final taken = <String, double>{};
    final rows = [
      for (final (t, _) in _ordered)
        if (t.type == TxType.income &&
            t.refundOf == null &&
            !t.suspectedSpam &&
            !isTransferCategory(t.categoryId) &&
            // A wallet row the user left out of the totals stays out:
            // linking would count it ([_linkedRefund]).
            countsInTotals(t) &&
            !t.date.isBefore(cutoff))
          t,
    ];
    var linked = 0;
    for (final t in rows) {
      final c = refundCandidatesFor(
        t,
        _transactions,
        remainingOf: (p) => refundableLeftOf(p) - (taken[p.id] ?? 0),
        counts: countsInTotals,
      );
      if (c.isEmpty) continue;
      final sure = sureRefundPurchase(t, c);
      if (sure == null) {
        _refundReviewIds.add(t.id);
        continue;
      }
      final i = _transactions.indexWhere((x) => x.id == t.id);
      _transactions[i] = _linkedRefund(t, sure.id, unseen: t.unseen);
      taken[sure.id] = (taken[sure.id] ?? 0) + t.amount;
      linked++;
    }
    return linked;
  }

  // --- Classifier rules -----------------------------------------------------

  Future<
    ({
      int reclassified,
      int droppedPending,
      List<Tx> dropped,
      List<Tx> reclassifiedRows,
    })
  >
  addRule(
    String pattern,
    String categoryId, {
    String payee = '',
    List<String> tags = const [],
  }) async {
    final rule = ClassifierRule(
      id: _newId(),
      pattern: pattern.trim(),
      categoryId: categoryId,
      payee: normalizePayee(payee),
      tags: normalizeTags(tags),
    );
    // Newest first: user rules are matched before older/seeded ones.
    _rules.insert(0, rule);
    // Re-applying can recategorise or drop SMS history, so transactions are
    // dirty too.
    final applied = _reapplyRulesToHistory(saved: {rule.id});
    final cleanup = _afterRulesReapplied(applied.dropped);
    notifyListeners();
    await _persist(
      rules: true,
      tx: true,
      reminders: cleanup.reminders,
      accounts: cleanup.accounts,
    );
    return applied;
  }

  /// Cleanup after [_reapplyRulesToHistory]: a pair leg a rule moved out of
  /// the transfer categories is unlinked, and rows a spam rule [dropped]
  /// take back the reminder payments they made and their hand-assignment
  /// keys ([_dropManualKeys]; the Undo, [restoreEditedTransactions], puts
  /// them back). Returns whether any reminder and any account changed; the
  /// caller persists.
  ({bool reminders, bool accounts}) _afterRulesReapplied(List<Tx> dropped) {
    _clearOrphanPairs();
    return (
      reminders: _unmarkRemindersPaidBy(dropped.map((t) => t.id)),
      accounts: _dropManualKeys(dropped),
    );
  }

  Future<
    ({
      int reclassified,
      int droppedPending,
      List<Tx> dropped,
      List<Tx> reclassifiedRows,
    })
  >
  updateRule(ClassifierRule updated) async {
    final i = _rules.indexWhere((r) => r.id == updated.id);
    if (i == -1) {
      return (
        reclassified: 0,
        droppedPending: 0,
        dropped: const <Tx>[],
        reclassifiedRows: const <Tx>[],
      );
    }
    _rules[i] = updated;
    final applied = _reapplyRulesToHistory(saved: {updated.id});
    final cleanup = _afterRulesReapplied(applied.dropped);
    notifyListeners();
    await _persist(
      rules: true,
      tx: true,
      reminders: cleanup.reminders,
      accounts: cleanup.accounts,
    );
    return applied;
  }

  /// The rule above [target] (or its twin [twin]) that would still claim a
  /// past SMS row holding one of [words], the words Make rule would add to
  /// [target]; null when none does. Merging in place keeps the target's
  /// position, so such a row would never reach the new words: the rule
  /// sheet then saves them as a new rule at the top instead. Same matching
  /// as [_reapplyRulesToHistory]: the alert text only, rows categorised by
  /// hand skipped, type-aware, spam rules counted. A row neither leg can
  /// classify (its direction) is skipped, since no rule order helps it.
  ClassifierRule? ruleShadowingMerge(
    ClassifierRule target,
    ClassifierRule? twin,
    Iterable<String> words,
  ) {
    final list = [
      for (final w in words)
        if (w.trim().isNotEmpty) w,
    ];
    if (list.isEmpty) return null;
    final lowered = [for (final w in list) w.toLowerCase().trim()];
    int indexOf(ClassifierRule r) => _rules.indexWhere((x) => x.id == r.id);
    for (final t in _transactions) {
      if (t.source != TxSource.sms || t.userCategorized) continue;
      final text = t.smsBody;
      if (text.isEmpty) continue;
      // Once per row: the page asks on every letter typed.
      final body = text.toLowerCase();
      if (!lowered.any((w) => patternMatchesLowered(w, body))) continue;
      final leg =
          target.isSpamRule || categoryById(target.categoryId).type == t.type
          ? target
          : twin != null && categoryById(twin.categoryId).type == t.type
          ? twin
          : null;
      if (leg == null) continue;
      final first = _matcher.first(body, t.type);
      if (first == null || first.id == target.id || first.id == twin?.id) {
        continue;
      }
      final at = indexOf(first);
      if (at != -1 && at < indexOf(leg)) return first;
    }
    return null;
  }

  /// Deleting a rule stops it applying to future imports; existing
  /// transactions keep their categories (reverting them would be guesswork).
  Future<void> deleteRule(String id) async {
    _rules.removeWhere((r) => r.id == id);
    notifyListeners();
    await _persist(rules: true);
  }

  /// The undo half of [deleteRule]. [index] is the rule's old list position —
  /// rule order is match priority (first match wins), so it must come back
  /// exactly where it sat, not at the top like a new rule.
  Future<void> restoreRule(ClassifierRule rule, int index) async {
    if (!_reinsertRule(rule, index)) return;
    notifyListeners();
    await _persist(rules: true);
  }

  /// Puts [rule] back at [index], clamped to the list; false, and nothing
  /// changed, when a rule with its id is already there.
  bool _reinsertRule(ClassifierRule rule, int index) {
    if (_rules.any((r) => r.id == rule.id)) return false;
    _rules.insert(index.clamp(0, _rules.length), rule);
    return true;
  }

  /// Folds several same-category rules into one whose conditions are the
  /// union of theirs, OR-chained. The survivor is the FIRST selected rule in
  /// list order: it keeps its id and its position — delete-then-addRule
  /// would promote the merged rule to the top, where it could newly shadow
  /// a different-category rule for some message. Conditions are joined in
  /// priority order, dropping case-insensitive duplicates (matching is
  /// case-insensitive, so "Swiggy" after "swiggy" adds nothing).
  ///
  /// The absorbed rules' priority slots disappear, so the merged rule can
  /// genuinely match earlier than an absorbed one used to — hence the same
  /// re-apply + result record as [addRule]/[updateRule].
  Future<
    ({
      int reclassified,
      int droppedPending,
      List<Tx> dropped,
      List<Tx> reclassifiedRows,
    })
  >
  mergeRules(Set<String> ids) async {
    final selected = [
      for (final r in _rules)
        if (ids.contains(r.id)) r,
    ];
    final sameCategory = selected.map((r) => r.categoryId).toSet().length == 1;
    if (selected.length < 2 || !sameCategory) {
      return (
        reclassified: 0,
        droppedPending: 0,
        dropped: const <Tx>[],
        reclassifiedRows: const <Tx>[],
      );
    }
    final seen = <String>{};
    final conditions = [
      for (final r in selected)
        for (final p in r.patterns)
          if (seen.add(p.toLowerCase())) p,
    ];
    final survivor = selected.first;
    final i = _rules.indexWhere((r) => r.id == survivor.id);
    // The survivor's own Paid to, or the first one among the merged rules
    // when it has none; the tags of all of them.
    _rules[i] = survivor.copyWith(
      pattern: conditions.join(' | '),
      payee: selected
          .map((r) => r.payee)
          .firstWhere((p) => p.isNotEmpty, orElse: () => ''),
      tags: [for (final r in selected) ...r.tags],
    );
    _rules.removeWhere((r) => r.id != survivor.id && ids.contains(r.id));
    final applied = _reapplyRulesToHistory(saved: {survivor.id});
    final cleanup = _afterRulesReapplied(applied.dropped);
    notifyListeners();
    await _persist(
      rules: true,
      tx: true,
      reminders: cleanup.reminders,
      accounts: cleanup.accounts,
    );
    return applied;
  }

  /// The undo half of [mergeRules]: puts back a full pre-merge snapshot.
  /// Wholesale, not per-rule — restoring N rules through [restoreRule] is
  /// order-dependent and would misplace priorities.
  ///
  /// With [reapply] false only the list comes back and past rows are left
  /// as they are: the undo of [restoreDefaultRules], which never re-sorted
  /// them, and where a re-sort could drop pending rows for good. With it
  /// true no rule counts as just saved, so only a row whose category the
  /// re-sort changes takes its rule's Paid to and tags.
  Future<void> restoreRules(
    List<ClassifierRule> snapshot, {
    bool reapply = true,
  }) async {
    _rules
      ..clear()
      ..addAll(snapshot);
    if (!reapply) {
      notifyListeners();
      await _persist(rules: true);
      return;
    }
    final applied = _reapplyRulesToHistory();
    final cleanup = _afterRulesReapplied(applied.dropped);
    notifyListeners();
    await _persist(
      rules: true,
      tx: true,
      reminders: cleanup.reminders,
      accounts: cleanup.accounts,
    );
  }

  /// Puts every built-in rule back as it first was: removes the built-ins,
  /// edited or not, and seeds them again after the user's own rules. Past
  /// rows are not re-sorted, as with first-run seeding and [deleteRule]; the
  /// next rule add, edit or merge does that. Returns how many built-ins were
  /// added, reset or removed (one of the user's own rules takes its place),
  /// 0 when they already were as seeded.
  Future<int> restoreDefaultRules() async {
    final before = [
      for (final r in _rules)
        if (r.isBuiltIn) r,
    ];
    _rules.removeWhere((r) => r.isBuiltIn);
    _seedDefaultRules();
    var changed = 0;
    for (final r in _rules) {
      if (!r.isBuiltIn) continue;
      final same = before.any(
        (b) =>
            b.id == r.id &&
            b.pattern == r.pattern &&
            b.categoryId == r.categoryId &&
            b.payee == r.payee &&
            listEquals(b.tags, r.tags),
      );
      if (!same) changed++;
    }
    for (final b in before) {
      if (!_rules.any((r) => r.id == b.id)) changed++;
    }
    notifyListeners();
    await _persist(rules: true);
    return changed;
  }

  /// The rule that wins an alert of [type] saying [text]
  /// ([_RuleMatcher.first]).
  ClassifierRule? _matchRule(String text, TxType type) =>
      _matcher.first(text.toLowerCase(), type);

  /// [_rules], ready to match; made again once the list has changed.
  _RuleMatcher get _matcher {
    final last = _lastMatcher;
    return last != null && last.isFor(_rules)
        ? last
        : _lastMatcher = _RuleMatcher(_rules);
  }

  _RuleMatcher? _lastMatcher;

  /// Rule id to what that rule reaches: the Rules tab's health line. One
  /// [_matchRule] per SMS row that still has its alert text, first match
  /// wins as in [_reapplyRulesToHistory]. A row waiting for review counts
  /// too: a rule whose matches always wait (any rule in a transfer
  /// category) would otherwise never show a payment. Spam suspects are left
  /// out. A row whose category the user picked by hand still counts: this
  /// measures what the rule's words reach, not where the row is filed
  /// today. A rule that wins no row has no entry, and a spam rule never has
  /// one, since its rows are dropped at import.
  Map<String, RuleUse> get ruleUses => _d.ruleUses ??= () {
    final uses = <String, RuleUse>{};
    for (final t in _transactions) {
      if (t.source != TxSource.sms || t.suspectedSpam) continue;
      // Backups strip SMS bodies: a restored row has no text to match.
      final text = t.smsBody;
      if (text.isEmpty) continue;
      final rule = _matchRule(text, t.type);
      if (rule == null || rule.isSpamRule) continue;
      final seen = uses[rule.id];
      uses[rule.id] = seen == null
          ? (count: 1, last: t.date)
          : (
              count: seen.count + 1,
              last: t.date.isAfter(seen.last!) ? t.date : seen.last,
            );
    }
    return Map<String, RuleUse>.unmodifiable(uses);
  }();

  /// [t] with what [rule] sets on top of its category: Paid to, only where
  /// the row has none (a typed one is never overwritten), and the rule's
  /// tags after the row's own, never removing one; a row already at
  /// [kMaxTagsPerTx] keeps its own. [t] is already in the rule's category.
  ///
  /// In two cases the Paid to stays empty and the row still takes the tags.
  /// A rule in a transfer category fills none: transfers carry no Paid to.
  /// And none is filled where it would change the merchant the row already
  /// goes by ([merchantIdentityOf]): on an alert that names no merchant a
  /// Paid to comes before the note, so a subscription mark or a rename
  /// keyed on the note's name would stop matching the row. A row that goes
  /// by no merchant yet is filled. Returns [t] itself when nothing changes.
  static Tx _withRuleExtras(Tx t, ClassifierRule rule) {
    if (!rule.setsMore) return t;
    var payee = t.payee;
    if (payee.isEmpty &&
        rule.payee.isNotEmpty &&
        !isTransferCategory(rule.categoryId)) {
      final known = merchantIdentityOf(t);
      if (known == null ||
          merchantIdentityOf(t.copyWith(payee: rule.payee)) == known) {
        payee = rule.payee;
      }
    }
    final tags = rule.tags.isEmpty
        ? t.tags
        : normalizeTags([...t.tags, ...rule.tags]);
    if (payee == t.payee && listEquals(tags, t.tags)) return t;
    return t.copyWith(payee: payee, tags: tags);
  }

  /// Dry run for the rule dialog: how many pending imports, and imports
  /// still marked new ([Tx.unseen]), saving [pattern]
  /// → [categoryId] would drop as spam, honouring the same first-match-wins
  /// priority [_reapplyRulesToHistory] uses (an earlier rule that already
  /// claims a message shadows the candidate). [replacingRuleId] simulates
  /// editing that rule in place instead of adding a new one. Lets the
  /// dialog warn *before* the queue is touched, not after.
  int pendingSpamDropsFor(
    String pattern,
    String categoryId, {
    String? replacingRuleId,
  }) {
    final candidate = ClassifierRule(
      id: replacingRuleId ?? '_dry_run_',
      pattern: pattern.trim(),
      categoryId: categoryId,
    );
    final rules = _RuleMatcher(_withRule(_rules, candidate, replacingRuleId));
    var drops = 0;
    for (final t in _transactions) {
      if (t.source != TxSource.sms ||
          t.userCategorized ||
          !(t.pending || t.unseen)) {
        continue;
      }
      // As in [_reapplyRulesToHistory]: the alert text only, never a note.
      final text = t.smsBody;
      if (text.isEmpty) continue;
      final rule = rules.first(text.toLowerCase(), t.type);
      if (rule != null && rule.isSpamRule) drops++;
    }
    return drops;
  }

  /// [rules] with [rule] in them as a save writes it: in place of the rule
  /// [replacing], or first when it is new.
  static List<ClassifierRule> _withRule(
    List<ClassifierRule> rules,
    ClassifierRule rule,
    String? replacing,
  ) => replacing == null
      ? [rule, ...rules]
      : [
          for (final r in rules)
            if (r.id == replacing) rule else r,
        ];

  /// Dry run for the rule dialog: how many past rows saving [candidate],
  /// and with it [twin] (the other rule of a pair, saved right after),
  /// would change in Paid to or tags. That is what [_reapplyRulesToHistory]
  /// then does ([_resorted]): a row one of the two wins takes that rule's
  /// fields, and so does a row the re-sort moves to any other rule's
  /// category. The candidate rule list is built as in
  /// [pendingSpamDropsFor]: [replacingRuleId] and [replacingTwinId] edit
  /// those rules in place, otherwise the candidate goes first and the twin
  /// above it. Same first match wins and the same row skips as
  /// [_reapplyRulesToHistory]: rows categorised by hand and rows with no
  /// alert text never count. Each row is sorted once, under both rules;
  /// [ruleOutcome] goes through the save step by step.
  int ruleExtrasChangeCount(
    ClassifierRule candidate, {
    String? replacingRuleId,
    ClassifierRule? twin,
    String? replacingTwinId,
  }) {
    var both = _withRule(_rules, candidate, replacingRuleId);
    if (twin != null) both = _withRule(both, twin, replacingTwinId);
    // Only a rule that sets more can change these fields.
    if (!both.any((r) => !r.isSpamRule && r.setsMore)) return 0;
    final sort = _RuleSort(
      _RuleMatcher(both),
      saved: {candidate, ?twin},
      refunded: _refundLinks.refunded,
    );
    var count = 0;
    for (final t in _transactions) {
      final now = _sortedAgain(t, sort)?.now;
      if (now != null &&
          (now.payee != t.payee || !listEquals(now.tags, t.tags))) {
        count++;
      }
    }
    return count;
  }

  /// What saving [candidate], and with it [twin], does to past payments,
  /// exactly: a save sorts every one of them again by all the rules
  /// ([_reapplyRulesToHistory]), so another rule can move some too, or drop
  /// one as spam. `changed` holds those whose category, guess, Paid to or
  /// tags come out different, as they are and as the save leaves them, the
  /// newest first; `byOthers` is how many of them another rule changes.
  ///
  /// This is the save itself, on a copy of the ledger. The twin is written
  /// after the rule, and each write sorts every row, so a row can pass
  /// through another rule on its way and keep that one's tags; and what the
  /// first write does to one row (a refund moved or dropped, a transfer pair
  /// parted) can decide where the second may put another.
  ///
  /// Works through a large ledger a slice at a time, so the page stays
  /// quick, and gives null once [wanted] says the answer is of no use: the
  /// caller asks again after any change to the ledger or the rules.
  Future<({List<({Tx was, Tx now})> changed, int byOthers, int dropped})?>
  ruleOutcome(
    ClassifierRule candidate, {
    String? replacingRuleId,
    ClassifierRule? twin,
    String? replacingTwinId,
    required bool Function() wanted,
  }) async {
    const slice = 100;
    final rows = List.of(_transactions);
    final first = _withRule(_rules, candidate, replacingRuleId);
    final writes = [
      (first, candidate),
      if (twin != null) (_withRule(first, twin, replacingTwinId), twin),
    ];
    // Row id to the row as it is, as sorted so far, and the last rule that
    // changed it.
    final moved = <String, ({Tx was, Tx now, ClassifierRule rule})>{};
    var dropped = 0;
    var seen = 0;
    for (final (n, (rules, rule)) in writes.indexed) {
      if (n > 0) _clearOrphanPairsIn(rows);
      final sort = _RuleSort(
        _RuleMatcher(rules),
        saved: {rule},
        refunded: !_RuleSort.asksRefunds(rules)
            ? const {}
            : n == 0
            ? _refundLinks.refunded
            : _refundLinksIn(_orderedOf(rows)).refunded,
      );
      for (var i = rows.length - 1; i >= 0; i--) {
        if (seen++ % slice == 0) {
          if (seen > 1) await Future<void>.delayed(Duration.zero);
          if (!wanted()) return null;
        }
        final t = rows[i];
        final sorted = _sortedAgain(t, sort);
        if (sorted == null) continue;
        final (:rule, :now) = sorted;
        if (now == null) {
          rows.removeAt(i);
          moved.remove(t.id);
          dropped++;
        } else {
          rows[i] = now;
          moved[t.id] = (was: moved[t.id]?.was ?? t, now: now, rule: rule);
        }
      }
    }
    final changed = <({Tx was, Tx now})>[];
    var byOthers = 0;
    for (final (:was, :now, :rule) in moved.values) {
      if (now.categoryId == was.categoryId &&
          now.categoryGuessed == was.categoryGuessed &&
          now.payee == was.payee &&
          listEquals(now.tags, was.tags)) {
        continue;
      }
      changed.add((was: was, now: now));
      if (!identical(rule, candidate) && !identical(rule, twin)) byOthers++;
    }
    changed.sort((a, b) => b.was.date.compareTo(a.was.date));
    return (changed: changed, byOthers: byOthers, dropped: dropped);
  }

  // --- Custom categories --------------------------------------------------

  /// Creates a user category and returns its id.
  Future<String> addCategory({
    required String label,
    required TxType type,
    required IconData icon,
    required Color color,
    bool isTransfer = false,
  }) async {
    final id = 'cat_${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';
    setCustomCategories([
      ...customCategories,
      TxCategory(
        id: id,
        label: label.trim(),
        type: type,
        icon: icon,
        color: color,
        isTransfer: isTransfer,
      ),
    ]);
    notifyListeners();
    await _persist(categories: true);
    return id;
  }

  /// App-wide invariant: `tx.type == category.type`. Flipping a category's
  /// direction must re-type its existing rows, or budget bars (which read
  /// the definition's type) and the transaction filters (which read the
  /// row's type) silently disagree about the same money. What someone else
  /// paid goes to Other instead, or the debt would go with it. Returns
  /// whether any row changed.
  bool _retypeRows(String categoryId, TxType newType) {
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (t.categoryId != categoryId || t.type == newType) continue;
      _transactions[i] = t.isFriendPaid
          ? t.copyWith(categoryId: 'other_expense')
          : t.copyWith(type: newType);
      changed = true;
    }
    return changed;
  }

  Future<void> updateCategory(TxCategory updated) async {
    var txChanged = false;
    final previous = customCategories
        .where((c) => c.id == updated.id)
        .firstOrNull;
    if (previous != null && previous.type != updated.type) {
      txChanged = _retypeRows(updated.id, updated.type);
    }
    setCustomCategories([
      for (final c in customCategories) c.id == updated.id ? updated : c,
    ]);
    // After the registry write, so the split rules see the new direction
    // and transfer flag.
    if (_sanitizeSplitsIn(updated.id)) txChanged = true;
    // A category edited into plain income can no longer be grouped or
    // budgeted — drop stale references so they don't linger invisibly.
    var detached = (groups: false, budgets: false);
    if (!isGroupable(updated)) detached = _detachCategory(updated.id);
    notifyListeners();
    await _persist(
      categories: true,
      tx: txChanged,
      groups: detached.groups,
      budgets: detached.budgets,
    );
  }

  /// Deletes a user category. Its transactions fall back to the matching
  /// "Other" category (by their own type) and rules targeting it are removed.
  /// Deletes a custom category. Its transactions move to [moveTo] when given
  /// (any existing category — rows are re-typed to match it, like a category
  /// direction change), otherwise to the row-type's "Other" fallback. Rules
  /// targeting the deleted category are removed either way.
  ///
  /// A saved filter on the deleted category follows its rows to [moveTo].
  /// With no [moveTo] it is left as it is: loading it skips the dead id,
  /// and an Undo of the delete brings the category back under it. A
  /// favourite follows to [moveTo] while that keeps its direction, else to
  /// the matching "Other".
  ///
  /// Returns what [restoreCategory] needs to undo the delete.
  Future<DeletedCategory> deleteCategory(String id, {String? moveTo}) async {
    // The snapshot is taken before anything changes.
    final index = customCategories.indexWhere((c) => c.id == id);
    final category = index == -1 ? categoryById(id) : customCategories[index];
    final target = moveTo == null || moveTo == id
        ? null
        : allCategories.where((c) => c.id == moveTo).firstOrNull;
    final movedPairIds = {
      for (final t in _transactions)
        if (t.categoryId == id && t.pairId != null) t.pairId,
    };
    final snapshot = (
      category: category,
      index: index,
      movedRows: [
        for (final t in _transactions)
          if (t.categoryId == id) t,
      ],
      removedRules: [
        for (final (i, r) in _rules.indexed)
          if (r.categoryId == id) (i, r),
      ],
      groupId: _groupAssignments[id],
      budgetIds: [
        for (final b in _budgets)
          if (b.categoryIds.contains(id)) b.id,
      ],
      remindersBefore: [
        for (final r in _reminders)
          if (r.categoryId == id) r,
      ],
      pairPartners: [
        for (final t in _transactions)
          if (t.categoryId != id && movedPairIds.contains(t.pairId)) t,
      ],
      filtersBefore: [
        if (target != null)
          for (final f in _savedFilters)
            if (f.categories.contains(id)) f,
      ],
      favouritesBefore: [
        for (final f in _favourites)
          if (f.categoryId == id) f,
      ],
    );
    // A purchase with a refund goes to Other instead of a category that
    // takes none, or its refund would count as income. So does what someone
    // else paid, instead of one that is not spending, or the debt would go.
    final toOther = {
      if (target?.id == kPaidBackCategoryId ||
          target?.id == kPaidForOthersCategoryId)
        for (final t in snapshot.movedRows)
          if (refundedFor(t) > 0) t.id,
      if (target != null && (target.type == TxType.income || target.isTransfer))
        for (final t in snapshot.movedRows)
          if (t.isFriendPaid) t.id,
    };
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (t.categoryId != id) continue;
      _transactions[i] = target == null || toOther.contains(t.id)
          ? t.copyWith(
              categoryId: t.type == TxType.expense
                  ? 'other_expense'
                  : 'other_income',
            )
          // Shares only exist on expense-typed non-transfer rows — a
          // leftover share would silently resurface if the row later moved
          // back out.
          : _sanitizeSplit(
              t.copyWith(categoryId: target.id, type: target.type),
            );
    }
    _rules.removeWhere((r) => r.categoryId == id);
    setCustomCategories(customCategories.where((c) => c.id != id));
    final detached = _detachCategory(id);
    // Reminders on the deleted category follow the rows' remap when the
    // target keeps their direction (a bill stays money-out, a salary stays
    // money in, see [reminderIsIncome]), else fall back to the matching
    // "Other".
    final wasIncome = category.type == TxType.income && !category.isTransfer;
    final reminderTarget =
        target != null &&
            (wasIncome
                ? target.type == TxType.income && !isTransferCategory(target.id)
                // No payment to a person ever pays a reminder.
                : target.type == TxType.expense &&
                      target.id != kPaidBackCategoryId)
        ? target.id
        : (wasIncome ? 'other_income' : 'other_expense');
    var remindersChanged = false;
    for (var i = 0; i < _reminders.length; i++) {
      if (_reminders[i].categoryId != id) continue;
      _reminders[i] = _reminders[i].copyWith(categoryId: reminderTarget);
      remindersChanged = true;
    }
    // A saved filter holds category ids, sorted: the deleted one becomes
    // the target's, once.
    final filtersChanged =
        target != null &&
        _editSavedFilters((f) {
          if (!f.categories.contains(id)) return f;
          final moved = {for (final c in f.categories) c == id ? target.id : c};
          return f.copyWith(categories: moved.toList()..sort());
        });
    final favouriteTarget = target?.type == category.type
        ? target!.id
        : category.type == TxType.expense
        ? 'other_expense'
        : 'other_income';
    final favouritesChanged = _editFavourites(
      (f) => f.categoryId == id ? f.copyWith(categoryId: favouriteTarget) : f,
    );
    // Rows moved out of the transfer categories are no longer a transfer.
    _clearOrphanPairs();
    notifyListeners();
    await _persist(
      categories: true,
      rules: true,
      tx: true,
      groups: detached.groups,
      budgets: detached.budgets,
      reminders: remindersChanged,
      marks: filtersChanged || favouritesChanged,
    );
    return snapshot;
  }

  /// The undo half of [deleteCategory]. The category goes back first, so the
  /// split rules see it when its rows return. Rows, rules and reminders come
  /// back as their pre-delete copies by id, skipping any deleted meanwhile;
  /// group and budget membership return only into a group or budget still
  /// present. A saved filter the delete moved to another category takes
  /// its categories back, and a favourite its category.
  Future<void> restoreCategory(DeletedCategory d) async {
    final id = d.category.id;
    if (allCategories.any((c) => c.id == id)) return;
    final customs = [...customCategories];
    customs.insert(d.index.clamp(0, customs.length), d.category);
    setCustomCategories(customs);
    for (final snap in d.movedRows) {
      final i = _transactions.indexWhere((t) => t.id == snap.id);
      if (i != -1) _transactions[i] = _sanitizeSplit(snap);
    }
    for (final (index, rule) in d.removedRules) {
      _reinsertRule(rule, index);
    }
    final groupId = d.groupId;
    if (groupId != null && _groups.any((g) => g.id == groupId)) {
      _groupAssignments[id] = groupId;
    }
    for (var i = 0; i < _budgets.length; i++) {
      if (!d.budgetIds.contains(_budgets[i].id)) continue;
      _budgets[i] = _budgets[i].copyWith(
        categoryIds: {..._budgets[i].categoryIds, id},
      );
    }
    for (final before in d.remindersBefore) {
      final i = _reminders.indexWhere((r) => r.id == before.id);
      if (i != -1) _reminders[i] = before;
    }
    // Partners the delete unlinked take their link back; the check below
    // drops it again when the pair no longer holds.
    for (final snap in d.pairPartners) {
      final i = _transactions.indexWhere((t) => t.id == snap.id);
      if (i != -1 && _transactions[i].pairId == null) {
        _transactions[i] = _transactions[i].copyWith(pairId: snap.pairId);
      }
    }
    final filtersChanged = _editSavedFilters((f) {
      final before = d.filtersBefore.where((b) => b.id == f.id).firstOrNull;
      return before == null ? f : f.copyWith(categories: before.categories);
    });
    final favouritesChanged = _editFavourites(
      (f) => d.favouritesBefore.any((b) => b.id == f.id)
          ? f.copyWith(categoryId: id)
          : f,
    );
    _clearOrphanPairs();
    notifyListeners();
    await _persist(
      categories: true,
      rules: true,
      tx: true,
      groups: true,
      budgets: true,
      reminders: true,
      marks: filtersChanged || favouritesChanged,
    );
  }

  // --- Built-in category overrides ------------------------------------------

  bool isBuiltinCategory(String id) => kCategories.any((c) => c.id == id);

  bool isBuiltinOverridden(String id) => builtinOverrides.containsKey(id);

  /// The two "Other" built-ins are the app's hard-coded fallback/remap
  /// targets (deleteCategory, _sanitizeImportedTx, CSV import) — their
  /// direction and non-transfer-ness must never change, or every remap
  /// would mint invariant-breaking rows.
  static bool isFallbackCategory(String id) =>
      id == 'other_expense' || id == 'other_income';

  /// Built-ins whose direction and transfer flag can't be edited: the two
  /// fallbacks, the two To sort placeholders imports land in, and the
  /// categories for money between the user and someone, which must stay
  /// transfers in their direction so none of it counts as income or
  /// spending. Paid for Others could be changed before v2.9.0: a phone or a
  /// backup where it was keeps the change, since undoing it would move that
  /// money in or out of its totals, and may still edit or reset it.
  static bool hasLockedStructure(String id) =>
      isFallbackCategory(id) ||
      isToSortCategory(id) ||
      kPersonCategoryIds.contains(id) ||
      (id == kPaidForOthersCategoryId && canLend);

  /// Whether Paid for Others is money out that is not spending, as built:
  /// what money lent needs.
  static bool get canLend {
    final c = categoryById(kPaidForOthersCategoryId);
    return c.type == TxType.expense && c.isTransfer;
  }

  /// Edits a built-in category — fully: name, icon, colour, AND direction /
  /// transfer-ness (except the two fallback "Other" ids, whose structure is
  /// forced back to the built-in definition). A direction change re-types
  /// the category's existing rows; a category edited out of groupability
  /// (plain income) is detached from groups and budgets — mirroring
  /// [updateCategory] for customs.
  Future<void> overrideBuiltinCategory({
    required String id,
    required String label,
    required IconData icon,
    required Color color,
    TxType? type,
    bool? isTransfer,
  }) async {
    final base = kCategories.firstWhere((c) => c.id == id);
    final structural = !hasLockedStructure(id);
    final updated = TxCategory(
      id: id,
      label: label.trim(),
      type: structural ? (type ?? base.type) : base.type,
      icon: icon,
      color: color,
      isTransfer: structural
          ? (isTransfer ?? base.isTransfer)
          : base.isTransfer,
    );
    final previous = categoryById(id); // override-applied current definition
    var txChanged = previous.type != updated.type
        ? _retypeRows(id, updated.type)
        : false;
    setBuiltinOverrides({...builtinOverrides, id: updated});
    if (_sanitizeSplitsIn(id)) txChanged = true;
    var detached = (groups: false, budgets: false);
    if (!isGroupable(updated)) detached = _detachCategory(id);
    notifyListeners();
    await _persist(
      overrides: true,
      tx: txChanged,
      groups: detached.groups,
      budgets: detached.budgets,
    );
  }

  /// Restores a built-in category's original definition. If the override
  /// had flipped the direction, the category's rows are re-typed back so
  /// the `tx.type == category.type` invariant holds after the reset too.
  Future<void> resetBuiltinCategory(String id) async {
    if (!isBuiltinOverridden(id)) return;
    final previous = categoryById(id);
    final base = kCategories.firstWhere((c) => c.id == id);
    var txChanged = previous.type != base.type
        ? _retypeRows(id, base.type)
        : false;
    setBuiltinOverrides({...builtinOverrides}..remove(id));
    if (_sanitizeSplitsIn(id)) txChanged = true;
    var detached = (groups: false, budgets: false);
    if (!isGroupable(base)) detached = _detachCategory(id);
    notifyListeners();
    await _persist(
      overrides: true,
      tx: txChanged,
      groups: detached.groups,
      budgets: detached.budgets,
    );
  }

  // --- Parent groups ------------------------------------------------------

  List<CategoryGroup> get groups => List.unmodifiable(_groups);

  /// The group a category is assigned to, or null (the "Other" bucket).
  String? groupIdOf(String categoryId) => _groupAssignments[categoryId];

  /// Groups exist for spend analytics: expense categories and transfer
  /// categories (either direction) can be grouped; plain income cannot.
  /// Nor can Borrowed and Paid back, which count in no group or budget.
  bool isGroupable(TxCategory c) =>
      (c.type == TxType.expense || c.isTransfer) &&
      c.id != kBorrowedCategoryId &&
      c.id != kPaidBackCategoryId;

  Future<String> addGroup({required String label, required Color color}) async {
    final id = 'grp_${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';
    _groups.add(CategoryGroup(id: id, label: label.trim(), color: color));
    notifyListeners();
    await _persist(groups: true);
    return id;
  }

  Future<void> updateGroup(CategoryGroup updated) async {
    final i = _groups.indexWhere((g) => g.id == updated.id);
    if (i == -1) return;
    _groups[i] = updated;
    notifyListeners();
    await _persist(groups: true);
  }

  /// Deletes a group; its member categories become ungrouped ("Other").
  /// Budgets are untouched — they reference category ids, not groups.
  ///
  /// Returns what [restoreGroup] needs to undo the delete, or null when no
  /// group had [id].
  Future<DeletedGroup?> deleteGroup(String id) async {
    final index = _groups.indexWhere((g) => g.id == id);
    if (index == -1) return null;
    final snapshot = (
      group: _groups[index],
      index: index,
      memberIds: [
        for (final e in _groupAssignments.entries)
          if (e.value == id) e.key,
      ],
    );
    _groups.removeWhere((g) => g.id == id);
    _groupAssignments.removeWhere((_, gid) => gid == id);
    notifyListeners();
    await _persist(groups: true);
    return snapshot;
  }

  /// The undo half of [deleteGroup]: the group returns at its old position,
  /// with the members that still exist and were not put in another group
  /// meanwhile.
  Future<void> restoreGroup(DeletedGroup d) async {
    if (_groups.any((g) => g.id == d.group.id)) return;
    _groups.insert(d.index.clamp(0, _groups.length), d.group);
    for (final memberId in d.memberIds) {
      if (!allCategories.any((c) => c.id == memberId)) continue;
      if (_groupAssignments.containsKey(memberId)) continue;
      _groupAssignments[memberId] = d.group.id;
    }
    notifyListeners();
    await _persist(groups: true);
  }

  /// Assigns [categoryId] to [groupId]; null unassigns it.
  Future<void> assignCategoryToGroup(String categoryId, String? groupId) async {
    if (groupId == null) {
      if (_groupAssignments.remove(categoryId) == null) return;
    } else {
      if (_groupAssignments[categoryId] == groupId) return;
      _groupAssignments[categoryId] = groupId;
    }
    notifyListeners();
    await _persist(groups: true);
  }

  // --- Spend budgets --------------------------------------------------------

  List<SpendBudget> get budgets => List.unmodifiable(_budgets);

  Future<String> addBudget({
    required String name,
    required double limit,
    required BudgetMode mode,
    required Set<String> categoryIds,
    String? iconKey,
    String? tag,
    DateTimeRange? range,
  }) async {
    final id = 'bud_${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';
    _budgets.add(
      SpendBudget(
        id: id,
        name: name.trim(),
        limit: limit,
        mode: mode,
        categoryIds: {...categoryIds},
        iconKey: iconKey,
        tag: tag,
        range: range,
      ),
    );
    notifyListeners();
    await _persist(budgets: true);
    return id;
  }

  Future<void> updateBudget(SpendBudget updated) async {
    final current = _budgets.where((b) => b.id == updated.id).firstOrNull;
    if (current == null) return;
    // A new limit, mode, set of categories, tag or dates changes what the
    // alerts measure, so they may fire again; a new name or icon does not.
    // Clear the fired-alert marker BEFORE notifying: the budget monitor is
    // a provider listener, so notify-first let it fire against the new
    // limit + old marker, record a level, and then have a later clear
    // erase that record — the identical alert fired again on the next
    // change.
    if (current.limit != updated.limit ||
        current.mode != updated.mode ||
        !setEquals(current.categoryIds, updated.categoryIds) ||
        tagKey(current.tag ?? '') != tagKey(updated.tag ?? '') ||
        current.range != updated.range) {
      final now = DateTime.now();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(budgetAlertKeyFor(current, now));
      await prefs.remove(budgetAlertKeyFor(updated, now));
    }
    // Re-lookup AFTER the awaits: an index captured before them could point
    // at a different (or removed) budget if a delete/clear/import landed in
    // the gap — writing through the stale index silently overwrote a
    // still-live budget and persisted it.
    final i = _budgets.indexWhere((b) => b.id == updated.id);
    if (i == -1) return;
    _budgets[i] = updated;
    notifyListeners();
    await _persist(budgets: true);
  }

  /// Returns what [restoreBudget] needs to undo the delete, or null when no
  /// budget had [id]. The fired-alert marker is captured as its exact key and
  /// level so the undo can put back the same record, not a recomputed one.
  Future<DeletedBudget?> deleteBudget(String id) async {
    // Gone from the list before any await: a budget still listed with its
    // marker already cleared would let the budget monitor re-send its
    // alerts, and a second tap in the gap would find nothing to undo.
    final i = _budgets.indexWhere((b) => b.id == id);
    if (i == -1) return null;
    final budget = _budgets.removeAt(i);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final alertKey = budgetAlertKeyFor(budget, DateTime.now());
    final alertLevel = prefs.getInt(alertKey);
    await prefs.remove(alertKey);
    await _persist(budgets: true);
    return (
      budget: budget,
      index: i,
      alertKey: alertKey,
      alertLevel: alertLevel,
    );
  }

  /// The undo half of [deleteBudget]: the budget returns with its id at its
  /// old list position, and its fired-alert marker comes back so the 80/90/
  /// over alerts already sent this month do not fire a second time.
  Future<void> restoreBudget(DeletedBudget d) async {
    if (_budgets.any((b) => b.id == d.budget.id)) return;
    // Marker BEFORE the budget reappears: the budget monitor is a provider
    // listener, and seeing the budget without its marker would re-fire the
    // alerts. A marker from a month that has since ended is dropped rather
    // than written, since the new month's alerts have not fired yet.
    if (d.alertLevel != null &&
        d.alertKey == budgetAlertKeyFor(d.budget, DateTime.now())) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(d.alertKey, d.alertLevel!);
    }
    // Re-check after the awaits: a same-id budget may have landed in the gap.
    if (_budgets.any((b) => b.id == d.budget.id)) return;
    _budgets.insert(d.index.clamp(0, _budgets.length), d.budget);
    notifyListeners();
    await _persist(budgets: true);
  }

  // --- Merchant aliases -----------------------------------------------------

  /// identity → display name, see [merchantIdentityOf].
  Map<String, String> get merchantAliases => Map.unmodifiable(_merchantAliases);

  /// The user's name for a merchant identity, or null. Passed as the `alias`
  /// lookup to `topMerchants`/`detectRecurring`/`merchantDisplayLabel`.
  String? merchantAlias(String identity) => _merchantAliases[identity];

  /// [t]'s merchant as the app names it, the user's alias first, or null
  /// when the row names none ([merchantLabelOrNull]). Cached per row until
  /// the next change: list rows ask on every rebuild, and the merchant is
  /// read with an uncached regex.
  String? merchantLabelFor(Tx t) {
    final cache = _d.merchantLabels;
    if (cache.containsKey(t)) return cache[t];
    return cache[t] = merchantLabelOrNull(t, alias: merchantAlias);
  }

  /// [merchantAlias] resolved from a row.
  String? merchantAliasFor(Tx t) {
    final identity = merchantIdentityOf(t);
    return identity == null ? null : _merchantAliases[identity];
  }

  /// What [t]'s list row leads with ([rowTitleOf]), the user's alias first;
  /// null when the row names none and shows its category instead. Cached per
  /// row until the next change, as [merchantLabelFor] is. The ledger, the
  /// review sheet and the Classify results all name rows through this.
  String? rowTitleFor(Tx t) {
    final cache = _d.rowTitles;
    if (cache.containsKey(t)) return cache[t];
    return cache[t] = rowTitleOf(t, alias: merchantAlias);
  }

  /// The Add sheet's Paid to suggestions for [type]: newest first, at most
  /// [kRecentPayeeLimit], distinct ignoring case, from confirmed
  /// non-transfer rows: manual ones, and imported ones given a payee. A
  /// manual row with no payee offers its note's first line when the note
  /// names a merchant and fits [kMaxPayeeLength], so repeat payees from
  /// before Paid to existed show at once.
  List<String> recentPayees(TxType type) => _d.recentPayees[type] ??= () {
    final out = <String>[];
    final seen = <String>{};
    for (final t in transactions) {
      // A card EMI's charges row names no payee the user would type.
      if ((t.source != TxSource.manual && t.payee.trim().isEmpty) ||
          t.type != type ||
          t.emiPlanId != null ||
          isTransferCategory(t.categoryId)) {
        continue;
      }
      var name = t.payee.trim();
      if (name.isEmpty && merchantIdentityOf(t) != null) {
        final line = noteFirstLine(t.note);
        if (line.characters.length <= kMaxPayeeLength) name = line;
      }
      if (name.isEmpty || !seen.add(name.toLowerCase())) continue;
      out.add(name);
      if (out.length == kRecentPayeeLimit) break;
    }
    return List<String>.unmodifiable(out);
  }();

  /// Sets (or, with a null/blank [name], removes) the alias for [identity].
  Future<void> setMerchantAlias(String identity, String? name) async {
    final trimmed = name?.trim() ?? '';
    final changed = trimmed.isEmpty
        ? _merchantAliases.remove(identity) != null
        : _merchantAliases[identity] != trimmed;
    if (!changed) return;
    if (trimmed.isNotEmpty) _merchantAliases[identity] = trimmed;
    notifyListeners();
    await _persist(aliases: true);
  }

  // --- Manual reminders -----------------------------------------------------

  List<Reminder> get reminders => List.unmodifiable(_reminders);

  Future<String> addReminder({
    required String name,
    required int dayOfMonth,
    double? expectedAmount,
    required String categoryId,
    SubscriptionCycle cycle = SubscriptionCycle.monthly,
    int? anchorMonth,
    bool autoAdd = false,
    String? accountId,
    String? onDate,
  }) async {
    final now = DateTime.now();
    final id = 'rem_${now.microsecondsSinceEpoch}_${_idSeq++}';
    _reminders.add(
      Reminder(
        id: id,
        name: name.trim(),
        dayOfMonth: dayOfMonth.clamp(1, 31),
        expectedAmount:
            expectedAmount != null &&
                expectedAmount.isFinite &&
                expectedAmount > 0
            ? expectedAmount
            : null,
        categoryId: categoryId,
        cycle: cycle,
        anchorMonth: (anchorMonth ?? now.month).clamp(1, 12),
        autoAdd: autoAdd,
        accountId: accountId,
        autoSince: autoAdd ? _dayKey(now) : null,
        createdOn: _dayKey(now),
        onDate: onDate,
      ),
    );
    _sanitizeReminders();
    notifyListeners();
    await _persist(reminders: true);
    return id;
  }

  Future<void> updateReminder(Reminder updated) async {
    final i = _reminders.indexWhere((r) => r.id == updated.id);
    if (i == -1) return;
    // Switching Add it for me on starts it from today: earlier months are
    // never back-filled, even when it was on once before.
    _reminders[i] = !_reminders[i].autoAdd && updated.autoAdd
        ? updated.copyWith(autoSince: _dayKey(DateTime.now()))
        : updated;
    _sanitizeReminders();
    notifyListeners();
    await _persist(reminders: true);
  }

  Future<void> deleteReminder(String id) async {
    final before = _reminders.length;
    _reminders.removeWhere((r) => r.id == id);
    if (_reminders.length == before) return;
    notifyListeners();
    await _persist(reminders: true);
  }

  /// Undo half of [deleteReminder]: puts the captured reminder back, at
  /// [index] (its old list position) when given, otherwise at the end.
  Future<void> restoreReminder(Reminder r, {int? index}) async {
    if (_reminders.any((x) => x.id == r.id)) return;
    if (index == null) {
      _reminders.add(r);
    } else {
      _reminders.insert(index.clamp(0, _reminders.length), r);
    }
    notifyListeners();
    await _persist(reminders: true);
  }

  /// Records the occurrence due on [due] as paid, so the reminder skips to
  /// the following month (see reminderNextDue). Only ever forward: marking
  /// an earlier occurrence after a later one changes nothing.
  Future<void> markReminderPaid(String id, DateTime due) async {
    final i = _reminders.indexWhere((r) => r.id == id);
    if (i == -1) return;
    final key = monthKey(due);
    final was = _reminders[i].lastPaidMonth;
    if (was != null && was.compareTo(key) >= 0) return;
    _reminders[i] = _reminders[i].copyWith(lastPaidMonth: key);
    notifyListeners();
    await _persist(reminders: true);
  }

  /// Undo of a [markReminderPaid] that set [marked]: back to [previous],
  /// but only while [marked] is still the mark. A payment alert that moved
  /// it on since is kept.
  Future<void> undoReminderPaid(
    String id, {
    required String marked,
    required String? previous,
  }) async {
    final i = _reminders.indexWhere((r) => r.id == id);
    if (i == -1 || _reminders[i].lastPaidMonth != marked) return;
    _reminders[i] = previous == null
        ? _reminders[i].copyWith(clearLastPaidMonth: true)
        : _reminders[i].copyWith(lastPaidMonth: previous);
    notifyListeners();
    await _persist(reminders: true);
  }

  /// The due date ([_dayKey] form) a detected payment was marked paid
  /// through, or null.
  String? patternPaidThrough(String key) => _patternPaid[key];

  /// Marks a detected payment's occurrence due on [due] paid by hand: its
  /// alert never came. That occurrence stops being due; the next payment
  /// moves the pattern past it.
  /// Only ever forward, like [markReminderPaid].
  Future<void> markPatternPaid(String key, DateTime due) async {
    final day = _dayKey(due);
    final was = _patternPaid[key];
    if (was != null && was.compareTo(day) >= 0) return;
    _patternPaid[key] = day;
    notifyListeners();
    await _persist(marks: true);
  }

  /// Undo of [markPatternPaid]: puts back [previous] (null: no mark), but
  /// only while [marked] (the date it set) is still the mark.
  Future<void> restorePatternPaid(
    String key,
    String? previous, {
    String? marked,
  }) async {
    if (marked != null && _patternPaid[key] != marked) return;
    if (previous == null) {
      _patternPaid.remove(key);
    } else {
      _patternPaid[key] = previous;
    }
    notifyListeners();
    await _persist(marks: true);
  }

  /// An Add it for me occurrence paid early: records its expense dated
  /// [paidOn] and marks the occurrence due on [due] done, so the due day
  /// adds nothing. (Marking it paid alone would leave the expense out.)
  /// Returns the new row's id, or null when the reminder is gone or has no
  /// amount.
  Future<String?> addReminderPaymentNow(
    String id,
    DateTime due,
    DateTime paidOn,
  ) async {
    final i = _reminders.indexWhere((r) => r.id == id);
    if (i == -1) return null;
    final r = _reminders[i];
    final amount = r.expectedAmount;
    if (amount == null) return null;
    final txId = _newId();
    _transactions.add(
      Tx(
        id: txId,
        type: TxType.expense,
        categoryId: r.categoryId,
        amount: amount,
        note: r.name,
        date: paidOn,
      ),
    );
    final ai = r.accountId == null
        ? -1
        : _accounts.indexWhere((a) => a.id == r.accountId && !a.isWallet);
    final accounts = ai != -1 && _assignInPlace(_transactions.length - 1, ai);
    final key = monthKey(due);
    final was = r.lastPaidMonth;
    if (was == null || key.compareTo(was) > 0) {
      _reminders[i] = r.copyWith(lastPaidMonth: key);
    }
    notifyListeners();
    await _persist(
      tx: true,
      accounts: accounts,
      reminders: true,
      accountsFirst: true,
    );
    return txId;
  }

  /// The lasting way back from a paid mark, after its toast is gone: steps
  /// [Reminder.lastPaidMonth] back one period, so the occurrence it last
  /// covered is due again. A one-time reminder loses the mark entirely.
  Future<void> unmarkLatestReminderPaid(String id) async {
    final i = _reminders.indexWhere((r) => r.id == id);
    if (i == -1) return;
    final r = _reminders[i];
    final paid = DateTime.tryParse('${r.lastPaidMonth ?? ''}-01');
    if (paid == null) return;
    _reminders[i] = r.isOnce
        ? r.copyWith(clearLastPaidMonth: true)
        : r.copyWith(
            lastPaidMonth: monthKey(
              DateTime(paid.year, paid.month - r.cycle.months),
            ),
          );
    notifyListeners();
    await _persist(reminders: true);
  }

  /// Undo half of [markReminderPaid].
  Future<void> clearReminderPaid(String id) async {
    final i = _reminders.indexWhere((r) => r.id == id);
    if (i == -1 || _reminders[i].lastPaidMonth == null) return;
    _reminders[i] = _reminders[i].copyWith(clearLastPaidMonth: true);
    notifyListeners();
    await _persist(reminders: true);
  }

  /// A reminder is a bill (any expense-typed category) or money expected in
  /// ([reminderIsIncome]: an income category that is not a transfer). An
  /// unknown category (deleted) falls back to "Other" expense, an income
  /// transfer to "Other" income so money in stays money in. Returns whether
  /// anything changed.
  bool _sanitizeReminders() {
    var changed = false;
    for (var i = 0; i < _reminders.length; i++) {
      var r = _reminders[i];
      final known = allCategories.any((c) => c.id == r.categoryId);
      if (!known) {
        r = r.copyWith(categoryId: 'other_expense');
      } else if (categoryById(r.categoryId).type != TxType.expense &&
          !reminderIsIncome(r)) {
        r = r.copyWith(categoryId: 'other_income');
      }
      // A deleted account: the added expenses then go on no account. Not
      // while the accounts failed to load: they only look deleted.
      final account = r.accountId;
      // A wallet too: its rows count only when turned on, so bills added
      // there would go quietly missing from spend.
      if (account != null &&
          _loadedWhole('accounts') &&
          !_accounts.any((a) => a.id == account && !a.isWallet)) {
        r = r.copyWith(clearAccountId: true);
      }
      if (!identical(r, _reminders[i])) {
        _reminders[i] = r;
        changed = true;
      }
    }
    return changed;
  }

  /// `yyyy-MM-dd` of [d]'s calendar date, for [Reminder.autoSince].
  static String _dayKey(DateTime d) =>
      '${monthKey(d)}-${d.day.toString().padLeft(2, '0')}';

  /// Adds the expense for every due occurrence of each Add it for me
  /// reminder up to today that is not recorded yet, and marks each one paid.
  /// Runs on launch, on resume and in background imports; a second call the
  /// same day adds nothing. A reminder set to a closed account adds nothing
  /// and stays due while it is closed; the first run after a reopen adds
  /// what fell due meanwhile. Returns the ids of the rows it added.
  Future<List<String>> postDueReminders(DateTime now) async {
    final today = DateTime(now.year, now.month, now.day);
    final added = <String>[];
    var accountsTouched = false;
    for (var i = 0; i < _reminders.length; i++) {
      var r = _reminders[i];
      final amount = r.expectedAmount;
      if (!r.autoAdd || amount == null || reminderIsIncome(r)) continue;
      final accountId = r.accountId;
      if (accountId != null && accountById(accountId)?.isClosed == true) {
        continue;
      }
      final since = DateTime.tryParse(r.autoSince ?? '');
      if (since == null) continue;
      var from = DateTime(since.year, since.month, since.day);
      // Everything up to the end of the month last recorded is done. By
      // month, not by that month's occurrence: after a change of cycle or
      // due month the recorded month may not be on the schedule any more,
      // and walking back from autoSince would add old periods again.
      final paid = DateTime.tryParse('${r.lastPaidMonth ?? ''}-01');
      if (paid != null) {
        final after = DateTime(paid.year, paid.month + 1);
        if (after.isAfter(from)) from = after;
      }
      for (final due in reminderDueDatesBetween(r, from, today)) {
        final id = _newId();
        _transactions.add(
          Tx(
            id: id,
            type: TxType.expense,
            categoryId: r.categoryId,
            amount: amount,
            note: r.name,
            date: due,
          ),
        );
        final ai = r.accountId == null
            ? -1
            : _accounts.indexWhere((a) => a.id == r.accountId && !a.isWallet);
        if (ai != -1 && _assignInPlace(_transactions.length - 1, ai)) {
          accountsTouched = true;
        }
        added.add(id);
        r = r.copyWith(lastPaidMonth: monthKey(due));
      }
      _reminders[i] = r;
    }
    if (added.isEmpty) return added;
    notifyListeners();
    await _persist(
      tx: true,
      accounts: accountsTouched,
      reminders: true,
      accountsFirst: true,
    );
    return added;
  }

  /// Records each card EMI bill's interest, fee and GST as spending: one
  /// row on the card, on the bill's date, marked with [Tx.emiPlanId], for
  /// each bill [EmiPlan.billsToCharge] names: dated today or earlier, on
  /// or after the setup day, in a calendar month after
  /// [EmiPlan.chargedThrough]. That date then moves to the bill's, so a
  /// second run, or a row the user deleted, adds nothing, whatever later
  /// edits do to the schedule. A bill the card already holds a charges row
  /// for on its date gets no second one: a row of this plan, or of a plan
  /// gone from every card with the same amount to the paisa (a plan made
  /// again). A closed card's bills wait, unmarked, until it is reopened. Runs
  /// where Add it for me reminders post ([postDueReminders]) and after a
  /// plan is saved. Returns the ids of the rows it added.
  Future<List<String>> postDueEmiCharges(DateTime now) async {
    final added = <String>[];
    var changed = false;
    final livePlans = {
      for (final a in _accounts)
        for (final p in a.emiPlans) p.id,
    };
    String dayKey(String? cardId, DateTime d) =>
        '$cardId|${d.year}-${d.month}-${d.day}';
    // The charges rows already there, by card and date.
    final recorded = <String, List<Tx>>{};
    for (final t in _transactions) {
      if (t.emiPlanId == null) continue;
      (recorded[dayKey(_keyIndex[t.acctKey], t.date)] ??= []).add(t);
    }
    bool alreadyThere(String cardId, EmiPlan p, DateTime d, double amount) =>
        (recorded[dayKey(cardId, d)] ?? const <Tx>[]).any(
          (t) =>
              t.emiPlanId == p.id ||
              (!livePlans.contains(t.emiPlanId) &&
                  (t.amount * 100).round() == (amount * 100).round()),
        );
    for (var ai = 0; ai < _accounts.length; ai++) {
      final card = _accounts[ai];
      // A closed card's plans wait, their bills not marked charged: on
      // Reopen the months it was closed are added, dated on their bills.
      if (!card.isCard || card.isClosed || card.emiPlans.isEmpty) continue;
      var plansChanged = false;
      final plans = <EmiPlan>[];
      for (final p in card.emiPlans) {
        final due = p.billsToCharge(now);
        if (due.isEmpty) {
          plans.add(p);
          continue;
        }
        for (final bill in due) {
          final amount = _paise(bill.charges);
          // A no-cost EMI's bills have nothing to record, and a bill
          // already recorded (a plan made again, a merge) is not twice.
          if (amount < 0.01 || alreadyThere(card.id, p, bill.date, amount)) {
            continue;
          }
          final id = _newId();
          _transactions.add(
            Tx(
              id: id,
              type: TxType.expense,
              categoryId: kEmiChargesCategoryId,
              amount: amount,
              note: emiChargesNote(bill),
              payee: emiChargesPayee(p),
              date: bill.date,
              emiPlanId: p.id,
            ),
          );
          _assignInPlace(_transactions.length - 1, ai);
          (recorded[dayKey(card.id, bill.date)] ??= []).add(_transactions.last);
          added.add(id);
        }
        plans.add(p.copyWith(chargedThrough: due.last.date));
        plansChanged = true;
      }
      if (!plansChanged) continue;
      // After the rows: assigning them gave the card their keys.
      _accounts[ai] = _accounts[ai].copyWith(
        emiPlans: List.unmodifiable(plans),
      );
      changed = true;
    }
    if (!changed) return added;
    notifyListeners();
    await _persist(tx: added.isNotEmpty, accounts: true, accountsFirst: true);
    return added;
  }

  /// Marks a plain reminder paid when one of [rows] is its payment: money
  /// out of the same amount (to the rupee) dated from 15 days before to 7
  /// days after a due date not yet marked. Each row pays at most one
  /// reminder: one due from 3 days after it to 7 before (the window older
  /// builds used) ahead of one paid further ahead, then the nearest. A row
  /// typed in by hand must also share the reminder's category: a ₹499
  /// grocery bill is not the ₹499 broadband. Add it for me reminders never
  /// match: they add their own row, and a match would count a cash bill
  /// twice. Nor do income reminders: money out is not a salary in. On a
  /// reminder with a history (a mark, or a created date), a
  /// match more than 3 days before its due date also needs the occurrence
  /// before it done. Rows go oldest first: a scan reads the inbox newest
  /// first, and last month's bill must be marked before this month's early
  /// payment is checked against it.
  /// [replay] is the load-time rescan of rows already seen: it only looks
  /// for early payments older builds missed, and skips rows an Add it for
  /// me reminder recorded and rows that reach an occurrence already marked.
  /// A pending row pays nothing until it is confirmed. Each mark is
  /// recorded in [_reminderMarks].
  /// Returns whether any reminder changed; the caller persists.
  bool _markRemindersPaidBy(Iterable<Tx> rows, {bool replay = false}) {
    var changed = false;
    final ordered = rows.toList()..sort((a, b) => a.date.compareTo(b.date));
    // A split payment pays as one, at its total, through the row holding
    // the alert (its anchor); its other parts pay nothing.
    Map<String, ({Tx anchor, double total})>? splits;
    for (final row in ordered) {
      // A card EMI's charges row pays no reminder: it is the app's own.
      // Nor does money lent or paid back, or what someone else paid.
      if (row.type != TxType.expense ||
          row.isMoneyToPerson ||
          row.isFriendPaid ||
          row.suspectedSpam ||
          row.pending ||
          row.emiPlanId != null) {
        continue;
      }
      var t = row;
      final sid = row.splitId;
      if (sid != null) {
        splits ??= _splitAnchorsAndTotals();
        final s = splits[sid];
        if (s != null) {
          if (s.anchor.id != row.id) continue;
          t = row.copyWith(amount: s.total);
        }
      }
      // A row an Add it for me reminder recorded is that reminder's own.
      if (replay &&
          _reminders.any(
            (r) =>
                r.autoAdd &&
                r.name == t.note &&
                (t.amount - (r.expectedAmount ?? double.nan)).abs() < 1,
          )) {
        continue;
      }
      final day = DateTime(t.date.year, t.date.month, t.date.day);
      var best = -1;
      var bestEarly = false;
      var bestGap = 0;
      DateTime? bestDue;
      var paidAlready = false;
      final earlyFrom = addCalendarDays(day, 3);
      for (var i = 0; i < _reminders.length; i++) {
        final r = _reminders[i];
        final expected = r.expectedAmount;
        // Money out never pays a salary in.
        if (r.autoAdd || expected == null || reminderIsIncome(r)) continue;
        if ((t.amount - expected).abs() >= 1) continue;
        if (t.source == TxSource.manual && t.categoryId != r.categoryId) {
          continue;
        }
        // Every occurrence the row can pay: due 7 days before it to 15
        // after (a day-31 bill paid on the 2nd, or one paid when it
        // arrives). Only forward of the mark, so a backfill of old alerts
        // never reopens this month.
        final was = r.lastPaidMonth;
        for (final due in reminderDueDatesBetween(
          r,
          addCalendarDays(day, -kReminderGraceDays),
          addCalendarDays(day, kReminderEarlyPayDays),
        )) {
          if (was != null && monthKey(due).compareTo(was) <= 0) {
            paidAlready = true;
            continue;
          }
          final early = due.isAfter(earlyFrom);
          // The rescan only looks for what older builds missed; the rest
          // they matched, or the user cleared.
          if (replay && !early) continue;
          // More than 3 days ahead, only once the occurrence before is
          // done: a bill paid 16 days late is that bill, not next month's
          // paid early. A reminder with no mark and no created date has no
          // such history to check.
          if (early && (was != null || r.createdOn != null)) {
            final before = reminderDueDatesBetween(
              r,
              DateTime(due.year, due.month - r.cycle.months),
              addCalendarDays(due, -1),
            );
            if (before.isNotEmpty && !reminderOccurrenceDone(r, before.last)) {
              continue;
            }
          }
          final gap = calendarDaysBetween(due, day).abs();
          if (best == -1 ||
              (bestEarly && !early) ||
              (bestEarly == early && gap < bestGap)) {
            best = i;
            bestEarly = early;
            bestGap = gap;
            bestDue = due;
          }
        }
      }
      // Replayed, a row that reaches a marked occurrence most likely paid
      // it already: it must not go on to pay a second reminder.
      if (best == -1 || (replay && paidAlready)) continue;
      final marked = monthKey(bestDue!);
      _reminderMarks[t.id] = (
        reminderId: _reminders[best].id,
        prior: _reminders[best].lastPaidMonth,
        marked: marked,
      );
      _reminders[best] = _reminders[best].copyWith(lastPaidMonth: marked);
      changed = true;
    }
    return changed;
  }

  /// Takes back the paid mark each row in [ids] set ([_reminderMarks]):
  /// the row is gone or back in review. Only while the reminder still
  /// holds that mark; a later payment or a hand mark that moved it on is
  /// kept. The record stays, so [_remarkRemindersPaidBy] can put the mark
  /// back on Undo. Returns whether any reminder changed; the caller
  /// persists.
  bool _unmarkRemindersPaidBy(Iterable<String> ids) {
    var changed = false;
    // The latest mark first: each puts back what the one before it set.
    final marks = [for (final id in ids) ?_reminderMarks[id]]
      ..sort((a, b) => b.marked.compareTo(a.marked));
    for (final m in marks) {
      final i = _reminders.indexWhere((r) => r.id == m.reminderId);
      if (i == -1 || _reminders[i].lastPaidMonth != m.marked) continue;
      final prior = m.prior;
      _reminders[i] = prior == null
          ? _reminders[i].copyWith(clearLastPaidMonth: true)
          : _reminders[i].copyWith(lastPaidMonth: prior);
      changed = true;
    }
    return changed;
  }

  /// Puts back the paid mark each confirmed row in [rows] had set before
  /// [_unmarkRemindersPaidBy] took it back, while the reminder still holds
  /// the value from before the mark. Pending rows are taken back instead.
  /// Returns whether any reminder changed; the caller persists.
  bool _remarkRemindersPaidBy(Iterable<Tx> rows) {
    var changed = false;
    final back = <String>[];
    // The earliest mark first: each builds on the one before it, whatever
    // the order of the rows.
    final marks = [
      for (final t in rows)
        if (!t.pending) ?_reminderMarks[t.id],
    ]..sort((a, b) => a.marked.compareTo(b.marked));
    for (final t in rows) {
      if (t.pending) back.add(t.id);
    }
    for (final m in marks) {
      final i = _reminders.indexWhere((r) => r.id == m.reminderId);
      if (i == -1 || _reminders[i].lastPaidMonth != m.prior) continue;
      _reminders[i] = _reminders[i].copyWith(lastPaidMonth: m.marked);
      changed = true;
    }
    return _unmarkRemindersPaidBy(back) || changed;
  }

  /// Removes [id] from the group-assignment map and every budget's category
  /// set — called when a category disappears or stops being groupable.
  /// Returns which blobs changed so the caller persists only those.
  ({bool groups, bool budgets}) _detachCategory(String id) {
    final hadGroup = _groupAssignments.remove(id) != null;
    var budgetsChanged = false;
    for (var i = 0; i < _budgets.length; i++) {
      if (!_budgets[i].categoryIds.contains(id)) continue;
      _budgets[i] = _budgets[i].copyWith(
        categoryIds: {..._budgets[i].categoryIds}..remove(id),
      );
      budgetsChanged = true;
    }
    return (groups: hadGroup, budgets: budgetsChanged);
  }

  // --- Import rules -----------------------------------------------------

  /// Adds the built-in keyword classifications as editable rules, skipping
  /// patterns the user already has. Appended after any existing user rules
  /// so user rules keep priority (first match wins). Called from first-run
  /// seeding in [load] and from [clearAll] with `includeConfig`.
  ///
  /// A built-in is skipped when a rule with the same normalized pattern is a
  /// spam rule or targets the built-in's direction: a user's opposite
  /// direction twin ("swiggy" as income) must not keep the built-in out, or
  /// the rule pair splits. A rule already holding the built-in's id also
  /// skips it, so two rules never share an id.
  void _seedDefaultRules() {
    kDefaultKeywordCategories.forEach((pattern, categoryId) {
      final id = 'builtin_${pattern.replaceAll(' ', '_')}';
      final norm = normalizedRulePattern(pattern);
      final type = categoryById(categoryId).type;
      final taken = _rules.any(
        (r) =>
            r.id == id ||
            (normalizedRulePattern(r.pattern) == norm &&
                (r.isSpamRule || categoryById(r.categoryId).type == type)),
      );
      if (taken) return;
      _rules.add(
        ClassifierRule(id: id, pattern: pattern, categoryId: categoryId),
      );
    });
  }

  /// The starter Needs/Wants parent groups with their default assignments.
  void _seedDefaultGroups() {
    _groups.addAll(const [
      CategoryGroup(id: 'grp_needs', label: 'Needs', color: FigmaPalette.blue),
      CategoryGroup(
        id: 'grp_wants',
        label: 'Wants',
        color: FigmaPalette.purple,
      ),
    ]);
    _groupAssignments.addAll(const {
      'food': 'grp_needs',
      'transport': 'grp_needs',
      'bills': 'grp_needs',
      kFeesCategoryId: 'grp_needs',
      'health': 'grp_needs',
      'education': 'grp_needs',
      'shopping': 'grp_wants',
      'entertainment': 'grp_wants',
    });
  }

  static String _importRuleSlug(String pattern) =>
      pattern.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

  static String _builtinImportRuleId(String pattern, ImportRuleKind kind) =>
      'builtin_${kind == ImportRuleKind.ignore ? 'ignore' : 'spam'}'
      '_${_importRuleSlug(pattern)}';

  /// Adds any built-in ignore/spam rules not already present (matched by id).
  void _seedDefaultImportRules() {
    final existingIds = _importRules.map((r) => r.id).toSet();
    void seed(List<String> patterns, ImportRuleKind kind) {
      for (final pattern in patterns) {
        final id = _builtinImportRuleId(pattern, kind);
        if (existingIds.contains(id)) continue;
        _importRules.add(ImportRule(id: id, pattern: pattern, kind: kind));
      }
    }

    seed(kDefaultIgnorePhrases, ImportRuleKind.ignore);
    seed(kDefaultSpamSignals, ImportRuleKind.spamSignal);
  }

  /// Hands the [ImportRuleKind.bankSender] and [ImportRuleKind.notBankSender]
  /// codes to the parser, which every import path and Test a message read.
  void _syncSenderLists() => SmsTxnParser.setUserSenders(
    banks: [
      for (final r in _importRules)
        if (r.kind == ImportRuleKind.bankSender) r.pattern,
    ],
    notBanks: [
      for (final r in _importRules)
        if (r.kind == ImportRuleKind.notBankSender) r.pattern,
    ],
  );

  /// Imports from DLT sender [code] as a bank from now on ([bank]), or
  /// never suggests it again. Replaces an earlier choice for the code.
  Future<void> chooseSender(String code, {required bool bank}) async {
    final c = code.trim().toUpperCase();
    _dropSenderChoice(c);
    _importRules.insert(
      0,
      ImportRule(
        id: _newId(),
        pattern: c,
        kind: bank ? ImportRuleKind.bankSender : ImportRuleKind.notBankSender,
      ),
    );
    notifyListeners();
    await _persist(importRules: true);
  }

  /// Forgets the choice for [code], so it is suggested again (the undo of
  /// "Not a bank").
  Future<void> clearSenderChoice(String code) async {
    if (!_dropSenderChoice(code.trim().toUpperCase())) return;
    notifyListeners();
    await _persist(importRules: true);
  }

  bool _dropSenderChoice(String code) {
    final before = _importRules.length;
    _importRules.removeWhere(
      (r) =>
          (r.kind == ImportRuleKind.bankSender ||
              r.kind == ImportRuleKind.notBankSender) &&
          r.pattern.toUpperCase() == code,
    );
    return _importRules.length != before;
  }

  /// Import rules only gate future scans — no retroactive application.
  Future<void> addImportRule(String pattern, ImportRuleKind kind) async {
    _importRules.insert(
      0,
      ImportRule(id: _newId(), pattern: pattern.trim(), kind: kind),
    );
    notifyListeners();
    await _persist(importRules: true);
  }

  Future<void> updateImportRule(ImportRule updated) async {
    final i = _importRules.indexWhere((r) => r.id == updated.id);
    if (i == -1) return;
    _importRules[i] = updated;
    notifyListeners();
    await _persist(importRules: true);
  }

  Future<void> deleteImportRule(String id) async {
    _importRules.removeWhere((r) => r.id == id);
    notifyListeners();
    await _persist(importRules: true);
  }

  /// The undo half of [deleteImportRule]; [index] restores the old position
  /// for the same priority reason as [restoreRule].
  Future<void> restoreImportRule(ImportRule rule, int index) async {
    if (_importRules.any((r) => r.id == rule.id)) return;
    _importRules.insert(index.clamp(0, _importRules.length), rule);
    notifyListeners();
    await _persist(importRules: true);
  }

  /// Re-adds deleted built-ins and resets edited ones to their default
  /// pattern/kind. User-created rules are left untouched.
  Future<void> restoreDefaultImportRules() async {
    _importRules.removeWhere((r) => r.isBuiltIn);
    _seedDefaultImportRules();
    notifyListeners();
    await _persist(importRules: true);
  }

  // --- Accounts -------------------------------------------------------------

  /// acctKey → accountId, rebuilt on any account mutation.
  final Map<String, String> _keyIndex = {};

  void _rebuildKeyIndex() {
    _keyIndex.clear();
    for (final a in _accounts) {
      for (final k in a.keys) {
        _keyIndex[k] = a.id;
      }
    }
  }

  /// accountId → account. Cache-scoped rather than a long-lived field: account
  /// edits replace the `Account` object in `_accounts`, so a persistent map
  /// would silently hand out stale copies. This one dies with every notify.
  ///
  /// Resolving an account used to be a linear scan of `_accounts`, which the
  /// transaction filter performs once *per transaction*.
  Map<String, Account> get _accountsById =>
      _d.accountById ??= {for (final a in _accounts) a.id: a};

  /// Creates an account owning [key] if none does yet. Card-ness only sets the
  /// type at creation — an existing account keeps whatever the user set.
  ///
  /// A debit-card key ([isDebitCard]) makes a Debit card. With [autoLink] it
  /// draws from the one open bank account on the same bank code
  /// ([_soleBankFor]); with none or several it stays unlinked and its tile
  /// asks.
  void _ensureAccount(
    String key, {
    required bool isCard,
    bool isDebitCard = false,
    bool autoLink = true,
  }) {
    if (_keyIndex.containsKey(key) || _setAsideKeys.contains(key)) return;
    final parts = key.split(':');
    final bankCode = parts.first;
    final last4 = parts.length > 1 ? parts.last : '';
    final debit = !isCard && isDebitCard;
    final acc = Account(
      id: _newAccountId(),
      name: Account.defaultName(bankCode, last4),
      type: isCard
          ? AccountType.creditCard
          : debit
          ? AccountType.debitCard
          : AccountType.bank,
      keys: {key},
      linkedAccountId: debit && autoLink ? _soleBankFor({bankCode}) : null,
    );
    _accounts.add(acc);
    _keyIndex[key] = acc.id;
  }

  /// The id of the one open bank account holding a number on a bank code in
  /// [codes] that is not emptied, or null when none or several do (or
  /// [codes] names more than one bank). [excluding] leaves accounts out.
  /// Reads the ledger itself, not the derived caches: it runs mid-import
  /// and mid-load, while those may predate the rows just added.
  String? _soleBankFor(Set<String> codes, {Set<String> excluding = const {}}) {
    // With an account set aside, which one is the sole bank is not known.
    if (codes.length != 1 || _setAsideAccounts.isNotEmpty) return null;
    final code = codes.single;
    String? found;
    for (final b in _accounts) {
      if (b.type != AccountType.bank ||
          b.isClosed ||
          excluding.contains(b.id) ||
          !b.keys.any((k) => k.split(':').first == code) ||
          _emptiedNow(b)) {
        continue;
      }
      if (found != null) return null;
      found = b.id;
    }
    return found;
  }

  /// [isOrphanedAccount] read from the ledger directly, pending rows
  /// included: SMS numbers, and no row on them or on its linked cards.
  bool _emptiedNow(Account b) {
    if (!b.keys.any(
      (k) => !k.startsWith('manual:') && !b.linkedByHand.contains(k),
    )) {
      return false;
    }
    final keys = {
      ...b.keys,
      for (final c in _accounts)
        if (c.isDebitCard && c.linkedAccountId == b.id) ...c.keys,
    };
    return !_transactions.any(
      (t) => t.acctKey != null && keys.contains(t.acctKey),
    );
  }

  /// The one-time 1.41.0 pass: a Bank account whose numbers all came from
  /// SMS, and whose every SMS row with a stored body names a debit card on
  /// that row's number, becomes a Debit card. It draws from the one open
  /// bank account on its bank code ([_soleBankFor]), but only when none of
  /// its rows has a twin on that bank (same type and amount within 3
  /// minutes): a card alert and an account alert already in the ledger for
  /// one spend would lower the bank twice, so such a card stays unlinked
  /// and its tile asks. Rows are never changed. True when an account did.
  bool _detectDebitCards() {
    final rowsByKey = <String, List<Tx>>{};
    for (final t in _transactions) {
      final k = t.acctKey;
      if (k != null) (rowsByKey[k] ??= []).add(t);
    }
    final converting = <String>{};
    for (final a in _accounts) {
      if (a.type != AccountType.bank || a.isClosed || a.keys.isEmpty) continue;
      if (a.keys.any(
        (k) => k.startsWith('manual:') || a.linkedByHand.contains(k),
      )) {
        continue;
      }
      var debitRows = 0;
      var other = false;
      for (final k in a.keys) {
        for (final t in rowsByKey[k] ?? const <Tx>[]) {
          if (t.source != TxSource.sms || t.smsText.isEmpty) continue;
          final (key, _, debit) = SmsTxnParser.accountKeyAndKindOf(
            t.sender,
            t.smsText,
          );
          if (debit && key == k) {
            debitRows++;
          } else {
            other = true;
            break;
          }
        }
        if (other) break;
      }
      if (!other && debitRows > 0) converting.add(a.id);
    }
    if (converting.isEmpty) return false;
    for (var i = 0; i < _accounts.length; i++) {
      final card = _accounts[i];
      if (!converting.contains(card.id)) continue;
      final bankId = _soleBankFor({
        for (final k in card.keys) k.split(':').first,
      }, excluding: converting);
      var link = bankId;
      if (bankId != null) {
        final bank = _accounts.firstWhere((b) => b.id == bankId);
        final bankRows = [for (final k in bank.keys) ...?rowsByKey[k]];
        final twinned = card.keys.any(
          (k) => (rowsByKey[k] ?? const <Tx>[]).any(
            (t) => bankRows.any(
              (b) =>
                  b.type == t.type &&
                  b.amount == t.amount &&
                  b.date.difference(t.date).abs() <= const Duration(minutes: 3),
            ),
          ),
        );
        if (twinned) link = null;
      }
      _accounts[i] = card.copyWith(
        type: AccountType.debitCard,
        linkedAccountId: link,
      );
    }
    return true;
  }

  /// A number linked by hand that an alert has now arrived on is an SMS
  /// number from here on: if its rows all leave later, the account shows
  /// the emptied hint like any other ([isOrphanedAccount]).
  void _alertArrivedOn(String key) {
    final ai = _accounts.indexWhere((a) => a.id == _keyIndex[key]);
    if (ai == -1 || !_accounts[ai].linkedByHand.contains(key)) return;
    _accounts[ai] = _accounts[ai].copyWith(
      linkedByHand: {..._accounts[ai].linkedByHand}..remove(key),
    );
  }

  /// Re-derivation of a machine-made key ([oldKey] → [newKey]): the account
  /// that owned [oldKey] takes [newKey] too, and loses a default name that
  /// spelled the old key. False, changing nothing, when some account owns
  /// [newKey] already or none owns [oldKey].
  bool _joinMachineKey(String oldKey, String newKey) {
    if (_keyIndex.containsKey(newKey)) return false;
    final ai = _accounts.indexWhere((a) => a.id == _keyIndex[oldKey]);
    if (ai == -1) return false;
    String nameOf(String key) {
      final parts = key.split(':');
      return Account.defaultName(
        parts.first,
        parts.length > 1 ? parts.last : '',
      );
    }

    final owner = _accounts[ai];
    _accounts[ai] = owner.copyWith(
      keys: {...owner.keys, newKey},
      name: owner.name == nameOf(oldKey) ? nameOf(newKey) : null,
    );
    _keyIndex[newKey] = owner.id;
    return true;
  }

  /// Card/bank/debit hints from a v9 backup's `acctKinds` map (`'card'`,
  /// `'bank'`, or since v26 `'debit'`), set by [importData] for the duration
  /// of its `_ensureAccountsForTransactions` call. Backups carry no SMS
  /// bodies, so this is the only card-ness evidence a restored orphan key
  /// has.
  Map<String, String> _acctKindHints = const {};

  /// Auto-creates accounts for any transaction whose acctKey no account owns
  /// yet — used after imports (a v1 backup or CSV may carry keys but no
  /// accounts). Card-ness comes from the backup's acctKinds hint when
  /// present, else is re-derived from the stored SMS body.
  void _ensureAccountsForTransactions() {
    for (final t in _transactions) {
      final key = t.acctKey;
      if (key == null || _keyIndex.containsKey(key)) continue;
      // `manual:<txId>` keys only ever mean "hand-assigned on the device
      // that minted them" — auto-creating from one (e.g. rows arriving via
      // CSV) produces a junk account literally named "manual ••17583…".
      if (key.startsWith('manual:')) continue;
      final hint = _acctKindHints[key];
      final (_, derivedCard, derivedDebit) = SmsTxnParser.accountKeyAndKindOf(
        t.sender,
        t.smsText,
      );
      // A restored debit card comes back unlinked: which bank it drew from
      // went with its account.
      _ensureAccount(
        key,
        isCard: hint == null ? derivedCard : hint == 'card',
        isDebitCard: hint == null ? derivedDebit : hint == 'debit',
        autoLink: false,
      );
    }
  }

  Account? accountForKey(String? key) {
    if (key == null) return null;
    final id = _keyIndex[key];
    return id == null ? null : _accountsById[id];
  }

  Account? accountById(String id) => _accountsById[id];

  /// Whether [t] counts in income, spend and budget figures: every row
  /// except a wallet row whose "Count as spending" is off. The one rule
  /// every total, fold and tap-through list asks, so they always agree.
  bool countsInTotals(Tx t) =>
      t.walletCounted || accountForKey(t.acctKey)?.type != AccountType.wallet;

  /// Whether [t] is a bank or debit card ATM withdrawal [moveToCash] can
  /// turn into a move to Cash: an unpaired, unsplit, non-spam expense
  /// outside the transfer categories whose alert reads as one
  /// ([SmsTxnParser.looksLikeAtmWithdrawal]), with no refund linked to it:
  /// pairing would drop the link and count the money twice.
  bool isAtmCandidate(Tx t) =>
      t.type == TxType.expense &&
      t.pairId == null &&
      refundedFor(t) == 0 &&
      t.splitId == null &&
      !t.isSplit &&
      !t.suspectedSpam &&
      !isTransferCategory(t.categoryId) &&
      switch (accountForKey(t.acctKey)?.type) {
        AccountType.bank || AccountType.debitCard => true,
        _ => false,
      } &&
      SmsTxnParser.looksLikeAtmWithdrawal(t.smsText);

  /// [transactions] that count ([countsInTotals]), newest first. For
  /// callers that fold rows themselves (top merchants, recurring detection).
  List<Tx> get countedTransactions => _d.counted ??= UnmodifiableListView([
    for (final t in transactions)
      if (countsInTotals(t)) t,
  ]);

  /// accountId → its confirmed transactions, oldest first, in [_ordered]'s
  /// order. Built once per notification.
  Map<String, List<Tx>> get _byAccount => _d.byAccount ??= () {
    final map = <String, List<Tx>>{};
    for (final (t, _) in _ordered) {
      final id = _keyIndex[t.acctKey];
      if (id == null) continue;
      (map[id] ??= []).add(t);
    }
    return map;
  }();

  /// Confirmed transactions belonging to [accountId], newest first.
  List<Tx> transactionsForAccount(String accountId) =>
      (_byAccount[accountId] ?? const <Tx>[]).reversed.toList();

  /// How many confirmed transactions belong to [accountId] — no copy, no sort.
  int transactionCountForAccount(String accountId) =>
      _byAccount[accountId]?.length ?? 0;

  /// The bank [a] draws from: set only for a debit card whose
  /// [Account.linkedAccountId] names another open bank account. A link to a
  /// closed, deleted or non-bank account is inert, so the card counts on its
  /// own until relinked. The one rule the figures, totals, the orphan rule,
  /// the Transactions filter and the duplicate check all ask.
  Account? linkedAccountOf(Account? a) {
    if (a == null || !a.isDebitCard) return null;
    final id = a.linkedAccountId;
    if (id == null || id == a.id) return null;
    final bank = _accountsById[id];
    if (bank == null || bank.type != AccountType.bank || bank.isClosed) {
      return null;
    }
    return bank;
  }

  /// Bank id to its linked debit cards' ids ([linkedAccountOf]), in
  /// account order.
  Map<String, List<String>> get _cardLinks => _d.cardLinks ??= () {
    final map = <String, List<String>>{};
    for (final a in _accounts) {
      final bank = linkedAccountOf(a);
      if (bank != null) (map[bank.id] ??= []).add(a.id);
    }
    return map;
  }();

  /// The debit cards whose spends come out of [bank] ([linkedAccountOf]).
  List<Account> linkedCardsOf(Account bank) => [
    for (final id in _cardLinks[bank.id] ?? const <String>[])
      ?_accountsById[id],
  ];

  /// [_byAccount] with every linked debit card's rows on its bank instead,
  /// in ledger order (the one `_ordered` gives), so a
  /// same-minute tie picks the anchor the ledger order would.
  Map<String, List<Tx>> get _byBalanceAccount => _d.byBalanceAccount ??= () {
    final links = _cardLinks;
    if (links.isEmpty) return _byAccount;
    final bankOfCard = <String, String>{
      for (final e in links.entries)
        for (final card in e.value) card: e.key,
    };
    final map = <String, List<Tx>>{};
    for (final (t, _) in _ordered) {
      final id = _keyIndex[t.acctKey];
      if (id == null) continue;
      (map[bankOfCard[id] ?? id] ??= []).add(t);
    }
    return map;
  }();

  /// The confirmed rows [a]'s balance runs over, oldest first: a bank's own
  /// plus its linked debit cards' rows; a linked card's own rows only.
  List<Tx> _balanceRows(Account a) =>
      (linkedAccountOf(a) != null ? _byAccount : _byBalanceAccount)[a.id] ??
      const <Tx>[];

  /// How many confirmed rows [a]'s balance runs over: [transactionCountForAccount]
  /// plus, for a bank, its linked debit cards' rows. What the Transactions
  /// filter by the bank lists.
  int balanceTransactionCount(Account a) => _balanceRows(a).length;

  /// Whether [a] holds bank numbers that no transaction uses any more, as
  /// the 1.28 re-key could leave an account whose rows all moved away. Its
  /// set balance stays on its own tile but no longer counts in the totals
  /// behind net balance, since the rows that moved carry that money to
  /// their new account. An account made by hand with no linked number, a
  /// wallet and a closed account never qualify.
  /// Numbers linked by hand don't count: that account is waiting for its
  /// first alert.
  /// A bank's linked debit cards' rows count as its own, so a bank fed only
  /// through its card is never emptied.
  bool isOrphanedAccount(Account a) {
    if (a.isWallet || a.isClosed) return false;
    if (!a.keys.any(
      (k) => !k.startsWith('manual:') && !a.linkedByHand.contains(k),
    )) {
      return false;
    }
    if (_balanceRows(a).isNotEmpty) return false;
    final keys = {...a.keys, for (final card in linkedCardsOf(a)) ...card.keys};
    return !pendingTransactions.any(
      (t) => t.acctKey != null && keys.contains(t.acctKey),
    );
  }

  /// Every figure for one account, from a single pass over its transactions.
  ///
  /// The model is **anchor + everything since**: the newest authoritative
  /// figure (the user-entered one, or the latest SMS-stated `Avl Bal` /
  /// `Avl Lmt`) plus the ledger movement recorded after it. The anchoring
  /// transaction itself is excluded — the figure its SMS stated already
  /// includes its own effect.
  /// Cache key carries the calendar date: the figures embed "spent this
  /// month" and leave out rows dated after today, and an app left open
  /// across midnight would otherwise keep serving yesterday's figures until
  /// some mutation notified.
  /// The key carries the debit cards linked to the account too, whose rows
  /// a bank's figures include. Every link change notifies, which drops the
  /// whole cache anyway; the links in the key keep a stale entry from ever
  /// being served if one didn't.
  _AccountFigures _figures(Account account) {
    final now = figuresClock();
    final cards = _cardLinks[account.id]?.join(',') ?? '';
    final key = '${account.id}|${now.year}-${now.month}-${now.day}|$cards';
    return _d.accountFigures[key] ??= _computeFigures(account);
  }

  /// The clock account figures read today from. Tests move it across
  /// midnight.
  @visibleForTesting
  static DateTime Function() figuresClock = DateTime.now;

  _AccountFigures _computeFigures(Account account) {
    // Resolve to the canonical instance: figures are cached per id, so reading
    // creditLimit/manualBalance off a caller's (possibly stale) copy would let
    // the first caller's values be served to everyone else this cycle.
    final acc = _accountsById[account.id] ?? account;
    // A bank's rows include its linked debit cards' ([_balanceRows]): their
    // spends left this bank, and the Avl Bal in a card alert is this bank's
    // balance, so it anchors here like any other.
    final all = _balanceRows(acc);
    final now = figuresClock();
    final monthStart = DateTime(now.year, now.month);
    final monthEnd = DateTime(now.year, now.month + 1);

    // Rows dated beyond TODAY are excluded from balance math: they are
    // either mis-dated (a due date an older build read as the transaction
    // date — "EMI debited… next due on 05-09-26") or deliberate bookkeeping
    // (a salary re-dated to the 1st of next month). Left in, such a row
    // out-ranks every newer bank figure AND any manually set balance, and
    // its amount pre-counts movement whose date hasn't arrived. They join
    // the figures when their day comes. Rows dated later TODAY still count
    // — bank server clocks run minutes ahead of the phone.
    final endOfToday = DateTime(now.year, now.month, now.day + 1);
    final txs = [
      for (final t in all)
        if (t.date.isBefore(endOfToday)) t,
    ];

    double signed(Tx t) => signedOn(acc.type, t);

    // `txs` is oldest-first, so the last stated figure seen is the newest.
    Tx? anchor;
    var anchorIndex = -1;
    double? maxSeen;
    var ledgerTotal = 0.0;
    var spentThisMonth = 0.0;
    ({double amount, DateTime on})? limitAtLeast;
    final recent = now.subtract(kLimitLookback);
    for (var i = 0; i < txs.length; i++) {
      final t = txs[i];
      ledgerTotal += signed(t);
      if (acc.isCard && t.balanceAfter != null && t.date.isAfter(recent)) {
        // Before a purchase all of it was still available.
        final before = t.balanceAfter! + math.max(0.0, -signed(t));
        if (before > (limitAtLeast?.amount ?? 0)) {
          limitAtLeast = (amount: before, on: t.date);
        }
      }
      if (t.balanceAfter != null) {
        anchor = t;
        anchorIndex = i;
        if (maxSeen == null || t.balanceAfter! > maxSeen) {
          maxSeen = t.balanceAfter;
        }
      }
    }
    // Transfers are not "spent": a deposit into this savings account, a
    // card-bill payment from a bank account, money moved to savings — none
    // of it left the user. The dashboard's Spent card excludes transfers;
    // this tile must agree with it — over ALL rows in the month window, not
    // the balance-filtered list: the Spent card applies no date-vs-now
    // filter, so neither may this.
    for (final t in all) {
      if (t.type == TxType.expense &&
          !isTransferCategory(t.categoryId) &&
          !t.effectiveDate.isBefore(monthStart) &&
          t.effectiveDate.isBefore(monthEnd)) {
        // Group splits: only the user's own share, and refunds taken off,
        // like the Spent card.
        spentThisMonth += netSpendOf(t);
      }
    }

    // A split payment's alert stated the balance after the whole payment:
    // its parts listed after the anchor are in that figure already.
    final splitsInAnchor = {
      for (var i = 0; i <= anchorIndex; i++)
        if (txs[i].splitId != null) txs[i].splitId,
    };
    var deltaAfterAnchor = 0.0;
    var rowsAfterAnchor = 0;
    // On a card, which rows count on top of each source: an EMI plan made
    // from one of them arrived after the figure ([cardEmiUnbilled]).
    final idsAfterAnchor = <String, Tx>{};
    for (var i = anchorIndex + 1; i < txs.length; i++) {
      if (splitsInAnchor.contains(txs[i].splitId)) continue;
      deltaAfterAnchor += signed(txs[i]);
      rowsAfterAnchor++;
      if (acc.isCard) idsAfterAnchor[txs[i].id] = txs[i];
    }

    // A manual figure with no timestamp (possible in a hand-edited or older
    // backup) counts as the oldest possible, never the newest — reading it as
    // "newer" used to dereference a null and crash every balance read.
    // Future-DAY anchors can't reach this comparison (the endOfToday filter
    // above drops them), and a same-day anchor timestamped minutes ahead is
    // a genuinely fresh bank statement — it correctly out-ranks an older
    // manual figure.
    final manualAt = acc.manualBalanceAt;
    final manualIsNewer =
        acc.manualBalance != null &&
        manualAt != null &&
        (anchor == null || manualAt.isAfter(anchor.date));

    var deltaAfterManual = 0.0;
    var rowsAfterManual = 0;
    final idsAfterManual = <String, Tx>{};
    if (manualIsNewer) {
      for (final t in txs) {
        if (!t.date.isAfter(manualAt)) continue;
        deltaAfterManual += signed(t);
        rowsAfterManual++;
        if (acc.isCard) idsAfterManual[t.id] = t;
      }
    }
    // A plan made from one of these holds nothing until its row counts
    // ([emiHeldFor]).
    final idsNotCounted = <String, Tx>{
      if (acc.isCard && acc.emiPlans.isNotEmpty) ...{
        for (final t in all)
          if (!t.date.isBefore(endOfToday)) t.id: t,
        for (final t in pendingTransactions)
          if (_keyIndex[t.acctKey] == acc.id) t.id: t,
      },
    };

    final limitIsEstimated = acc.creditLimit == null;
    final limit = acc.creditLimit ?? maxSeen;

    final double balance;
    final BalanceSource balanceSource;
    final DateTime? balanceAsOf;
    final int rowsSinceSource;
    if (manualIsNewer) {
      balance = acc.manualBalance! + deltaAfterManual;
      balanceSource = BalanceSource.manual;
      balanceAsOf = manualAt;
      rowsSinceSource = rowsAfterManual;
    } else if (anchor != null) {
      balance = anchor.balanceAfter! + deltaAfterAnchor;
      balanceSource = BalanceSource.alert;
      balanceAsOf = anchor.date;
      rowsSinceSource = rowsAfterAnchor;
    } else {
      balance = ledgerTotal;
      balanceSource = BalanceSource.ledger;
      balanceAsOf = null;
      rowsSinceSource = txs.length;
    }

    // An SMS states the *available* limit, never the total. Without a
    // user-entered total the app can only guess it as the largest available
    // figure ever seen — which is right only if the card was fully cleared at
    // some point in the history. Paying a bill *raises* the available limit, so
    // a payment alert is normally the largest figure on record; the guess then
    // equals the newest figure and `limit − available` collapses to exactly 0.
    // That is not "nothing owed", it is "unknowable" — say so instead of
    // reporting a confident zero.
    final limitCollapsed =
        limitIsEstimated && anchor != null && anchor.balanceAfter == maxSeen;

    final double? outstanding;
    // The outstanding as its source stated it, and the rows counted on top
    // of it: what a card EMI's amount not billed yet is held against.
    double? sourceOutstanding;
    var idsAfterSource = const <String, Tx>{};
    OutstandingBlocker? outstandingBlocker;
    if (manualIsNewer) {
      // No floor: below zero the card is in credit, as when a refund lands
      // after the bill was paid in full.
      outstanding = acc.manualBalance! - deltaAfterManual;
      sourceOutstanding = acc.manualBalance!;
      idsAfterSource = idsAfterManual;
    } else if (limit == null || anchor == null || limitCollapsed) {
      outstanding = null;
      // Cards only — a bank reaching this branch is normal, not blocked.
      // `anchor != null` implies `limit != null` (any anchor feeds maxSeen),
      // so the two blockers partition the null branch cleanly.
      if (acc.isCard) {
        outstandingBlocker = anchor == null
            ? OutstandingBlocker.noAlert
            : OutstandingBlocker.limitUnknown;
      }
    } else {
      final owed = limit - anchor.balanceAfter! - deltaAfterAnchor;
      // A user-entered limit lets the card go into credit. A guessed one
      // keeps the floor: below zero there may just mean the guess is low.
      outstanding = limitIsEstimated ? math.max(0.0, owed) : owed;
      sourceOutstanding = limit - anchor.balanceAfter!;
      idsAfterSource = idsAfterAnchor;
    }

    return _AccountFigures(
      balance: balance,
      balanceSource: balanceSource,
      balanceAsOf: balanceAsOf,
      creditLimit: limit,
      limitIsEstimated: limitIsEstimated,
      outstanding: outstanding,
      sourceOutstanding: sourceOutstanding,
      idsAfterSource: idsAfterSource,
      idsNotCounted: idsNotCounted,
      // Always the exact complement of outstanding, so the two figures shown
      // on a card can never contradict each other.
      available: (limit == null || outstanding == null)
          ? null
          : (limit - outstanding).clamp(0, double.infinity),
      spentThisMonth: spentThisMonth,
      // The full count, mis-dated rows included — the tile's "N txns" must
      // match what the transaction list shows.
      txCount: all.length,
      rowsSinceSource: rowsSinceSource,
      outstandingBlocker: outstandingBlocker,
      alertAboveLimit:
          balanceSource == BalanceSource.alert &&
          !limitIsEstimated &&
          anchor!.balanceAfter! > limit! + 0.005,
      statedLeft: acc.isCard && anchor != null
          ? anchor.balanceAfter! + deltaAfterAnchor
          : null,
      limitAtLeast: limitAtLeast,
    );
  }

  /// Where [accountBalance] currently comes from, and the moment it was
  /// stated: the user's manual entry, a bank alert, or plain ledger
  /// arithmetic.
  (BalanceSource, DateTime?) accountBalanceProvenance(Account account) {
    final f = _figures(account);
    return (f.balanceSource, f.balanceAsOf);
  }

  /// [accountBalanceProvenance] plus everything the one-line explanation
  /// needs: how many rows contribute on top of the source (after the alert,
  /// strictly after the manual timestamp, or all counted rows for a pure
  /// ledger sum — pending and future-dated rows never count), and, for a card
  /// whose outstanding is null, WHICH remedy applies.
  ({
    BalanceSource source,
    DateTime? asOf,
    int rowsSince,
    OutstandingBlocker? blocker,
  })
  accountProvenance(Account account) {
    final f = _figures(account);
    return (
      source: f.balanceSource,
      asOf: f.balanceAsOf,
      rowsSince: f.rowsSinceSource,
      blocker: f.outstandingBlocker,
    );
  }

  /// Bank / savings balance. See [_computeFigures] for the model.
  double accountBalance(Account account) => _figures(account).balance;

  /// The missing payment check: differences between two balances a bank
  /// stated that the payments here don't account for ([findBalanceGaps]),
  /// newest first. [ignored] holds the [BalanceGap.key]s the user turned
  /// down. The search is kept per change; only a gap's age is read each
  /// time.
  List<BalanceGap> balanceGaps({Set<String> ignored = const {}}) {
    final now = figuresClock();
    return [
      for (final g in _allBalanceGaps)
        if (g.isDueAt(now) && !ignored.contains(g.key)) g,
    ];
  }

  List<BalanceGap> get _allBalanceGaps => _d.balanceGaps ??= () {
    // With a row missing, every difference may be its.
    if (!balancesLoaded) return const <BalanceGap>[];
    final banks = [
      for (final a in _accounts)
        if (a.type == AccountType.bank && !a.isClosed && !a.gapCheckOff) a,
    ];
    if (banks.isEmpty) return const <BalanceGap>[];
    final now = figuresClock();
    final since = now.subtract(kGapLookback);
    final recent = [
      for (final t in _transactions)
        if ((t.date.isAfter(since) || gapTimeOf(t).isAfter(since)) &&
            // Someone else paid it, so no bank balance moved for it.
            !t.isFriendPaid &&
            !isSplitPart(t))
          t,
    ];
    final gaps = <BalanceGap>[];
    for (final bank in banks) {
      final cardKeys = {for (final c in linkedCardsOf(bank)) ...c.keys};
      bool number(String k) => !k.startsWith('manual:');
      String codeOf(String k) => k.split(':').first;
      final codes = {
        for (final k in {...bank.keys, ...cardKeys})
          if (number(k)) codeOf(k),
      };
      if (codes.isEmpty) continue;
      GapRow row(Tx t) => (
        tx: t,
        paise: splitPartsOf(
          t,
        ).fold(0, (s, p) => s + _inPaise(signedOn(bank.type, p))),
      );
      final rows = <GapRow>[];
      final doubtful = <Tx>[];
      final elsewhere = <GapRow>[];
      for (final t in recent) {
        final key = t.acctKey;
        final a = accountForKey(key);
        final here = (linkedAccountOf(a) ?? a)?.id == bank.id;
        if (here && !t.pending) {
          rows.add(row(t));
          continue;
        }
        final sameBank = key != null && codes.contains(codeOf(key));
        // On no account, or on this bank's debit card with no bank picked.
        final loose = a == null
            ? key == null || !number(key) || sameBank
            : a.isDebitCard &&
                  linkedAccountOf(a) == null &&
                  a.keys.any((k) => codes.contains(codeOf(k)));
        if ((here || loose) && (t.pending || t.source == TxSource.sms)) {
          if (a != null || sameBank || mayBeAbout(codes, t.sender)) {
            doubtful.add(t);
          }
        } else if (loose ||
            (sameBank && !a!.isCard) ||
            // An alert moved to another account by hand.
            (t.source == TxSource.sms && key != null && !number(key))) {
          elsewhere.add(row(t));
        }
      }
      gaps.addAll(
        findBalanceGaps(
          accountId: bank.id,
          rows: rows,
          cardKeys: cardKeys,
          doubtful: doubtful,
          elsewhere: elsewhere,
          now: now,
        ),
      );
    }
    return gaps..sort((a, b) => gapTimeOf(b.to).compareTo(gapTimeOf(a.to)));
  }();

  /// Card available limit, or null when the outstanding is unknowable.
  double? accountAvailable(Account account) => _figures(account).available;

  /// Effective total credit limit: the user-set value, else the largest
  /// available-limit ever reported. Pending imports are excluded — an
  /// unreviewed message must not move the estimate.
  double? accountCreditLimit(Account account) => _figures(account).creditLimit;

  /// True when [accountCreditLimit] is a guess rather than a user-entered
  /// figure.
  bool creditLimitIsEstimated(Account account) =>
      _figures(account).limitIsEstimated;

  /// Card outstanding, or null when it cannot be determined — see
  /// [_computeFigures]. Callers should prompt for the real credit limit rather
  /// than render a zero.
  double? accountOutstanding(Account account) => _figures(account).outstanding;

  /// Whether [account]'s figure comes from a bank alert stating more
  /// available than the limit the user entered. In credit, that is either a
  /// real credit or a limit the bank has raised since: the tile asks.
  bool cardAlertAboveLimit(Account account) =>
      _figures(account).alertAboveLimit;

  /// How far back [cardLimitAtLeast] looks: past one bill and its payment,
  /// after which the most is available. Further back the bank may have
  /// lowered the limit since.
  static const kLimitLookback = Duration(days: 45);

  /// What a card's own alerts prove its credit limit is at least, and when:
  /// the most the bank has stated available, with the purchase that alert
  /// was about still in it. More than the real limit only while the card is
  /// in credit. Null with no alert that states it.
  ({double amount, DateTime on})? cardLimitAtLeast(Account account) =>
      _figures(account).limitAtLeast;

  /// What [account] would owe with a credit limit of [limit], by its newest
  /// alert; null when its figure does not come from one.
  double? cardOwedWithLimit(Account account, double limit) {
    final f = _figures(account);
    final left = f.statedLeft;
    return left == null || f.balanceSource != BalanceSource.alert
        ? null
        : limit - left;
  }

  /// The open cards whose entered limit is lower than their alerts allow, so
  /// that they show less owed than they owe. A little over is a credit, as
  /// after a refund. Not those in [ignored], by [cardLimitKey].
  List<Account> cardLimitsTooLow({Set<String> ignored = const {}}) => [
    for (final a in _cardTotalAccounts)
      if (_figures(a) case final f
          when !f.limitIsEstimated &&
              f.balanceSource == BalanceSource.alert &&
              f.limitAtLeast != null &&
              cardLimitBelow(f.creditLimit!, f.limitAtLeast!.amount) &&
              !ignored.contains(cardLimitKey(a)))
        a,
  ];

  /// Whether [limit] is lower than the [least] a card's alerts show by more
  /// than a small refund on a paid card explains.
  static bool cardLimitBelow(double limit, double least) =>
      least - limit > math.max(500, limit * 0.01);

  /// What "It's right" on a card's limit is kept under. Another limit asks
  /// again.
  static String cardLimitKey(Account a) =>
      'limit:${a.id}:${a.creditLimit?.toStringAsFixed(2)}';

  /// Cards whose amount owed is unknowable until the user enters their total
  /// credit limit. Surfaced in the balance breakdown so the headline figure
  /// isn't silently optimistic.
  int get cardsMissingLimit =>
      _cardTotalAccounts.where((a) => accountOutstanding(a) == null).length;

  // Closed accounts are skipped from every total below: a matured FD's last
  // stated value must not keep inflating the figures the user reads as
  // "money I have now". Emptied accounts ([isOrphanedAccount]) are skipped
  // too: their rows moved to another account, so a set balance left on
  // them would count the same money twice.

  /// Whether [a] is of a kind [bankBalanceTotal] sums: a bank, or a debit
  /// card linked to none. A linked debit card's rows are in its bank's
  /// balance already.
  bool _isBankLike(Account a) =>
      a.type == AccountType.bank ||
      (a.isDebitCard && linkedAccountOf(a) == null);

  /// The accounts [bankBalanceTotal] sums and [bankBalanceCount] counts.
  Iterable<Account> get _bankTotalAccounts => _accounts.where(
    (a) => !a.isClosed && _isBankLike(a) && !isOrphanedAccount(a),
  );

  /// The cards [cardOutstandingTotal] sums over, known outstanding or not.
  Iterable<Account> get _cardTotalAccounts =>
      _accounts.where((a) => !a.isClosed && a.isCard && !isOrphanedAccount(a));

  /// Sum of liquid bank-account balances (bank-stated where available).
  /// Savings/asset accounts are excluded — they are not spendable cash.
  /// A linked debit card adds nothing: its rows are in its bank's balance
  /// already. An unlinked one counts like a bank, so no money disappears.
  double get bankBalanceTotal =>
      _bankTotalAccounts.fold(0.0, (s, a) => s + accountBalance(a));

  /// How many accounts [bankBalanceTotal] sums.
  int get bankBalanceCount => _bankTotalAccounts.length;

  /// Sum of savings/asset account values (RD, FD, stocks, gold…). Tracked
  /// separately because it is not liquid.
  double get savingsBalanceTotal => _accounts
      .where(
        (a) =>
            !a.isClosed &&
            a.type == AccountType.savings &&
            !isOrphanedAccount(a),
      )
      .fold(0.0, (s, a) => s + accountBalance(a));

  /// Open Cash accounts: money in hand, inside [netWorth].
  Iterable<Account> get _cashAccounts =>
      _accounts.where((a) => !a.isClosed && a.isCash);

  /// Sum of open Cash accounts' balances. Kept apart from
  /// [bankBalanceTotal], which prints under bank labels.
  double get cashBalanceTotal =>
      _cashAccounts.fold(0.0, (s, a) => s + accountBalance(a));

  /// How many accounts [cashBalanceTotal] sums.
  int get cashBalanceCount => _cashAccounts.length;

  /// Where ATM withdrawals go: the Cash account marked
  /// [Account.cashDefault], else the first open one; null with none.
  Account? get defaultCashAccount =>
      _cashAccounts.where((a) => a.cashDefault).firstOrNull ??
      _cashAccounts.firstOrNull;

  /// The moment account figures are worked out at ([figuresClock]): what
  /// an EMI plan's months left are counted from on screen.
  DateTime get figuresNow => figuresClock();

  /// [account]'s EMI plans with an instalment still to be billed, cards
  /// only.
  List<EmiPlan> activeEmiPlans(Account account) {
    final acc = _accountsById[account.id] ?? account;
    if (!acc.isCard) return const [];
    final now = figuresClock();
    return [
      for (final p in acc.emiPlans)
        if (p.isActive(now)) p,
    ];
  }

  /// What [account]'s EMI plans have not billed yet, as the plans state it:
  /// the figure Set outstanding asks the user to include.
  double cardEmiPlansUnbilled(Account account) {
    final now = figuresClock();
    return _paise(
      activeEmiPlans(account).fold(0.0, (s, p) => s + p.unbilled(now)),
    );
  }

  /// [account]'s outstanding as its source stated it (the typed figure, or
  /// a bank alert's), before the rows since; null when unknown.
  double? cardSourceOutstanding(Account account) =>
      _figures(account).sourceOutstanding;

  /// The part of a card's outstanding that is EMI not billed yet, left out
  /// of what it owes now ([emiHeldFor] on the figures as they stand). Null
  /// when the outstanding is unknown.
  double? cardEmiUnbilled(Account account) => emiHeldFor(account);

  /// How much of a card's outstanding is held out as EMI not billed yet,
  /// the one rule Due and the Ahead tab share. With S the outstanding as
  /// its source stated it and O the running figure:
  /// - a plan made from a row counted after the source (the purchase came
  ///   in after the figure) is held in full, never above that row's
  ///   amount (a split row's parts on this card counted after the source,
  ///   all together);
  /// - a plan made from a row on this card the figures do not count yet
  ///   (waiting for review, or dated after today) holds nothing till it
  ///   counts;
  /// - every other plan (bought before the source, from another card's
  ///   row, from a row gone, or from none) is held only as far as S;
  /// - the two together never above O, so an EMI never pushes Due below
  ///   zero: a card is in credit only when O is.
  /// [unbilledOf] and [owed] stand in for each plan's amount not billed
  /// and O while the Ahead tab steps through the bills to come;
  /// [countedLate] holds, by plan id, the purchase amount of a plan whose
  /// row the Ahead tab has stepped past the date of. Null when the
  /// outstanding is unknown.
  double? emiHeldFor(
    Account account, {
    double Function(EmiPlan plan)? unbilledOf,
    double? owed,
    Map<String, double> countedLate = const {},
  }) {
    final f = _figures(account);
    final o = owed ?? f.outstanding;
    final s = f.sourceOutstanding;
    if (f.outstanding == null || o == null || s == null) return null;
    final now = figuresClock();
    final u = unbilledOf ?? (EmiPlan p) => p.unbilled(now);
    var after = 0.0;
    var before = 0.0;
    for (final p in activeEmiPlans(account)) {
      final row = countedLate[p.id] ?? _emiRowAfterSource(f, p.sourceTxId);
      if (row != null) {
        after += math.min(u(p), row);
      } else if (!f.idsNotCounted.containsKey(p.sourceTxId)) {
        before += u(p);
      }
    }
    return math.min(
      after + math.min(before, math.max(0.0, s)),
      math.max(0.0, o),
    );
  }

  /// The amount not billed yet of [account]'s plans from before its
  /// outstanding's source ([emiHeldFor]): what a typed figure should have
  /// included.
  double cardEmiBeforeSource(Account account) {
    final f = _figures(account);
    final now = figuresClock();
    return _paise(
      activeEmiPlans(account)
          .where(
            (p) =>
                !f.idsAfterSource.containsKey(p.sourceTxId) &&
                !f.idsNotCounted.containsKey(p.sourceTxId),
          )
          .fold(0.0, (s, p) => s + p.unbilled(now)),
    );
  }

  /// What Set outstanding adds to a figure typed without the EMI: the
  /// amount not billed yet of [account]'s plans bought by now. The bank's
  /// figure holds every purchase made before now, one waiting for review
  /// too; a plan whose row on the card is dated later adds nothing.
  double cardEmiCountedNow(Account account) {
    final acc = _accountsById[account.id] ?? account;
    final f = _figures(acc);
    final now = figuresClock();
    final plans = activeEmiPlans(acc);
    final ids = {for (final p in plans) ?p.sourceTxId};
    final dates = {
      for (final t in [..._balanceRows(acc), ...f.idsNotCounted.values])
        if (ids.contains(t.id)) t.id: t.date,
    };
    return _paise(
      plans
          .where((p) => !(dates[p.sourceTxId]?.isAfter(now) ?? false))
          .fold(0.0, (s, p) => s + p.unbilled(now)),
    );
  }

  /// The purchase amount a plan made from row [id] is held to when that
  /// row is counted after its card's source ([emiHeldFor]): with a split
  /// row, its parts on the card counted after the source together. Null
  /// when the row is not one of them.
  double? _emiRowAfterSource(_AccountFigures f, String? id) {
    final row = f.idsAfterSource[id];
    if (row == null) return null;
    final sid = row.splitId;
    if (sid == null) return row.amount;
    return f.idsAfterSource.values
        .where((t) => t.splitId == sid)
        .fold<double>(0, (s, t) => s + t.amount);
  }

  /// The rows on [card] its figures do not count yet that EMI plans were
  /// made from, by plan id, with the date each starts to count and the
  /// amount it adds then (a split row's parts on the card together). The
  /// Ahead tab steps them in ([emiHeldFor]'s countedLate). Rows waiting for
  /// review have no date to count from and are left out.
  List<({EmiPlan plan, DateTime date, double amount})> emiRowsComing(
    Account card,
  ) {
    final f = _figures(card);
    return [
      for (final p in activeEmiPlans(card))
        if (f.idsNotCounted[p.sourceTxId] case final row? when !row.pending)
          (
            plan: p,
            date: row.date,
            amount: row.splitId == null
                ? row.amount
                : f.idsNotCounted.values
                      .where((t) => !t.pending && t.splitId == row.splitId)
                      .fold<double>(0, (s, t) => s + t.amount),
          ),
    ];
  }

  /// Whether [account]'s plans from before its outstanding's source have
  /// more not billed than that figure: a typed figure that left the EMI
  /// out.
  bool cardEmiAboveOutstanding(Account account) {
    final source = cardSourceOutstanding(account);
    return source != null &&
        cardEmiBeforeSource(account) - math.max(0.0, source) > 0.005;
  }

  /// What a card owes now: its outstanding less the EMI not billed yet
  /// ([cardEmiUnbilled]). What the app shows as the card's outstanding and
  /// what net balance takes off; below zero (only when the outstanding is)
  /// the card is in credit.
  /// [accountOutstanding] stays the bank's whole figure. Null when the
  /// outstanding is unknown.
  double? cardDue(Account account) {
    final out = accountOutstanding(account);
    if (out == null) return null;
    return out - (cardEmiUnbilled(account) ?? 0);
  }

  /// The EMI not billed yet across the cards [cardOutstandingTotal] sums:
  /// shown beside net balance, never in it.
  double get cardEmiUnbilledTotal =>
      _cardTotalAccounts.fold(0.0, (s, a) => s + (cardEmiUnbilled(a) ?? 0));

  /// The active EMI plans behind [cardEmiUnbilledTotal], card by card.
  List<({Account card, EmiPlan plan})> get activeCardEmiPlans => [
    for (final a in _cardTotalAccounts)
      if (accountOutstanding(a) != null)
        for (final p in activeEmiPlans(a)) (card: a, plan: p),
  ];

  /// The card and plan made from row [txId], on any card; null when none.
  ({Account card, EmiPlan plan})? emiPlanForTx(String txId) {
    for (final a in _accounts) {
      for (final p in a.emiPlans) {
        if (p.sourceTxId == txId) return (card: a, plan: p);
      }
    }
    return null;
  }

  /// The card and plan with id [planId], on any card; null when it is gone.
  ({Account card, EmiPlan plan})? emiPlanById(String planId) {
    for (final a in _accounts) {
      for (final p in a.emiPlans) {
        if (p.id == planId) return (card: a, plan: p);
      }
    }
    return null;
  }

  /// A fresh id for a new EMI plan.
  String newEmiPlanId() =>
      'emi_${DateTime.now().microsecondsSinceEpoch}_${_acctSeq++}';

  /// Adds [plan] to card [cardId], or replaces the plan with its id there;
  /// [index] puts a returning plan back where it was. Ignored on any other
  /// account.
  Future<void> saveEmiPlan(String cardId, EmiPlan plan, {int? index}) async {
    final i = _accounts.indexWhere((a) => a.id == cardId);
    if (i == -1 || !_accounts[i].isCard) return;
    final plans = [..._accounts[i].emiPlans];
    final at = plans.indexWhere((p) => p.id == plan.id);
    if (at != -1) {
      plans[at] = plan;
    } else {
      plans.insert((index ?? plans.length).clamp(0, plans.length), plan);
    }
    _accounts[i] = _accounts[i].copyWith(emiPlans: List.unmodifiable(plans));
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Removes plan [planId] from card [cardId]: its whole remaining amount
  /// is due again, as after a foreclosed or cancelled EMI. Returns the plan
  /// and its place for an Undo; null when there was none.
  Future<({EmiPlan plan, int index})?> deleteEmiPlan(
    String cardId,
    String planId,
  ) async {
    final i = _accounts.indexWhere((a) => a.id == cardId);
    if (i == -1) return null;
    final plans = [..._accounts[i].emiPlans];
    final at = plans.indexWhere((p) => p.id == planId);
    if (at == -1) return null;
    final gone = plans.removeAt(at);
    _accounts[i] = _accounts[i].copyWith(emiPlans: List.unmodifiable(plans));
    notifyListeners();
    await _persist(accounts: true);
    return (plan: gone, index: at);
  }

  /// [device]'s EMI plans with [from]'s folded in, or null when nothing
  /// changes or [device] is not a card: a plan [device] lacks is added; one
  /// both hold keeps [device]'s terms and the later
  /// [EmiPlan.chargedThrough].
  static List<EmiPlan>? _mergedEmiPlans(Account device, Account from) {
    if (!device.isCard || from.emiPlans.isEmpty) return null;
    final byId = {for (final p in from.emiPlans) p.id: p};
    var changed = false;
    final merged = <EmiPlan>[];
    for (final p in device.emiPlans) {
      final theirs = byId.remove(p.id)?.chargedThrough;
      final mine = p.chargedThrough;
      if (theirs != null && (mine == null || theirs.isAfter(mine))) {
        merged.add(p.copyWith(chargedThrough: theirs));
        changed = true;
      } else {
        merged.add(p);
      }
    }
    if (byId.isEmpty && !changed) return null;
    return List.unmodifiable([...merged, ...byId.values]);
  }

  /// Moves the EMI plans made from rows [txIds] to card [ai] when it is a
  /// card: the plan follows its purchase. The caller notifies and persists.
  bool _moveEmiPlansWithRows(Set<String> txIds, int ai) {
    final to = _accounts[ai];
    if (!to.isCard) return false;
    var changed = false;
    for (var j = 0; j < _accounts.length; j++) {
      if (j == ai) continue;
      final a = _accounts[j];
      final moving = [
        for (final p in a.emiPlans)
          if (txIds.contains(p.sourceTxId)) p,
      ];
      if (moving.isEmpty) continue;
      _accounts[j] = a.copyWith(
        emiPlans: List.unmodifiable([
          for (final p in a.emiPlans)
            if (!moving.contains(p)) p,
        ]),
      );
      _accounts[ai] = _accounts[ai].copyWith(
        emiPlans: List.unmodifiable([..._accounts[ai].emiPlans, ...moving]),
      );
      changed = true;
    }
    return changed;
  }

  /// Sum of credit-card amounts due ([cardDue]: outstanding less EMI not
  /// billed yet; 0 where unknown — see [cardsMissingLimit], which counts
  /// what this is silently omitting). Only cards that owe add to it, so
  /// one card in credit never hides another card's due.
  double get cardOutstandingTotal => _cardTotalAccounts.fold(
    0.0,
    (s, a) => s + math.max(0.0, cardDue(a) ?? 0),
  );

  /// What the banks owe back on cards in credit, as a positive sum: each
  /// card's [cardDue] below zero, so a refund after an EMI card's bill was
  /// paid shows as credit though the bank's whole figure is still owed. A
  /// card counts only past half a paisa, so rounding never shows "₹0.00".
  double get cardCreditTotal => _cardTotalAccounts.fold(0.0, (s, a) {
    final o = cardDue(a) ?? 0;
    return o < -0.005 ? s - o : s;
  });

  /// How many cards owe something: the ones that add more than zero to
  /// [cardOutstandingTotal]. A card known to owe nothing, or only EMI not
  /// billed yet, is not counted.
  int get cardOutstandingCount =>
      _cardTotalAccounts.where((a) => (cardDue(a) ?? 0) > 0.005).length;

  /// Open accounts of the kinds [netWorth] is made of: banks, debit cards
  /// linked to none, Cash and credit cards. Emptied accounts and cards with
  /// no known outstanding count here though no total adds them.
  int get netAccountCount => _accounts
      .where((a) => !a.isClosed && (_isBankLike(a) || a.isCard || a.isCash))
      .length;

  /// Liquid money on hand: bank and cash balances minus what cards owe now
  /// ([cardOutstandingTotal], EMI not billed yet left out), plus credit on
  /// cards.
  /// Savings/asset accounts are NOT included — they aren't spendable. The
  /// authoritative figure once accounts exist, since bank-stated balances
  /// don't depend on the SMS history being complete.
  double get netWorth =>
      bankBalanceTotal +
      cashBalanceTotal -
      cardOutstandingTotal +
      cardCreditTotal;

  /// Open wallets' balances in ₹, points at their value. Shown beside net
  /// balance, never inside it: wallet money only spends on its platform.
  double get walletBalanceTotal => _accounts
      .where((a) => !a.isClosed && a.isWallet)
      .fold(0.0, (s, a) => s + accountBalance(a));

  /// Whether any account feeds [netWorth]: with only wallets, net balance
  /// falls back to the ledger, as with no accounts at all.
  bool get hasNetAccounts => _accounts.any((a) => !a.isWallet);

  /// This-month spend on the account (expenses only). A bank's includes its
  /// linked debit cards' spends, as its balance does; a card's is its own.
  double accountSpentThisMonth(Account account) =>
      _figures(account).spentThisMonth;

  /// [account]'s own rows dated inside [cycle], oldest first.
  Iterable<Tx> _rowsInCycle(Account account, CardCycle cycle) =>
      (_byAccount[account.id] ?? const <Tx>[]).where(
        (t) => inCardCycle(cycle, t.date),
      );

  /// Spend on a credit card in its current statement cycle ([cardCycleOf]),
  /// on the same terms as [accountSpentThisMonth].
  double cardCycleSpend(Account account) {
    var sum = 0.0;
    for (final t in _rowsInCycle(
      account,
      cardCycleOf(account, figuresClock()),
    )) {
      if (t.type == TxType.expense && !isTransferCategory(t.categoryId)) {
        sum += netSpendOf(t);
      }
    }
    return _paise(sum);
  }

  /// What a credit card's rewards come to in its current statement cycle,
  /// or [back] cycles before it. Null unless [account] is a card with
  /// rewards set up.
  ///
  /// Every payment out earns ([earnsOnCard]) on the charge the bank saw
  /// ([rewardAmountOf]: less refunds, never the user's group-split share),
  /// except card bill payments, legs of a transfer pair and rows with Earns
  /// cashback cleared. A split payment earns once, on its total, through
  /// its anchor. Its group ([rewardMatchFor]) is the one picked on it, else
  /// the one picked before for its merchant on this card, else the first
  /// naming its merchant, else the first holding its category, else
  /// Everything else; under that group's minimum it earns nothing.
  ///
  /// Kept until the next change, per [_cardBasis], cycle and day: a card
  /// tile asks on every build.
  RewardEstimate? cardRewardsFor(Account account, {int back = 0}) {
    final now = figuresClock();
    final key = (_cardBasis(account, now), back);
    final cache = _d.cardRewards;
    if (cache.containsKey(key)) return cache[key];
    return cache[key] = _cardRewardsFor(account, now, back);
  }

  /// What the card figures cached in [_Derived] read from [account] and the
  /// clock: an edit to the account replaces it and notifies, but a caller
  /// may pass a copy (the tile's Month view clears the statement day), so
  /// the fields themselves are the key, with the calendar day of [now]
  /// ([cardCycleOf] reads only the day).
  static Object _cardBasis(Account account, DateTime now) => (
    account.id,
    account.type,
    account.statementDay,
    account.closedAt,
    account.rewards,
    now.year * 10000 + now.month * 100 + now.day,
  );

  RewardEstimate? _cardRewardsFor(Account account, DateTime now, int back) {
    final rules = account.rewards;
    if (!account.isCard || rules == null) return null;
    final cycle = cardCycleOf(account, now, back: back);
    final charges = <RewardCharge>[
      for (final t in _rowsInCycle(account, cycle))
        if (earnsOnCard(t))
          (group: rewardMatchFor(account, t).group, amount: rewardAmountOf(t)),
    ];
    return estimateRewards(rules, charges);
  }

  /// [account]'s spending in the period [back] periods before the one
  /// [now] falls in, on the terms of [cardCycleSpend].
  CardPeriod _cardPeriod(Account account, DateTime now, int back) {
    final cycle = cardCycleOf(account, now, back: back);
    var sum = 0.0;
    var count = 0;
    for (final t in _rowsInCycle(account, cycle)) {
      if (t.type == TxType.expense && !isTransferCategory(t.categoryId)) {
        sum += netSpendOf(t);
        count++;
      }
    }
    return (
      cycle: cycle,
      back: back,
      spent: _paise(sum),
      payments: count,
      rewards: cardRewardsFor(account, back: back),
    );
  }

  /// Six of [account]'s periods for the card tile chart, ending with the
  /// one today falls in, or [skip] periods before it. A closed card's
  /// window ends at the period holding its closing date. A card with no
  /// statement day uses calendar months. Kept until the next change, per
  /// [_cardBasis] and [skip]: the card tile asks on every build and every
  /// bar tap.
  CardSpendWindow cardSpendWindow(Account account, {int skip = 0}) {
    final now = figuresClock();
    return _d.cardWindows[(_cardBasis(account, now), skip)] ??=
        _cardSpendWindow(account, now, skip);
  }

  CardSpendWindow _cardSpendWindow(Account account, DateTime now, int skip) {
    var newest = 0;
    final closedAt = account.closedAt;
    if (closedAt != null) {
      while (cardCycleOf(account, now, back: newest).start.isAfter(closedAt)) {
        newest++;
      }
    }
    newest += skip;
    final bars = <CardPeriod>[
      for (var back = newest + 5; back >= newest; back--)
        _cardPeriod(account, now, back),
    ];
    final current = newest == 0 ? bars.last : _cardPeriod(account, now, 0);
    DateTime utcDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);
    final start = utcDay(current.cycle.start);
    final day = utcDay(now).difference(start).inDays + 1;
    final days = utcDay(current.cycle.end).difference(start).inDays + 1;
    final rows = _byAccount[account.id];
    final hasOlder =
        rows != null &&
        rows.isNotEmpty &&
        rows.first.date.isBefore(bars.first.cycle.start);
    return (
      current: current,
      day: day,
      days: days,
      // Cached and shared between callers, so handed out unmodifiable.
      bars: UnmodifiableListView(bars),
      hasOlder: hasOlder,
    );
  }

  /// The merchant [t]'s card reward groups match against
  /// ([rewardMerchantOf]), cached per row.
  String? rewardMerchantFor(Tx t) =>
      _d.rewardMerchants.putIfAbsent(t, () => rewardMerchantOf(t));

  /// The reward pick last made on [card] for [merchant]: the pick that
  /// still resolves on the card's rules (Everything else, or a group that
  /// exists) with the newest [Tx.rewardPickedAt]; picks from before pick
  /// times were kept rank below any timed one, by date. Null for no
  /// merchant or a card without rewards. With [excludeId], that row's own
  /// pick is left out (the add sheet's edited row).
  String? rememberedRewardPick(
    Account card,
    String? merchant, {
    String? excludeId,
  }) {
    final rules = card.rewards;
    if (merchant == null || rules == null) return null;
    bool resolves(String g) =>
        g == kEverythingElseRewardGroupId || rules.groupById(g) != null;
    final rows = _byAccount[card.id] ?? const <Tx>[];
    if (excludeId != null) {
      Tx? found;
      for (final t in rows) {
        if (t.id == excludeId || isSplitPart(t)) continue;
        final g = t.rewardGroup;
        if (g != null &&
            resolves(g) &&
            rewardMerchantFor(t) == merchant &&
            _pickedLater(t, than: found)) {
          found = t;
        }
      }
      return found?.rewardGroup;
    }
    return (_d.rewardPicks[card.id] ??= () {
      final latest = <String, Tx>{};
      for (final t in rows) {
        if (t.rewardGroup case final g? when !isSplitPart(t) && resolves(g)) {
          final m = rewardMerchantFor(t);
          if (m != null && _pickedLater(t, than: latest[m])) latest[m] = t;
        }
      }
      return {
        for (final MapEntry(:key, :value) in latest.entries)
          key: value.rewardGroup!,
      };
    }())[merchant];
  }

  /// Whether [t]'s reward pick counts as made after [than]'s, walking a
  /// card's rows oldest first: a timed pick beats an untimed one, the newer
  /// time wins between timed picks, and a later row wins between untimed.
  static bool _pickedLater(Tx t, {required Tx? than}) {
    final before = than?.rewardPickedAt;
    if (than == null || before == null) return true;
    final at = t.rewardPickedAt;
    return at != null && !at.isBefore(before);
  }

  /// The charge [t]'s payment earns on: every part's amount less its
  /// refunds, so a split earns once on its total.
  double rewardAmountOf(Tx t) =>
      splitPartsOf(t).fold(0.0, (s, p) => s + p.amount - refundedFor(p));

  /// Whether [t] earns card rewards: money out, Earns cashback on, not a
  /// split part (its anchor earns for it), and [earnsCardRewards].
  bool earnsOnCard(Tx t) =>
      t.type == TxType.expense &&
      // A card EMI's interest, fee and GST are charges, not purchases.
      t.emiPlanId == null &&
      !t.cashbackOff &&
      !isSplitPart(t) &&
      earnsCardRewards([
        for (final p in splitPartsOf(t)) p.categoryId,
      ], pairId: t.pairId);

  /// The group [t] earns in on [card] ([resolveRewardGroup]). Only for a
  /// card with rewards.
  RewardMatch rewardMatchFor(Account card, Tx t) {
    final merchant = rewardMerchantFor(t);
    return resolveRewardGroup(
      card.rewards!,
      pick: t.rewardGroup,
      remembered: rememberedRewardPick(card, merchant),
      merchant: merchant,
      categoryIds: [for (final p in splitPartsOf(t)) p.categoryId],
    );
  }

  /// Creates an account by hand (no keys yet — link numbers via
  /// [addAccountKey]). Returns the new account's id.
  Future<String> addAccount({
    required String name,
    required AccountType type,
    double? creditLimit,
    String? kind,
    String? kindIcon,
    String? service,
    bool holdsPoints = false,
    double? pointValue,
  }) async {
    final wallet = type == AccountType.wallet;
    final acc = Account(
      id: _newAccountId(),
      name: name.trim(),
      type: type,
      keys: {},
      creditLimit: creditLimit,
      kind: kind,
      kindIcon: kindIcon,
      service: wallet ? service?.trim() : null,
      holdsPoints: wallet && holdsPoints,
      pointValue: wallet && holdsPoints && _validPointValue(pointValue)
          ? pointValue
          : null,
    );
    _accounts.add(acc);
    notifyListeners();
    await _persist(accounts: true);
    return acc.id;
  }

  /// Makes Cash account [id] the one ATM withdrawals go to
  /// ([defaultCashAccount]); every other Cash account stops being it.
  Future<void> setDefaultCash(String id) async {
    for (var i = 0; i < _accounts.length; i++) {
      final a = _accounts[i];
      if (a.isCash) _accounts[i] = a.copyWith(cashDefault: a.id == id);
    }
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Custom kind label + icon for a savings/asset account ("Stocks",
  /// "Gold"…). A null or blank [kind] clears the label back to plain
  /// Savings and keeps [kindIcon], so picking only an icon sticks; with no
  /// [kindIcon] either, the generic Savings look returns.
  Future<void> setAccountKind(
    String id,
    String? kind, {
    String? kindIcon,
  }) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    _accounts[i] = (kind == null || kind.trim().isEmpty)
        ? _accounts[i].copyWith(clearKind: true).copyWith(kindIcon: kindIcon)
        : _accounts[i].copyWith(kind: kind.trim(), kindIcon: kindIcon);
    notifyListeners();
    await _persist(accounts: true);
  }

  static bool _validPointValue(double? v) => v != null && v.isFinite && v > 0;

  /// A wallet's service, money-or-points and ₹ per point. Changing the
  /// value per point re-anchors the balance so the point count holds
  /// (500 points stay 500 points); past rows keep their ₹ amounts.
  Future<void> setWalletDetails(
    String id, {
    String? service,
    bool? holdsPoints,
    double? pointValue,
  }) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1 || !_accounts[i].isWallet) return;
    final before = _accounts[i];
    final points = holdsPoints ?? before.holdsPoints;
    final value = !points
        ? null
        : (_validPointValue(pointValue) ? pointValue : before.pointValue);
    var next = before.copyWith(
      service: service?.trim(),
      holdsPoints: points,
      pointValue: value,
      clearPointValue: value == null,
    );
    final oldPoints = before.pointsOf(accountBalance(before));
    if (oldPoints != null &&
        points &&
        value != null &&
        value != before.pointValue) {
      // Rows dated later today are already in the balance and would be
      // added again after a "now" anchor: take them out of it first.
      final now = DateTime.now();
      var laterToday = 0.0;
      for (final t in transactionsForAccount(id)) {
        if (t.date.isAfter(now) &&
            t.date.isBefore(DateTime(now.year, now.month, now.day + 1))) {
          laterToday += t.type == TxType.income ? t.amount : -t.amount;
        }
      }
      next = next.copyWith(
        manualBalance: oldPoints * value - laterToday,
        manualBalanceAt: now,
      );
    }
    _accounts[i] = next;
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Links an account/card number key (`"BANK:1234"`) to [accountId] so SMS
  /// carrying that fragment resolve to it — past transactions included.
  /// Returns false when another account already owns the key, or when a
  /// wallet or Cash account is asked to own a bank number (both are entered
  /// by hand).
  /// [byHand] records it as typed in ([Account.linkedByHand]); false puts
  /// back a number an SMS made (the Unlink undo).
  Future<bool> addAccountKey(
    String accountId,
    String key, {
    bool byHand = true,
  }) async {
    final k = key.trim().toUpperCase();
    final owner = _keyIndex[k];
    if (owner != null && owner != accountId) return false;
    final i = _accounts.indexWhere((a) => a.id == accountId);
    if (i == -1) return false;
    if (_accounts[i].isWallet || _accounts[i].isCash) return false;
    final a = _accounts[i];
    // A number the account holds already keeps how it was linked: typing
    // in an SMS-made one again doesn't make it hand-linked. Nor does one
    // alerts already used (rows a deleted account left behind).
    final held = a.keys.contains(k);
    final typed = byHand && !_transactions.any((t) => t.acctKey == k);
    _accounts[i] = a.copyWith(
      keys: {...a.keys, k},
      linkedByHand: held
          ? null
          : typed
          ? {...a.linkedByHand, k}
          : ({...a.linkedByHand}..remove(k)),
    );
    _keyIndex[k] = accountId;
    notifyListeners();
    await _persist(accounts: true);
    return true;
  }

  /// Unlinks a number from an account; matching transactions become
  /// unassigned (or get re-adopted by a future auto-created account).
  Future<void> removeAccountKey(String accountId, String key) async {
    final i = _accounts.indexWhere((a) => a.id == accountId);
    if (i == -1) return;
    final keys = {..._accounts[i].keys}..remove(key);
    _accounts[i] = _accounts[i].copyWith(
      keys: keys,
      linkedByHand: {..._accounts[i].linkedByHand}..remove(key),
    );
    _rebuildKeyIndex();
    notifyListeners();
    await _persist(accounts: true);
  }

  Future<void> renameAccount(String id, String name) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    _accounts[i] = _accounts[i].copyWith(name: name.trim());
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Returns false, changing nothing, when [type] is Wallet and the account
  /// can't be one ([canBecomeWallet]), or Cash and the account holds a
  /// number an SMS or a person linked.
  ///
  /// Crossing the wallet line clears "Count as spending" on the account's
  /// rows, so an old setting can't come back from an earlier stint as a
  /// wallet. Leaving it, a wallet takes its "Service · login" as its name.
  ///
  /// To Debit card, [linkedAccountId] is the bank it draws from (null = not
  /// linked yet; one [linkDebitCard] would refuse is dropped). Away from
  /// Debit card the link clears; a bank that stops being one unlinks the
  /// cards drawing from it.
  Future<bool> setAccountType(
    String id,
    AccountType type, {
    String? linkedAccountId,
  }) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return false;
    final before = _accounts[i];
    if (type == AccountType.wallet && !canBecomeWallet(before)) return false;
    // Cash holds hand-assigned rows only: an account with SMS numbers
    // would read as emptied.
    if (type == AccountType.cash &&
        !before.keys.every((k) => k.startsWith('manual:'))) {
      return false;
    }
    final crossing = before.isWallet != (type == AccountType.wallet);
    final leaving = before.isWallet && crossing;
    final toDebit = type == AccountType.debitCard;
    final link = toDebit && _canLinkTo(id, linkedAccountId)
        ? linkedAccountId
        : null;
    // Leaving, the service moves into the name and the wallet fields go,
    // so a later return to Wallet can't read "Amazon Pay · Amazon Pay · me".
    _accounts[i] = before.copyWith(
      type: type,
      name: leaving ? before.displayName : null,
      clearService: leaving,
      holdsPoints: leaving ? false : null,
      clearPointValue: leaving,
      linkedAccountId: link,
      clearLinkedAccountId: link == null,
    );
    if (before.type == AccountType.bank && type != AccountType.bank) {
      _unlinkCardsOf(id);
    }
    var txChanged = false;
    if (crossing) {
      for (var j = 0; j < _transactions.length; j++) {
        final t = _transactions[j];
        if (t.walletCounted && before.keys.contains(t.acctKey)) {
          _transactions[j] = t.copyWith(walletCounted: false);
          txChanged = true;
        }
      }
    }
    // A reminder paying from it can't add its bill on a wallet.
    final reminders = _sanitizeReminders();
    notifyListeners();
    await _persist(accounts: true, tx: txChanged, reminders: reminders);
    return true;
  }

  /// Only an account holding hand-assigned rows alone can be a wallet, and
  /// none of them a transfer: a paired bank leg would stay a transfer while
  /// the wallet leg stopped counting, and a "To savings" row on a savings
  /// account would flip sign and leave the savings totals. Either way the
  /// money would be in no figure at all.
  bool canBecomeWallet(Account a) =>
      a.keys.every((k) => k.startsWith('manual:')) &&
      !_transactions.any(
        (t) =>
            a.keys.contains(t.acctKey) &&
            (t.pairId != null || isTransferCategory(t.categoryId)),
      );

  /// Whether [cardId] may draw from [bankId]: null (no link) always; else
  /// another open bank account.
  bool _canLinkTo(String cardId, String? bankId) {
    if (bankId == null) return true;
    if (bankId == cardId) return false;
    final bank = _accounts.where((a) => a.id == bankId).firstOrNull;
    return bank != null && bank.type == AccountType.bank && !bank.isClosed;
  }

  /// Clears the link on every debit card drawing from [bankId]. The caller
  /// notifies and persists.
  bool _unlinkCardsOf(String bankId) {
    var changed = false;
    for (var j = 0; j < _accounts.length; j++) {
      if (_accounts[j].linkedAccountId == bankId) {
        _accounts[j] = _accounts[j].copyWith(clearLinkedAccountId: true);
        changed = true;
      }
    }
    return changed;
  }

  /// Clears every link that names no account any more, names its own
  /// account, or sits on an account that is not a debit card (an imported
  /// or hand-edited backup). The caller notifies and persists.
  bool _sanitizeAccountLinks() {
    final ids = {for (final a in _accounts) a.id};
    // A link to an account missing while the stored accounts failed to load
    // stays: that account only looks deleted (a merge import adds accounts
    // to the ones that did not load).
    final whole = _loadedWhole('accounts');
    var changed = false;
    for (var j = 0; j < _accounts.length; j++) {
      final a = _accounts[j];
      final link = a.linkedAccountId;
      if (link == null) continue;
      if (a.isDebitCard && link != a.id && (ids.contains(link) || !whole)) {
        continue;
      }
      _accounts[j] = a.copyWith(clearLinkedAccountId: true);
      changed = true;
    }
    return changed;
  }

  /// Links debit card [cardId] to the bank account it draws from, or
  /// unlinks it with a null [bankId]. False, changing nothing, when
  /// [cardId] is not a debit card or [bankId] is not another open bank.
  Future<bool> linkDebitCard(String cardId, String? bankId) async {
    final i = _accounts.indexWhere((a) => a.id == cardId);
    if (i == -1 || !_accounts[i].isDebitCard) return false;
    if (!_canLinkTo(cardId, bankId)) return false;
    _accounts[i] = _accounts[i].copyWith(
      linkedAccountId: bankId,
      clearLinkedAccountId: bankId == null,
    );
    notifyListeners();
    await _persist(accounts: true);
    return true;
  }

  Future<void> setCreditLimit(String id, double? limit) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    // A zero/negative limit isn't a limit: outstanding would read as zero
    // or as credit while money is genuinely owed. Clearing
    // is expressed with null only.
    if (limit != null && (!limit.isFinite || limit <= 0)) return;
    _accounts[i] = limit == null
        ? _accounts[i].copyWith(clearCreditLimit: true)
        : _accounts[i].copyWith(creditLimit: limit);
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Savings goal target. Null clears; zero/negative/non-finite rejected —
  /// a ₹0 goal would render as instantly "reached".
  Future<void> setSavingsGoal(String id, double? amount) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    if (amount != null && (!amount.isFinite || amount <= 0)) return;
    _accounts[i] = amount == null
        ? _accounts[i].copyWith(clearGoalAmount: true)
        : _accounts[i].copyWith(goalAmount: amount);
    notifyListeners();
    await _persist(accounts: true);
  }

  /// The balance below which bank [id] alerts (LowBalanceMonitor); null
  /// turns it off. Refuses what a backup could not carry back.
  Future<void> setLowBalanceAlert(String id, double? amount) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    if (amount != null &&
        (!amount.isFinite || amount <= 0 || amount > SmsTxnParser.maxAmount)) {
      return;
    }
    _accounts[i] = _accounts[i].copyWith(
      lowBalanceAt: amount,
      clearLowBalanceAt: amount == null,
    );
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Turns the missing payment check ([balanceGaps]) on or off for bank
  /// [id].
  Future<void> setGapCheck(String id, {required bool on}) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    _accounts[i] = _accounts[i].copyWith(gapCheckOff: !on);
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Card billing cycle: statement day and payment due day of month. Null
  /// clears the respective day; values outside 1–31 are rejected.
  Future<void> setCardCycle(String id, {int? statementDay, int? dueDay}) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    bool bad(int? d) => d != null && (d < 1 || d > 31);
    if (bad(statementDay) || bad(dueDay)) return;
    _accounts[i] = _accounts[i].copyWith(
      statementDay: statementDay,
      clearStatementDay: statementDay == null,
      dueDay: dueDay,
      clearDueDay: dueDay == null,
    );
    notifyListeners();
    await _persist(accounts: true);
  }

  /// A credit card's reward rules; null clears them. Ignored on any other
  /// account.
  Future<void> setCardRewards(String id, CardRewards? rewards) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1 || !_accounts[i].isCard) return;
    _accounts[i] = _accounts[i].copyWith(
      rewards: rewards,
      clearRewards: rewards == null,
    );
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Raw bill-paid marker (`yyyy-MM` of the natural due date, or null to
  /// clear). The primitive exists so an Undo can restore whatever value was
  /// there before — [markCardBillPaid]/[clearCardBillPaid] are the intents.
  Future<void> setCardBillPaidMonth(String id, String? ym) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    _accounts[i] = ym == null
        ? _accounts[i].copyWith(clearBillPaidMonth: true)
        : _accounts[i].copyWith(billPaidMonth: ym);
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Marks the cycle whose natural due date is [due] as paid — the Upcoming
  /// row moves to the next cycle and its notification stays silent. The
  /// outstanding figure is untouched: it keeps showing live spends.
  Future<void> markCardBillPaid(String id, DateTime due) =>
      setCardBillPaidMonth(id, monthKey(due));

  Future<void> clearCardBillPaid(String id) => setCardBillPaidMonth(id, null);

  /// Marks a credit card's bill paid for each cycle a confirmed payment
  /// paid: money in on the card in [kCardPaymentCategoryId], or the card leg
  /// of a linked transfer, dated in the cycle's payment window. The window
  /// runs from the statement date (30 days before the due date when the
  /// card has no statement day) through [kCardOverdueDays] after the due
  /// date. A payment pays the cycle current on its own date
  /// ([cardBillStatus]), whatever its amount. Only forward:
  /// [Account.billPaidMonth] never moves back. Rows from the last 70 days
  /// only, which covers any window still shown. Returns whether any account
  /// changed; the caller persists.
  bool _markCardCyclesPaid() {
    final now = DateTime.now();
    final since = DateTime(now.year, now.month, now.day - 70);
    final endOfToday = DateTime(now.year, now.month, now.day + 1);
    // Read from the lists, not the derived cache: this runs mid-mutation.
    final cardIndex = {
      for (final (i, a) in _accounts.indexed)
        if (a.isCard) a.id: i,
    };
    if (cardIndex.isEmpty) return false;
    final payments = <int, List<Tx>>{};
    for (final t in _transactions) {
      if (t.pending || t.type != TxType.income) continue;
      if (t.categoryId != kCardPaymentCategoryId && t.pairId == null) continue;
      if (t.date.isBefore(since) || !t.date.isBefore(endOfToday)) continue;
      final i = cardIndex[_keyIndex[t.acctKey]];
      if (i != null) (payments[i] ??= []).add(t);
    }
    var changed = false;
    payments.forEach((i, rows) {
      rows.sort((a, b) => a.date.compareTo(b.date));
      for (final t in rows) {
        final s = cardBillStatus(_accounts[i], t.date);
        if (s == null || s.paidThisCycle) continue;
        final cycle = s.cycleDue;
        // Unpaid, so the shown due is this cycle and so is its statement.
        final opens =
            s.statementDate ??
            DateTime(cycle.year, cycle.month, cycle.day - 30);
        if (t.date.isBefore(opens)) continue;
        final key = monthKey(cycle);
        final was = _accounts[i].billPaidMonth;
        if (was != null && was.compareTo(key) >= 0) continue;
        _accounts[i] = _accounts[i].copyWith(billPaidMonth: key);
        changed = true;
      }
    });
    return changed;
  }

  /// Records a card bill payment the app never saw (paid from an account
  /// without SMS import, or the card's confirmation never arrived): a manual
  /// income row on the card, categorised [kCardPaymentCategoryId], dated
  /// [paidOn] — so outstanding drops by [amount], leaving only later spends.
  /// Also marks the cycle due on [due] paid. When exactly one existing bank
  /// debit matches (same amount to the paise, within [kPairDateWindow] of
  /// [paidOn], not on a card, unpaired, non-spam) the two legs are paired so
  /// the debit stops counting as spend; ambiguity skips the pairing.
  ///
  /// A payment dated before the newest SMS-stated card balance changes
  /// outstanding by nothing — that anchor already reflected it (the
  /// "already registered" case). The returned record carries everything an
  /// Undo needs; null when [accountId] is not a card or [amount] invalid.
  /// One change ([_batch]): listeners hear once and the ledger is saved
  /// once, after the row, its account, the paid mark and the pairing.
  Future<CardPaymentResult?> recordCardPayment({
    required String accountId,
    required double amount,
    required DateTime paidOn,
    required DateTime due,
  }) => _batch(() async {
    final acct = accountById(accountId);
    if (acct == null || !acct.isCard || !amount.isFinite || amount <= 0) {
      return null;
    }
    final prevPaidMonth = acct.billPaidMonth;

    final txId = await addTransaction(
      type: TxType.income,
      categoryId: kCardPaymentCategoryId,
      amount: amount,
      note: 'Card bill payment',
      date: paidOn,
    );
    await assignAccount(txId, accountId);
    await markCardBillPaid(accountId, due);

    // Pending rows are eligible — pairing confirms them, same as the
    // review-card suggestions.
    final cents = (amount * 100).round();
    final candidates = [
      for (final t in _transactions)
        if (t.id != txId &&
            t.type == TxType.expense &&
            t.pairId == null &&
            !t.suspectedSpam &&
            // A split bill, or money lent or paid back, is never a card
            // bill's bank leg: pairing would wipe its people, and the debt.
            !t.isSplit &&
            !t.isPersonMoney &&
            (t.amount * 100).round() == cents &&
            t.date.difference(paidOn).abs() <= kPairDateWindow &&
            switch (accountForKey(t.acctKey)) {
              final Account a => !a.isCard && !a.isWallet,
              null => false,
            })
          t,
    ];
    Tx? bankLegBefore;
    String? pairId;
    if (candidates.length == 1) {
      bankLegBefore = candidates.single;
      pairId = await pairTransactions(bankLegBefore.id, txId);
    }
    return (
      txId: txId,
      pairId: pairId,
      bankLegBefore: bankLegBefore,
      prevPaidMonth: prevPaidMonth,
    );
  });

  /// Turns ATM withdrawal [bankTxId] ([isAtmCandidate]) into a move from
  /// the bank to Cash, as [recordCardPayment] does for a card bill: a manual
  /// Transfer in row on [defaultCashAccount] (a new "Cash" account when
  /// there is none), paired with the bank row so neither counts as spend.
  /// The returned record carries everything [undoCashMoves] needs; null
  /// when the row is gone, is no candidate, or the pairing failed (the leg
  /// and any account made for it are removed again). One change
  /// ([_batch]), as [recordCardPayment] is.
  Future<CashMove?> moveToCash(String bankTxId) => _batch(() async {
    final before = _transactions.where((t) => t.id == bankTxId).firstOrNull;
    if (before == null || !isAtmCandidate(before)) return null;
    var cash = defaultCashAccount;
    String? createdAccountId;
    if (cash == null) {
      createdAccountId = await addAccount(name: 'Cash', type: AccountType.cash);
      cash = accountById(createdAccountId);
      if (cash == null) return null;
    }
    final txId = await addTransaction(
      type: TxType.income,
      categoryId: kTransferInCategoryId,
      amount: before.amount,
      note: 'ATM withdrawal',
      date: before.date,
    );
    await assignAccount(txId, cash.id);
    final pairId = await pairTransactions(before.id, txId);
    if (pairId == null) {
      await deleteTransactions([txId]);
      if (createdAccountId != null) await deleteAccount(createdAccountId);
      return null;
    }
    return (
      txId: txId,
      bankLegBefore: before,
      cashAccountId: cash.id,
      createdAccountId: createdAccountId,
    );
  });

  /// Reverses [moves] ([moveToCash]): deletes the Cash legs, puts the bank
  /// rows back as they were, and deletes each Cash account a move created
  /// that holds no rows and no set balance now.
  Future<void> undoCashMoves(List<CashMove> moves) async {
    if (moves.isEmpty) return;
    await deleteTransactions([for (final m in moves) m.txId]);
    await restoreEditedTransactions([for (final m in moves) m.bankLegBefore]);
    for (final m in moves) {
      final id = m.createdAccountId;
      if (id == null) continue;
      final acct = accountById(id);
      if (acct == null || acct.manualBalance != null) continue;
      if (_transactions.any((t) => acct.keys.contains(t.acctKey))) continue;
      await deleteAccount(id);
    }
  }

  /// User-entered balance (banks) / outstanding (cards). Stamped with "now"
  /// so a later SMS-reported figure takes over again. Null clears it.
  Future<void> setManualBalance(String id, double? value) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1) return;
    _accounts[i] = value == null
        ? _accounts[i].copyWith(clearManualBalance: true)
        : _accounts[i].copyWith(
            manualBalance: value,
            manualBalanceAt: DateTime.now(),
          );
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Puts [before] back whole in place of the stored account with its id:
  /// the Undo of a one-field edit, which restores a balance with the
  /// moment it was set and wallet details with their re-anchored balance.
  /// Does nothing once the account is gone.
  Future<void> restoreAccount(Account before) async {
    final i = _accounts.indexWhere((a) => a.id == before.id);
    if (i == -1) return;
    _accounts[i] = before;
    _rebuildKeyIndex();
    notifyListeners();
    await _persist(accounts: true);
  }

  /// Closes an account: it leaves [openAccounts] (lists, pickers, totals)
  /// but keeps its identity and keys, so existing transactions still resolve
  /// and a late SMS (an FD interest credit) still lands on it instead of
  /// spawning a duplicate account. The inverse of [reopenAccount].
  Future<void> closeAccount(String id) async {
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1 || _accounts[i].isClosed) return;
    _accounts[i] = _accounts[i].copyWith(closedAt: DateTime.now());
    notifyListeners();
    await _persist(accounts: true);
  }

  /// The imports that waited because the account was closed
  /// ([HoldReason.closedAccount]) are tested again, as after a confirm
  /// ([_countNowSure]): those nothing else holds count, marked new, and
  /// [takeReleased] hands them out for an Undo; the rest wait in the group
  /// their reason now names. Only this account's rows are tested.
  /// [retest] false is the Undo of a close: the account goes back as it
  /// was and no row changes, since a row the user parked in review reads as
  /// held for the closed account too and must not count.
  Future<void> reopenAccount(String id, {bool retest = true}) async {
    _released.clear();
    final i = _accounts.indexWhere((a) => a.id == id);
    if (i == -1 || !_accounts[i].isClosed) return;
    _accounts[i] = _accounts[i].copyWith(clearClosedAt: true);
    if (!retest) {
      notifyListeners();
      await _persist(accounts: true);
      return;
    }
    final reminders = _countNowSure(onKeys: _accounts[i].keys);
    final counted = _released.isNotEmpty;
    if (counted) _markCardCyclesPaid();
    notifyListeners();
    await _persist(accounts: true, tx: counted, reminders: reminders);
  }

  /// Folds [sourceId] into [targetId]: the target absorbs all of the source's
  /// keys (so its transactions resolve to the target) and the source is
  /// removed. Transactions are never rewritten. A saved filter, a favourite
  /// or a reminder on the source is on the target from then on.
  Future<void> mergeAccounts(String sourceId, String targetId) async {
    if (sourceId == targetId) return;
    final si = _accounts.indexWhere((a) => a.id == sourceId);
    final ti = _accounts.indexWhere((a) => a.id == targetId);
    if (si == -1 || ti == -1) return;
    // Wallets and money accounts never fuse: bank numbers would land on a
    // wallet, or wallet rows would start counting.
    if (_accounts[si].isWallet != _accounts[ti].isWallet) return;
    // Cash holds hand-assigned rows only: a bank's numbers must not land on it.
    if (_accounts[si].isCash != _accounts[ti].isCash) return;
    final merged = {..._accounts[ti].keys, ..._accounts[si].keys};
    _accounts[ti] = _accounts[ti].copyWith(
      keys: merged,
      linkedByHand: {
        ..._accounts[ti].linkedByHand,
        ..._accounts[si].linkedByHand,
      },
      // An alert the user asked for stays one, unless the target has its own.
      lowBalanceAt: _accounts[ti].lowBalanceAt ?? _accounts[si].lowBalanceAt,
      // A card's EMI plans go with its rows onto a card.
      emiPlans: _accounts[ti].isCard
          ? List.unmodifiable([
              ..._accounts[ti].emiPlans,
              ..._accounts[si].emiPlans,
            ])
          : null,
    );
    _accounts.removeAt(si);
    // A hand-assigned row deleted earlier comes back, on Undo, where its key
    // went with the source's other keys ([_restoreManualKeys]).
    _manualKeyOwners.updateAll(
      (_, owner) => owner == sourceId ? targetId : owner,
    );
    // Debit cards drawing from the source draw from the target now when it
    // is a bank. Otherwise (a bank merged into a card, savings or its own
    // card) they drop the link: kept, it would wake again if that account
    // later became a bank.
    final targetIsBank = _accounts.any(
      (a) => a.id == targetId && a.type == AccountType.bank,
    );
    for (var j = 0; j < _accounts.length; j++) {
      final a = _accounts[j];
      if (a.linkedAccountId != sourceId) continue;
      _accounts[j] = targetIsBank && a.id != targetId
          ? a.copyWith(linkedAccountId: targetId)
          : a.copyWith(clearLinkedAccountId: true);
    }
    final filtersChanged = _editSavedFilters(
      (f) => f.accountId == sourceId ? f.copyWith(accountId: targetId) : f,
    );
    final favouritesChanged = _editFavourites(
      (f) => f.accountId == sourceId ? f.copyWith(accountId: targetId) : f,
    );
    // Left on the source, a reminder would point at an account that no
    // longer exists, as importData already avoids for a folded account.
    var remindersChanged = false;
    for (var j = 0; j < _reminders.length; j++) {
      if (_reminders[j].accountId != sourceId) continue;
      _reminders[j] = _reminders[j].copyWith(accountId: targetId);
      remindersChanged = true;
    }
    _rebuildKeyIndex();
    notifyListeners();
    await _persist(
      accounts: true,
      marks: filtersChanged || favouritesChanged,
      reminders: remindersChanged,
    );
  }

  /// Deletes an account. Its transactions remain but become unassigned
  /// (their acctKey no longer resolves to any account).
  Future<void> deleteAccount(String id) async {
    final gone = _accounts.where((a) => a.id == id).firstOrNull;
    _accounts.removeWhere((a) => a.id == id);
    // A hand-assigned row deleted from it earlier comes back, on Undo,
    // unassigned like the account's other rows: no account takes its key.
    _manualKeyOwners.removeWhere((_, owner) => owner == id);
    // Its debit cards count on their own until linked again.
    _unlinkCardsOf(id);
    _rebuildKeyIndex();
    // A deleted wallet's rows are unassigned now: their "Count as spending"
    // means nothing, and must not come back if one lands on a wallet again.
    var txChanged = false;
    if (gone != null && gone.isWallet) {
      for (var j = 0; j < _transactions.length; j++) {
        final t = _transactions[j];
        if (t.walletCounted && gone.keys.contains(t.acctKey)) {
          _transactions[j] = t.copyWith(walletCounted: false);
          txChanged = true;
        }
      }
    }
    // Reminders paying from it now add their expenses on no account.
    final reminders = _sanitizeReminders();
    final favourites = _editFavourites(
      (f) => f.accountId == id ? f.copyWith(clearAccountId: true) : f,
    );
    notifyListeners();
    await _persist(
      accounts: true,
      reminders: reminders,
      tx: txChanged,
      marks: favourites,
    );
  }

  /// Assigns a transaction to [accountId], moving ONLY that transaction.
  ///
  /// It used to hand the target account the transaction's own acctKey. For an
  /// SMS entry that key (`"ICICI:246"`) is shared by every alert about that
  /// real-world account — so reassigning one transaction silently rerouted
  /// all of them, past and future, to the chosen account. A synthetic
  /// per-transaction key moves exactly one row and nothing else.
  ///
  /// The SMS-stated balance is dropped on a move: it described the account
  /// the alert was about, and as an anchor it would overwrite the target
  /// account's balance with another bank's figure.
  ///
  /// A split part moves with every part of its payment.
  Future<void> assignAccount(String txId, String accountId) async {
    final ai = _accounts.indexWhere((a) => a.id == accountId);
    if (ai == -1) return;
    final ids = _withSplitSiblings({txId});
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      if (ids.contains(_transactions[i].id) && _assignInPlace(i, ai)) {
        changed = true;
      }
    }
    if (!changed) return;
    _moveEmiPlansWithRows(ids, ai);
    notifyListeners();
    await _persist(tx: true, accounts: true, accountsFirst: true);
  }

  /// [ids] plus every other part of the split payments they name, read
  /// from the ledger itself: a bulk date, Count in or account change must
  /// never pull one part away from its payment.
  Set<String> _withSplitSiblings(Set<String> ids) {
    final splits = {
      for (final t in _transactions)
        if (t.splitId != null && ids.contains(t.id)) t.splitId,
    };
    if (splits.isEmpty) return ids;
    return {
      ...ids,
      for (final t in _transactions)
        if (splits.contains(t.splitId)) t.id,
    };
  }

  /// The rows [ids] name plus every other part of their split payments, in
  /// ledger order: the rows a bulk date or Count in change touches, so its
  /// Undo snapshot holds them all.
  List<Tx> withSplitSiblings(Iterable<String> ids) {
    final all = _withSplitSiblings(ids.toSet());
    return [
      for (final t in _transactions)
        if (all.contains(t.id)) t,
    ];
  }

  /// The move itself, shared by [assignAccount] and [assignAccountToMany].
  /// Returns false when the transaction already resolves to the target, when
  /// a transfer leg would land on a wallet (see [canBecomeWallet]), or when
  /// someone else paid it: it came out of no account.
  /// Caller is responsible for notifyListeners + _persist.
  bool _assignInPlace(int ti, int ai) {
    final t = _transactions[ti];
    final accountId = _accounts[ai].id;
    // Already resolves there — leave the key structure untouched.
    if (t.acctKey != null && _keyIndex[t.acctKey] == accountId) return false;
    if (t.pairId != null && _accounts[ai].isWallet) return false;
    if (t.isFriendPaid) return false;
    final key = 'manual:${t.id}';
    // A previous by-hand assignment may have parked this synthetic key in
    // another account's key set; retract it so exactly one account owns it.
    if (t.acctKey == key) {
      final prev = _accounts.indexWhere((a) => a.keys.contains(key));
      if (prev != -1 && _accounts[prev].id != accountId) {
        _accounts[prev] = _accounts[prev].copyWith(
          keys: {..._accounts[prev].keys}..remove(key),
        );
      }
    }
    // The stated "Avl Bal" describes the account the SMS was about. It may
    // only travel with the move when that account IS the target — i.e. the
    // key this row's own SMS derives is owned by the target account. A null
    // or foreign derivation means the figure belongs to some other account
    // and must not become an anchor on this one.
    var keepBalance = false;
    if (t.balanceAfter != null) {
      final (derivedKey, _) = SmsTxnParser.accountKeyOf(t.sender, t.smsText);
      keepBalance =
          derivedKey != null && _accounts[ai].keys.contains(derivedKey);
    }
    _transactions[ti] = t.copyWith(
      acctKey: key,
      clearBalanceAfter: !keepBalance,
      // "Count as spending" is a wallet setting: off a wallet it resets, so
      // a row moved back onto one starts uncounted again.
      walletCounted: _accounts[ai].isWallet && t.walletCounted,
    );
    _accounts[ai] = _accounts[ai].copyWith(keys: {..._accounts[ai].keys, key});
    _keyIndex[key] = accountId;
    return true;
  }

  // --- Bulk edits -------------------------------------------------------

  /// Whether filing [t] under [categoryId] is refused: a purchase with a
  /// refund can't become money paid back to someone, which takes no refund,
  /// so its refund would count as income again ([linkRepayment] leaves such
  /// a row out too).
  bool refundStopsMove(Tx t, String categoryId) =>
      _refundKeeps(refundedFor(t), categoryId);

  /// [refundStopsMove] for a row with [refunded] of it paid back.
  static bool _refundKeeps(double? refunded, String categoryId) =>
      categoryId == kPaidBackCategoryId && (refunded ?? 0) > 0;

  /// Applies [categoryId] to every transaction in [ids] whose type matches
  /// the category's type — an expense category cannot land on an income row —
  /// and that [refundStopsMove] lets go, each as [Tx.movedTo] files it.
  /// A part of a category split takes only a category [isSplitPartCategory]
  /// allows, so a money-in part never becomes a friend's repayment.
  /// Returns how many rows changed.
  ///
  /// [looked] when the user answered for these rows one by one: each is no
  /// longer new, and one made a transfer drops its payee, as a save of its
  /// edit sheet does.
  Future<int> setCategoryForMany(
    Set<String> ids,
    String categoryId, {
    bool looked = false,
  }) async {
    final cat = categoryById(categoryId);
    final catType = cat.type;
    final intoTransfer = isTransferCategory(categoryId);
    var changed = 0;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (!ids.contains(t.id) || t.type != catType) continue;
      if (t.categoryId == categoryId) continue;
      if (t.splitId != null && !isSplitPartCategory(cat, t.type)) continue;
      if (refundStopsMove(t, categoryId)) continue;
      // Without the sanitizer, bulk-moving a split row into "To savings"
      // kept a stale share that resurfaced if the row later moved back.
      _transactions[i] = _sanitizeSplit(
        t
            .movedTo(cat)
            .copyWith(
              userCategorized: true,
              categoryGuessed: false,
              unseen: looked ? false : null,
              payee: looked && intoTransfer ? '' : null,
            ),
      );
      changed++;
    }
    if (changed > 0) {
      // Legs moved out of the transfer categories stop being a pair.
      if (!intoTransfer) _clearOrphanPairs();
      notifyListeners();
      await _persist(tx: true);
    }
    return changed;
  }

  /// Bulk [assignAccount] — one notification and one write for the whole
  /// selection. Returns how many rows actually moved. A reward pick names
  /// the old card's group, so it goes.
  Future<int> assignAccountToMany(Set<String> ids, String accountId) async {
    final ai = _accounts.indexWhere((a) => a.id == accountId);
    if (ai == -1) return 0;
    ids = _withSplitSiblings(ids);
    var changed = 0;
    for (var i = 0; i < _transactions.length; i++) {
      if (!ids.contains(_transactions[i].id)) continue;
      if (_assignInPlace(i, ai)) {
        changed++;
        if (_transactions[i].rewardGroup != null) {
          _transactions[i] = _transactions[i].copyWith(clearRewardGroup: true);
        }
      }
    }
    if (changed > 0) {
      _moveEmiPlansWithRows(ids, ai);
      notifyListeners();
      await _persist(tx: true, accounts: true, accountsFirst: true);
    }
    return changed;
  }

  // --- Tags ------------------------------------------------------------------

  /// Every tag on a confirmed row, most recently used first. The spelling
  /// shown is the oldest row's. Confirmed only, like [tagSummaries] and the
  /// Transactions list, so the hub count, the filter chips and the Tags tab
  /// always agree; a pending import's tags join once it is confirmed, and
  /// until then a tag only pending imports carry is in [emptyTags].
  List<TagUse> get allTags => _d.tagUses ??= () {
    final byKey = <String, TagUse>{};
    for (final (t, _) in _ordered) {
      for (final tag in t.tags) {
        final k = tagKey(tag);
        final seen = byKey[k];
        byKey[k] = seen == null
            ? (tag: tag, count: 1, lastUsed: t.date)
            : (
                tag: seen.tag,
                count: seen.count + 1,
                lastUsed: t.date.isAfter(seen.lastUsed)
                    ? t.date
                    : seen.lastUsed,
              );
      }
    }
    return List<TagUse>.unmodifiable(
      byKey.values.toList()..sort((a, b) => b.lastUsed.compareTo(a.lastUsed)),
    );
  }();

  /// The tags (by [tagKey]) on at least one row the Spending heatmap counts,
  /// by [expenseByDayInMonth]'s rule: confirmed spending, not a transfer,
  /// counted in totals, not refunded in full. The heatmap offers only these;
  /// a tag found only on transfers or income would always show nothing.
  Set<String> get heatmapTagKeys => _d.heatmapTagKeys ??= {
    for (final (t, _) in _ordered)
      if (t.tags.isNotEmpty &&
          t.type == TxType.expense &&
          !isTransferCategory(t.categoryId) &&
          countsInTotals(t) &&
          !(netSpendOf(t) < 0.005 && refundedFor(t) > 0))
        for (final tag in t.tags) tagKey(tag),
  };

  /// All-time figures per tag over confirmed rows, most recently used
  /// first — the Tags tab.
  List<TagSummary> get tagSummaries => _d.tagSummaries ??= () {
    // One spelling per tag everywhere: the one [allTags] shows.
    final spelling = {for (final u in allTags) tagKey(u.tag): u.tag};
    final byKey = <String, TagSummary>{};
    for (final t in transactions) {
      // By tags' money-out rule: expense rows (only the user's share of a
      // split) plus money-out transfers in full. Income, money-in
      // transfers, money lent or paid back and an uncounted wallet row
      // carry the tag at no spend.
      final spend =
          t.type == TxType.expense && !t.isMoneyToPerson && countsInTotals(t)
          ? (isTransferCategory(t.categoryId) ? t.amount : netSpendOf(t))
          : 0.0;
      for (final tag in t.tags) {
        final k = tagKey(tag);
        final s = byKey[k];
        byKey[k] = s == null
            ? (
                tag: spelling[k] ?? tag,
                spent: spend,
                count: 1,
                first: t.date,
                last: t.date,
              )
            : (
                tag: s.tag,
                spent: s.spent + spend,
                count: s.count + 1,
                first: t.date.isBefore(s.first) ? t.date : s.first,
                last: t.date.isAfter(s.last) ? t.date : s.last,
              );
      }
    }
    return List<TagSummary>.unmodifiable(
      byKey.values.toList()..sort((a, b) => b.last.compareTo(a.last)),
    );
  }();

  /// Money out per tag in [month], largest first. A row with two tags
  /// counts under both. Like By group, money-out transfers count too: a
  /// tag used only on "To savings" rows still shows. Income, money-in
  /// transfers, money lent or paid back and uncounted wallet rows are left
  /// out.
  List<TagSpend> expenseByTagInMonth(DateTime month) {
    final key = month.year * 12 + month.month;
    return _d.tagSpendByMonth[key] ??= _tagSpend(_byMonth[key] ?? const <Tx>[]);
  }

  /// [expenseByTagInMonth] across [year].
  List<TagSpend> expenseByTagInYear(int year, {int startMonth = 1}) =>
      _d.tagSpendByYear[year * 100 + startMonth] ??= _tagSpend([
        for (final m in _monthsOf(year, startMonth))
          ...?_byMonth[m.year * 12 + m.month],
      ]);

  List<TagSpend> _tagSpend(List<Tx> rows) {
    final spelling = {for (final u in allTags) tagKey(u.tag): u.tag};
    final spent = <String, double>{};
    for (final t in rows) {
      if (t.type != TxType.expense || t.isMoneyToPerson || !countsInTotals(t)) {
        continue;
      }
      final amount = isTransferCategory(t.categoryId)
          ? t.amount
          : netSpendOf(t);
      if (amount <= 0) continue;
      for (final tag in t.tags) {
        final k = tagKey(tag);
        spent[k] = (spent[k] ?? 0) + amount;
      }
    }
    return List<TagSpend>.unmodifiable(
      [
        for (final e in spent.entries)
          (tag: spelling[e.key] ?? e.key, spent: e.value),
      ]..sort((a, b) {
        final bySpend = b.spent.compareTo(a.spent);
        return bySpend != 0 ? bySpend : tagKey(a.tag).compareTo(tagKey(b.tag));
      }),
    );
  }

  /// Rewrites the tags of every row [where] matches through [edit], in one
  /// notification and one write. Returns the rows as they were, for Undo
  /// via [restoreEditedTransactions].
  Future<List<Tx>> _editTags(
    bool Function(Tx t) where,
    List<String> Function(List<String> tags) edit,
  ) async {
    final before = <Tx>[];
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (!where(t)) continue;
      final next = normalizeTags(edit(t.tags));
      if (listEquals(next, t.tags)) continue;
      before.add(t);
      _transactions[i] = t.copyWith(tags: next);
    }
    if (before.isNotEmpty) {
      notifyListeners();
      await _persist(tx: true);
    }
    return before;
  }

  /// Adds [add] to and removes [remove] from every row in [ids] (the bulk
  /// Tag action). A row already at [kMaxTagsPerTx] keeps its first ones.
  Future<List<Tx>> setTagsForMany(
    Set<String> ids, {
    Set<String> add = const {},
    Set<String> remove = const {},
  }) {
    final removeKeys = {for (final r in remove) tagKey(r)};
    return _editTags(
      (t) => ids.contains(t.id),
      (tags) => [
        for (final tag in tags)
          if (!removeKeys.contains(tagKey(tag))) tag,
        ...add,
      ],
    );
  }

  /// Renames tag [from] to [to] on every row. When [to] already exists the
  /// two merge: its rows take [to]'s spelling too, and normalizeTags drops
  /// the duplicate on rows that had both. The colour follows the rename,
  /// unless [to] already has one of its own, and so do the budgets on
  /// either tag ([restoreBudgets] undoes that). Saved tags follow the
  /// rename: one [to] in place of the first of them. So do the tags rules
  /// add ([ClassifierRule.tags]; [restoreRules] undoes that), the tags
  /// saved filters hold ([restoreSavedFilters] undoes that) and the tags
  /// favourites fill in ([restoreFavouriteTags] undoes that).
  Future<List<Tx>> renameTag(String from, String to) async {
    final keys = {tagKey(from), tagKey(to)};
    final fromKey = tagKey(from);
    final toKey = tagKey(to);
    var colourMoved = false;
    if (fromKey != toKey) {
      final colour = _tagColors.remove(fromKey);
      if (colour != null) {
        _tagColors.putIfAbsent(toKey, () => colour);
        colourMoved = true;
      }
    }
    var savedChanged = false;
    final savedAt = _savedTags.indexWhere((t) => keys.contains(tagKey(t)));
    if (savedAt >= 0) {
      final savedBefore = List.of(_savedTags);
      _savedTags
        ..removeWhere((t) => keys.contains(tagKey(t)))
        ..insert(savedAt, to);
      savedChanged = !listEquals(savedBefore, _savedTags);
    }
    var budgetsMoved = false;
    for (var i = 0; i < _budgets.length; i++) {
      final b = _budgets[i];
      if (b.tag == null || !keys.contains(tagKey(b.tag!))) continue;
      _budgets[i] = b.copyWith(tag: to);
      budgetsMoved = true;
    }
    final rulesChanged = _editRuleTags(
      (tags) => [for (final tag in tags) keys.contains(tagKey(tag)) ? to : tag],
    );
    final favouritesChanged = _editFavouriteTags(
      (tags) => [for (final tag in tags) keys.contains(tagKey(tag)) ? to : tag],
    );
    // A saved filter holds tag keys: the old key becomes the new one, once.
    final filtersChanged =
        fromKey != toKey &&
        _editSavedFilters((f) {
          if (!f.tags.contains(fromKey)) return f;
          final renamed = {for (final k in f.tags) k == fromKey ? toKey : k};
          return f.copyWith(tags: renamed.toList()..sort());
        });
    final before = await _editTags(
      (t) => t.tags.any((tag) => keys.contains(tagKey(tag))),
      (tags) => [for (final tag in tags) keys.contains(tagKey(tag)) ? to : tag],
    );
    if (colourMoved ||
        budgetsMoved ||
        savedChanged ||
        rulesChanged ||
        filtersChanged ||
        favouritesChanged) {
      if (before.isEmpty) notifyListeners();
      await _persist(
        marks:
            colourMoved || savedChanged || filtersChanged || favouritesChanged,
        budgets: budgetsMoved,
        rules: rulesChanged,
      );
    }
    return before;
  }

  /// Rewrites every item of [list] through [edit], which hands back the
  /// item itself when it has nothing to change. Returns whether one
  /// changed; the caller notifies and persists.
  static bool _editEach<T>(List<T> list, T Function(T item) edit) {
    var changed = false;
    for (var i = 0; i < list.length; i++) {
      final next = edit(list[i]);
      if (identical(next, list[i])) continue;
      list[i] = next;
      changed = true;
    }
    return changed;
  }

  bool _editSavedFilters(SavedFilter Function(SavedFilter f) edit) =>
      _editEach(_savedFilters, edit);

  bool _editFavourites(Favourite Function(Favourite f) edit) =>
      _editEach(_favourites, edit);

  /// Rewrites the tags every rule adds through [edit], as [_editTags] does
  /// for rows. Returns whether a rule changed; the caller notifies and
  /// persists.
  bool _editRuleTags(List<String> Function(List<String> tags) edit) {
    var changed = false;
    for (var i = 0; i < _rules.length; i++) {
      final r = _rules[i];
      if (r.tags.isEmpty) continue;
      final next = normalizeTags(edit(r.tags));
      if (listEquals(next, r.tags)) continue;
      _rules[i] = r.copyWith(tags: next);
      changed = true;
    }
    return changed;
  }

  /// [_editRuleTags] for the tags favourites fill in.
  bool _editFavouriteTags(List<String> Function(List<String> tags) edit) =>
      _editFavourites((f) {
        final next = normalizeTags(edit(f.tags));
        return listEquals(next, f.tags) ? f : f.copyWith(tags: next);
      });

  /// Removes tag [tag] from every row that carries it, its colour, the
  /// saved tag and the budgets on it ([restoreBudgets] undoes that), and
  /// from the tags rules add ([restoreRules] undoes that), the tags saved
  /// filters hold ([restoreSavedFilters] undoes that) and the tags
  /// favourites fill in ([restoreFavouriteTags] undoes that). Their
  /// alert markers stay, so an Undo does not re-send alerts.
  Future<List<Tx>> deleteTag(String tag) async {
    final k = tagKey(tag);
    final hadColour = _tagColors.remove(k) != null;
    final savedCount = _savedTags.length;
    _savedTags.removeWhere((t) => tagKey(t) == k);
    final savedGone = _savedTags.length != savedCount;
    final budgetCount = _budgets.length;
    _budgets.removeWhere((b) => b.tag != null && tagKey(b.tag!) == k);
    final budgetsGone = _budgets.length != budgetCount;
    final rulesChanged = _editRuleTags(
      (tags) => [
        for (final x in tags)
          if (tagKey(x) != k) x,
      ],
    );
    final filtersChanged = _editSavedFilters((f) {
      if (!f.tags.contains(k)) return f;
      return f.copyWith(tags: f.tags.where((x) => x != k).toList());
    });
    final favouritesChanged = _editFavouriteTags(
      (tags) => [
        for (final x in tags)
          if (tagKey(x) != k) x,
      ],
    );
    final before = await _editTags(
      (t) => t.tags.any((x) => tagKey(x) == k),
      (tags) => [
        for (final x in tags)
          if (tagKey(x) != k) x,
      ],
    );
    if (hadColour ||
        budgetsGone ||
        savedGone ||
        rulesChanged ||
        filtersChanged ||
        favouritesChanged) {
      if (before.isEmpty) notifyListeners();
      await _persist(
        marks: hadColour || savedGone || filtersChanged || favouritesChanged,
        budgets: budgetsGone,
        rules: rulesChanged,
      );
    }
    return before;
  }

  /// Puts the budget list back to [snapshot] (a [budgets] read taken before
  /// a tag rename or delete), for that action's Undo.
  Future<void> restoreBudgets(List<SpendBudget> snapshot) async {
    if (listEquals(snapshot, _budgets)) return;
    _budgets
      ..clear()
      ..addAll(snapshot);
    notifyListeners();
    await _persist(budgets: true);
  }

  /// [tag]'s colour, or null for the theme default.
  Color? tagColor(String tag) {
    final v = _tagColors[tagKey(tag)];
    return v == null ? null : Color(v);
  }

  /// Every tag colour, for an Undo to put back with [restoreTagColors].
  Map<String, int> get tagColorSnapshot => Map.of(_tagColors);

  /// Sets or, with null, clears [tag]'s colour.
  Future<void> setTagColor(String tag, Color? color) async {
    final k = tagKey(tag);
    final value = color?.toARGB32();
    if (_tagColors[k] == value) return;
    if (value == null) {
      _tagColors.remove(k);
    } else {
      _tagColors[k] = value;
    }
    notifyListeners();
    await _persist(marks: true);
  }

  Future<void> restoreTagColors(Map<String, int> snapshot) async {
    if (mapEquals(snapshot, _tagColors)) return;
    _tagColors
      ..clear()
      ..addAll(snapshot);
    notifyListeners();
    await _persist(marks: true);
  }

  /// Tags made with New tag, in the order made, for an Undo to put back
  /// with [restoreSavedTags].
  List<String> get savedTags => List.unmodifiable(_savedTags);

  /// Tags no confirmed row carries: saved tags, newest first, then tags
  /// only imports waiting in review carry ([pendingTagCounts]), most
  /// recent first. The Tags tab's rows with no spend; the hub counts them
  /// with [allTags].
  List<String> get emptyTags {
    final used = {for (final u in allTags) tagKey(u.tag)};
    final out = <String>[];
    for (final t in [..._savedTags.reversed, ...pendingTagCounts.keys]) {
      if (used.add(tagKey(t))) out.add(t);
    }
    return out;
  }

  /// Tags only imports waiting in review carry, suspected spam aside, with
  /// how many of them carry each, most recent first. None of them counts
  /// in a figure until confirmed.
  Map<String, int> get pendingTagCounts => _d.pendingTags ??= () {
    final used = {for (final u in allTags) tagKey(u.tag)};
    final spelling = <String, String>{};
    final counts = <String, int>{};
    // Newest first, so the first spelling met is the newest row's.
    for (final t in pendingTransactions) {
      if (t.suspectedSpam) continue;
      for (final tag in t.tags) {
        final k = tagKey(tag);
        if (used.contains(k)) continue;
        spelling.putIfAbsent(k, () => tag);
        counts[k] = (counts[k] ?? 0) + 1;
      }
    }
    return Map<String, int>.unmodifiable({
      for (final e in spelling.entries) e.value: counts[e.key]!,
    });
  }();

  /// Every tag for a tag field to suggest: used tags, most recent first,
  /// then saved tags with no payments. Saved tags take at most 4 of the
  /// first 8, the picks [TagInput] shows; typed text still matches all.
  List<String> get tagSuggestions {
    final used = [for (final u in allTags) u.tag];
    final empty = emptyTags;
    final n = math.min(4, empty.length);
    return [
      ...used.take(8 - n),
      ...empty.take(n),
      ...used.skip(8 - n),
      ...empty.skip(n),
    ];
  }

  /// Saves [name] as a tag before any payment carries it, with [colour]
  /// when given. False for a blank name or one a tag already has,
  /// ignoring case.
  Future<bool> addSavedTag(String name, Color? colour) async {
    final tag = normalizeTags([name]).firstOrNull;
    if (tag == null) return false;
    final k = tagKey(tag);
    if (allTags.any((u) => tagKey(u.tag) == k) ||
        _savedTags.any((t) => tagKey(t) == k)) {
      return false;
    }
    _savedTags.add(tag);
    if (colour != null) _tagColors[k] = colour.toARGB32();
    notifyListeners();
    await _persist(marks: true);
    return true;
  }

  /// Puts the saved tags back to [snapshot] (a [savedTags] read taken
  /// before a tag rename or delete), for that action's Undo.
  Future<void> restoreSavedTags(List<String> snapshot) async {
    if (listEquals(snapshot, _savedTags)) return;
    _savedTags
      ..clear()
      ..addAll(snapshot);
    notifyListeners();
    await _persist(marks: true);
  }

  // --- Saved filters ---------------------------------------------------------

  /// Filters saved from the Transactions filters sheet, in the order saved.
  List<SavedFilter> get savedFilters => List.unmodifiable(_savedFilters);

  /// An id for a filter about to be saved with [saveFilter].
  String newSavedFilterId() =>
      'flt_${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';

  /// Adds [filter], or replaces the saved one with the same id in place.
  Future<void> saveFilter(SavedFilter filter) async {
    final i = _savedFilters.indexWhere((f) => f.id == filter.id);
    if (i == -1) {
      _savedFilters.add(filter);
    } else {
      _savedFilters[i] = filter;
    }
    notifyListeners();
    await _persist(marks: true);
  }

  Future<void> deleteSavedFilter(String id) async {
    final count = _savedFilters.length;
    _savedFilters.removeWhere((f) => f.id == id);
    if (_savedFilters.length == count) return;
    notifyListeners();
    await _persist(marks: true);
  }

  /// Puts the saved filters back to [snapshot] (a [savedFilters] read taken
  /// before a tag rename or delete), for that action's Undo.
  Future<void> restoreSavedFilters(List<SavedFilter> snapshot) async {
    if (listEquals(snapshot, _savedFilters)) return;
    _savedFilters
      ..clear()
      ..addAll(snapshot);
    notifyListeners();
    await _persist(marks: true);
  }

  // --- Favourites ------------------------------------------------------------

  /// Payments saved to start a new entry from, in the order saved.
  List<Favourite> get favourites => List.unmodifiable(_favourites);

  /// An id for a favourite about to be saved with [saveFavourite].
  String newFavouriteId() =>
      'fav_${DateTime.now().microsecondsSinceEpoch}_${_idSeq++}';

  /// Adds [favourite], or replaces the saved one with the same id in place.
  /// A new one past [kMaxFavourites] is not added.
  Future<void> saveFavourite(Favourite favourite) async {
    final i = _favourites.indexWhere((f) => f.id == favourite.id);
    if (i != -1) {
      _favourites[i] = favourite;
    } else if (_favourites.length < kMaxFavourites) {
      _favourites.add(favourite);
    } else {
      return;
    }
    notifyListeners();
    await _persist(marks: true);
  }

  Future<void> deleteFavourite(String id) async {
    final count = _favourites.length;
    _favourites.removeWhere((f) => f.id == id);
    if (_favourites.length == count) return;
    notifyListeners();
    await _persist(marks: true);
  }

  /// Puts each favourite's tags back to those in [snapshot] (a [favourites]
  /// read taken before a tag rename or delete), for that action's Undo. One
  /// saved, edited or deleted since stays so.
  Future<void> restoreFavouriteTags(List<Favourite> snapshot) async {
    final tags = {for (final f in snapshot) f.id: f.tags};
    final changed = _editFavourites((f) {
      final before = tags[f.id];
      return before == null || listEquals(before, f.tags)
          ? f
          : f.copyWith(tags: before);
    });
    if (!changed) return;
    notifyListeners();
    await _persist(marks: true);
  }

  // --- Subscriptions marked by hand -----------------------------------------

  /// Merchants marked as subscriptions: [recurringKeyOf] key to its cycle.
  /// Detection counts them from their first payment (recurring_detector).
  Map<String, SubscriptionCycle> get subscriptionPins =>
      Map.unmodifiable(_subscriptionPins);

  /// [key]'s mark, without copying the whole map.
  SubscriptionCycle? subscriptionPinOf(String key) => _subscriptionPins[key];

  /// Marks (a cycle) or unmarks (null) each key in [changes].
  Future<void> setSubscriptionPins(
    Map<String, SubscriptionCycle?> changes,
  ) async {
    var changed = false;
    for (final e in changes.entries) {
      final cycle = e.value;
      if (_subscriptionPins[e.key] == cycle) continue;
      if (cycle == null) {
        _subscriptionPins.remove(e.key);
      } else {
        _subscriptionPins[e.key] = cycle;
      }
      changed = true;
    }
    if (!changed) return;
    notifyListeners();
    await _persist(marks: true);
  }

  /// What [setSubscriptionPins] would overwrite for [keys], to hand back to
  /// it for an Undo that leaves every other key alone.
  Map<String, SubscriptionCycle?> subscriptionPinsBefore(
    Iterable<String> keys,
  ) => {for (final k in keys) k: _subscriptionPins[k]};

  // --- Who owes who ---------------------------------------------------------

  static double _paise(double x) => (x * 100).round() / 100;

  /// Everyone named on a confirmed split, loan or repayment: who owes the
  /// user, largest first, then who the user owes, largest first, then the
  /// rest, most recent first. Splits without names count toward nobody.
  List<PersonBalance> get peopleBalances => _d.people ??= _computePeople();

  List<PersonBalance> _computePeople() {
    // Each person's debts, and their repayments with no share.
    final rows = <String, List<(Tx, SplitShare?)>>{};
    final names = <String, String>{};
    final last = <String, DateTime>{};
    // The newest row's spelling names the person.
    void seen(String name, DateTime date) {
      final k = personKey(name);
      final prev = last[k];
      if (prev != null && date.isBefore(prev)) return;
      names[k] = name;
      last[k] = date;
    }

    // Oldest first, so each person's shares queue up in the order
    // repayments pay them off.
    for (final (t, _) in _ordered) {
      void add(String name, SplitShare? share) {
        (rows[personKey(name)] ??= []).add((t, share));
        seen(name, t.date);
      }

      if (t.repaidBy case final name?) {
        add(name, null);
      } else if (t.owedTo case final p?) {
        add(p.name, p);
      } else if (t.isLent ||
          (t.type == TxType.expense && !isTransferCategory(t.categoryId))) {
        for (final p in t.people) {
          add(p.name, p);
        }
      }
    }
    final out = <PersonBalance>[];
    for (final MapEntry(key: k, value: list) in rows.entries) {
      // What they repaid pays their debts, what the user paid back the
      // user's: neither pays the other's, so what is left on each debt
      // never depends on the other side. The net sets one off the other.
      var theirs = 0.0;
      var ours = 0.0;
      // Except that money paid beyond one side's debts gives back what the
      // other had paid beyond its own by then: both leave the pools, so
      // neither pays a debt made later. Followed row by row, each side's
      // payments less its debts, below zero while some are open.
      var beyondTheirs = 0.0;
      var beyondOurs = 0.0;
      var returned = 0.0;
      // What settled debts hold of each side's payments. Once there is a
      // loan, a pay back or money let go between them, whatever its date, it
      // is set aside first, so neither money given back nor an older debt
      // can take it. With split bills alone the figures stay as they were.
      final setAside = list.any(
        (e) => e.$1.isMoneyToPerson || e.$1.owedTo != null,
      );
      var heldTheirs = 0.0;
      var heldOurs = 0.0;
      for (final (t, s) in list) {
        final paid = t.amount - t.letGo;
        if (s == null) {
          if (t.categoryId == kPaidBackCategoryId) {
            ours += paid;
            beyondOurs += paid;
          } else {
            theirs += paid;
            beyondTheirs += paid;
          }
        } else if (t.owedTo != null) {
          beyondOurs -= s.due;
          if (s.settled) heldOurs += s.paid;
        } else {
          beyondTheirs -= s.due;
          if (s.settled) heldTheirs += s.paid;
        }
        final both = math.min(beyondTheirs, beyondOurs);
        if (both > 0) {
          beyondTheirs -= both;
          beyondOurs -= both;
          returned += both;
        }
      }
      if (setAside) {
        theirs = math.max(0, theirs - heldTheirs);
        ours = math.max(0, ours - heldOurs);
        returned = math.min(returned, math.min(theirs, ours));
        theirs -= returned;
        ours -= returned;
      }
      final repayments = <Tx>[];
      final open = <ShareLeft>[];
      final mine = <ShareLeft>[];
      final settled = <ShareLeft>[];
      for (final (bill, s) in list) {
        if (s == null) {
          repayments.add(bill);
          continue;
        }
        final iOwe = bill.owedTo != null;
        final pool = iOwe ? ours : theirs;
        final covered = setAside && s.settled ? 0.0 : math.min(pool, s.due);
        if (iOwe) {
          ours -= covered;
        } else {
          theirs -= covered;
        }
        final left = s.settled ? 0.0 : _paise(s.amount - covered);
        if (left > 0.005) {
          (iOwe ? mine : open).add((bill: bill, share: s.amount, left: left));
        } else {
          settled.add((bill: bill, share: s.amount, left: 0.0));
        }
      }
      // Beyond every debt on both sides: one gives back the other.
      final both = math.min(theirs, ours);
      theirs -= both;
      ours -= both;
      double left(List<ShareLeft> list) => list.fold(0.0, (s, e) => s + e.left);
      final net = _paise(left(open) + ours - left(mine) - theirs);
      out.add((
        name: names[k]!,
        key: k,
        owed: net > 0 ? net : 0,
        credit: net < 0 ? -net : 0,
        open: List.unmodifiable(open),
        mine: List.unmodifiable(mine),
        paidExtra: _paise(theirs),
        paidExtraToThem: _paise(ours),
        settled: List.unmodifiable(settled),
        repayments: List.unmodifiable(repayments.reversed),
        last: last[k]!,
      ));
    }
    out.sort((a, b) {
      var c = b.owed.compareTo(a.owed);
      if (c == 0) c = b.credit.compareTo(a.credit);
      return c != 0 ? c : b.last.compareTo(a.last);
    });
    return List.unmodifiable(out);
  }

  /// What people owe the user, net per person, across everyone who does.
  double get totalOwed =>
      _paise(peopleBalances.fold(0.0, (s, b) => s + b.owed));

  /// What the user owes, net per person, across everyone they owe.
  double get totalYouOwe =>
      _paise(peopleBalances.fold(0.0, (s, b) => s + b.credit));

  /// What is still to pay on row [txId]: to come back on a split bill,
  /// across its people, or on money lent, or to give back on money
  /// borrowed. Zero once paid off or settled, and for any other row.
  double billOwed(String txId) =>
      (_d.billOwed ??= () {
        final m = <String, double>{};
        for (final b in peopleBalances) {
          for (final s in b.open.followedBy(b.mine)) {
            m[s.bill.id] = _paise((m[s.bill.id] ?? 0) + s.left);
          }
        }
        return m;
      }())[txId] ??
      0;

  /// Names already used on splits, loans and repayments, most recent first:
  /// the add sheet's suggestions.
  List<String> get knownPeople => _d.knownPeople ??= List.unmodifiable(
    (peopleBalances.toList()..sort((a, b) => b.last.compareTo(a.last))).map(
      (b) => b.name,
    ),
  );

  /// Money-in rows from the last 90 days that could be a repayment, closest
  /// to [near] first (then newest): income outside the transfer categories
  /// plus unpaired "Transfer in" rows. Never a leg of a transfer pair, a
  /// card payment or an existing repayment, so linking can't break a pair.
  /// With [out], the mirror for paying someone back: money out, spending or
  /// an unpaired "Transfer out".
  List<Tx> repaymentCandidates({
    required double near,
    bool out = false,
    DateTime? now,
  }) {
    final today = now ?? DateTime.now();
    final from = addCalendarDays(
      DateTime(today.year, today.month, today.day),
      -90,
    );
    final rows = [
      for (final t in _transactions)
        if ((t.type == TxType.expense) == out &&
            _canBeRepayment(t) &&
            !t.date.isBefore(from))
          t,
    ];
    rows.sort((a, b) {
      final c = (a.amount - near).abs().compareTo((b.amount - near).abs());
      return c != 0 ? c : b.date.compareTo(a.date);
    });
    return rows;
  }

  /// Whether [t] may be filed as a repayment: money in outside the transfer
  /// categories, or an unpaired "Transfer in", not flagged as spam, and not
  /// a part of a category split. The same for money out, except a group
  /// split, whose people would be dropped, a purchase with a refund, whose
  /// refund would count as income again, a card EMI's charges, and what
  /// someone else paid, which is the debt itself.
  bool _canBeRepayment(Tx t) =>
      t.splitId == null &&
      t.pairId == null &&
      !t.isFriendPaid &&
      !t.suspectedSpam &&
      (t.type == TxType.income ||
          (!t.isSplit && t.emiPlanId == null && refundedFor(t) == 0)) &&
      (!isTransferCategory(t.categoryId) ||
          t.categoryId == kTransferInCategoryId ||
          t.categoryId == kTransferOutCategoryId);

  /// Files [txId] as a repayment: from [person], moved to Repaid to me, or
  /// on a money-out row to them, moved to Paid back. Confirmed and marked
  /// hand-categorized. Returns the row as it was, for
  /// Undo via [restoreEditedTransactions]; null when the row is missing,
  /// can't be a repayment (see [repaymentCandidates]), or the name is blank.
  Future<Tx?> linkRepayment(String txId, String person) async {
    final i = _transactions.indexWhere((t) => t.id == txId);
    final name = normalizePersonName(person);
    if (i == -1 || name.isEmpty) return null;
    final before = _transactions[i];
    if (!_canBeRepayment(before)) return null;
    _transactions[i] = _sanitizeSplit(
      before.copyWith(
        categoryId: before.type == TxType.income
            ? kRepaidToMeCategoryId
            : kPaidBackCategoryId,
        repaidBy: name,
        userCategorized: true,
        pending: false,
      ),
    );
    notifyListeners();
    await _persist(tx: true);
    return before;
  }

  /// Marks the open debts between the user and [person] settled by hand, on
  /// both sides: on row [billId] only, or on every one, and then lets go of
  /// what either paid beyond them too. With [extraOnly], only that. Returns
  /// the rows as they were, for Undo via
  /// [restoreEditedTransactions]. A share repayments had paid part of keeps
  /// that part ([SplitShare.paid]), so settling it never frees the payment
  /// to count again against their next bill.
  Future<List<Tx>> settleShares(
    String person, {
    String? billId,
    bool extraOnly = false,
  }) async {
    final k = personKey(person);
    final b = peopleBalances.where((b) => b.key == k).firstOrNull;
    if (b == null) return const [];
    final after = <String, Tx>{
      if (!extraOnly)
        for (final (:bill, :share, :left) in b.open.followedBy(b.mine))
          if (billId == null || bill.id == billId)
            bill.id: bill.copyWith(
              people: [
                for (final p in bill.people)
                  personKey(p.name) == k
                      ? p.copyWith(settled: true, paid: _paise(share - left))
                      : p,
              ],
              owedTo: bill.owedTo?.copyWith(
                settled: true,
                paid: _paise(share - left),
              ),
            ),
    };
    if (billId == null) {
      // Off the newest repayments, which paid it: at most one side has any.
      final back = b.paidExtraToThem > 0;
      var extra = back ? b.paidExtraToThem : b.paidExtra;
      for (final t in b.repayments) {
        final take = math.min(extra, t.amount - t.letGo);
        if ((t.categoryId == kPaidBackCategoryId) != back || take <= 0) {
          continue;
        }
        after[t.id] = t.copyWith(
          owedTo: SplitShare(
            name: t.repaidBy!,
            amount: t.letGo + take,
            settled: true,
          ),
        );
        extra = _paise(extra - take);
      }
    }
    final before = <Tx>[];
    for (var i = 0; i < _transactions.length; i++) {
      final next = after[_transactions[i].id];
      if (next == null) continue;
      before.add(_transactions[i]);
      _transactions[i] = next;
    }
    if (before.isNotEmpty) {
      notifyListeners();
      await _persist(tx: true);
    }
    return before;
  }

  /// Stamps the same date and time on every transaction in [ids], and puts
  /// them back on their own dates: a Count in chosen for the old date
  /// (a 30 Sep salary counted in October) says nothing about the new one.
  /// A split part takes every part of its payment with it. Returns how
  /// many rows changed.
  Future<int> setDateTimeForMany(Set<String> ids, DateTime dateTime) async {
    ids = _withSplitSiblings(ids);
    var changed = 0;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (!ids.contains(t.id) || (t.date == dateTime && t.countIn == null)) {
        continue;
      }
      // Day moves drop the stated "Avl Bal" — see updateTransaction: an
      // anchor re-dated away from its SMS's moment corrupts the balance.
      final dayChanged =
          t.date.year != dateTime.year ||
          t.date.month != dateTime.month ||
          t.date.day != dateTime.day;
      _transactions[i] = t.copyWith(
        date: dateTime,
        clearBalanceAfter: dayChanged && t.balanceAfter != null,
        clearCountIn: true,
      );
      changed++;
    }
    if (changed > 0) {
      notifyListeners();
      await _persist(tx: true);
    }
    return changed;
  }

  /// Counts every transaction in [ids] in [stamp] ([Tx.countIn]); null puts
  /// them back on their own dates. Their real dates and stated balances stay,
  /// so account balances don't move. A split part takes every part of its
  /// payment with it. Returns how many rows changed.
  Future<int> setCountInForMany(Set<String> ids, DateTime? stamp) async {
    ids = _withSplitSiblings(ids);
    var changed = 0;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (!ids.contains(t.id)) continue;
      final next = Tx.normalizeCountIn(stamp, t.date);
      if (next == t.countIn) continue;
      _transactions[i] = t.copyWith(countIn: next, clearCountIn: next == null);
      changed++;
    }
    if (changed > 0) {
      notifyListeners();
      await _persist(tx: true);
    }
    return changed;
  }

  /// Re-evaluates every SMS transaction against the full rule list after a
  /// rule is added or edited, so changes take effect retroactively with the
  /// same first-match-wins priority imports use. Messages matching no rule
  /// keep their current category (they may have been set by hand). Spam
  /// rules drop pending matches, and rows that counted at once and are
  /// still marked new ([Tx.unseen]), only; other confirmed entries were
  /// already reviewed by the user and are never auto-removed. A rule's
  /// category replaces a guess or To sort.
  /// Caller is responsible for notifyListeners + _persist.
  /// Returns what actually happened so callers can tell the user — a
  /// too-broad new spam rule used to wipe the whole review queue with no
  /// feedback and no count. The dropped rows themselves come back too, so
  /// the screen can offer Undo: re-scans are incremental past the SMS
  /// watermark, which makes the drop permanent otherwise. So do the
  /// reclassified rows as they were before ([reclassifiedRows]): a re-sort
  /// under the old rules leaves a row no rule matches in its new category.
  /// A row the rule changed only in Paid to or tags ([_withRuleExtras]) is
  /// in [reclassifiedRows] too, and not in the `reclassified` count, which
  /// stays the rows whose category changed. [saved] holds the ids of the
  /// rules this call is saving: see [_resorted] for which rows take a
  /// rule's Paid to and tags.
  ({
    int reclassified,
    int droppedPending,
    List<Tx> dropped,
    List<Tx> reclassifiedRows,
  })
  _reapplyRulesToHistory({Set<String> saved = const {}}) {
    final reclassifiedRows = <Tx>[];
    var reclassified = 0;
    final dropped = <Tx>[];
    final sort = _RuleSort(
      _matcher,
      saved: {
        for (final r in _rules)
          if (saved.contains(r.id)) r,
      },
      // Read before any row changes: worked out half way through, the links
      // would hang on which rows had moved already.
      refunded: _RuleSort.asksRefunds(_rules)
          ? _refundLinks.refunded
          : const {},
    );
    for (var i = _transactions.length - 1; i >= 0; i--) {
      final t = _transactions[i];
      final sorted = _sortedAgain(t, sort);
      if (sorted == null) continue;
      final (:rule, :now) = sorted;
      if (now == null) {
        // From the last row down, so [i] is its place before any went.
        _taken[t.id] = _Taken(i);
        _transactions.removeAt(i);
        dropped.add(t);
      } else {
        if (_rulePlaces(t, rule, sort)) reclassified++;
        _transactions[i] = now;
        reclassifiedRows.add(t);
      }
    }
    return (
      reclassified: reclassified,
      droppedPending: dropped.length,
      dropped: dropped,
      reclassifiedRows: reclassifiedRows,
    );
  }

  /// What [sort] does to the past row [t]: the rule that wins it and the row
  /// as the save leaves it, `now` null when a spam rule drops it. Null when
  /// it stays as it is.
  ({ClassifierRule rule, Tx? now})? _sortedAgain(Tx t, _RuleSort sort) {
    if (t.source != TxSource.sms) return null;
    // A category the user picked by hand always wins over rules.
    if (t.userCategorized) return null;
    // Backups strip SMS bodies, so restored rows have no text to match
    // against. Skip them rather than fall back to the sender: classifier
    // patterns running against DLT sender codes ("hdfc" vs "VM-HDFCBK")
    // would mass-reclassify restored history. Nor the note: on such a row
    // it is the user's own text, not the alert.
    final text = t.smsBody;
    if (text.isEmpty) return null;
    final rule = sort.rules.first(text.toLowerCase(), t.type);
    if (rule == null) return null;
    if (rule.isSpamRule) {
      // A row that counted at once and is still marked new was never
      // reviewed either.
      return t.pending || t.unseen ? (rule: rule, now: null) : null;
    }
    final now = _resorted(t, rule, sort);
    return identical(now, t) ? null : (rule: rule, now: now);
  }

  /// Whether [sort] changes [t]'s category when [rule] wins it: the row
  /// sits elsewhere, or where a guess put it, and no refund keeps it there
  /// ([refundStopsMove]).
  static bool _rulePlaces(Tx t, ClassifierRule rule, _RuleSort sort) =>
      (t.categoryId != rule.categoryId || t.categoryGuessed) &&
      !_refundKeeps(sort.refunded[t.id], rule.categoryId);

  /// The past row [t] as a rule save leaves it when [rule] wins it: in the
  /// rule's category, and with the rule's Paid to and tags
  /// ([_withRuleExtras]) when the rule is one being saved, or when the
  /// category changed, since the row is then newly the rule's. Any other
  /// row keeps its Paid to and tags as they are: a tag the user took off a
  /// row by hand must not come back because some other rule was saved.
  /// Returns [t] itself when nothing changes.
  Tx _resorted(Tx t, ClassifierRule rule, _RuleSort sort) {
    final placed = _rulePlaces(t, rule, sort);
    final next = placed
        ? _sanitizeSplit(
            t.copyWith(categoryId: rule.categoryId, categoryGuessed: false),
          )
        : t;
    return placed || sort.saved.contains(rule)
        ? _withRuleExtras(next, rule)
        : next;
  }

  // --- SMS import -----------------------------------------------------------

  /// Adds parsed SMS transactions, skipping duplicates, rule-confirmed spam
  /// and alerts the user deleted or discarded before ([_discardedImports]).
  /// Returns (added, confirmedSpamDropped, counted). A sure row
  /// ([_isSureImport]) counts at once with the "new" marker ([Tx.unseen]);
  /// every other row waits pending for review. `counted` says how many of
  /// the added rows counted at once.
  ///
  /// ATM withdrawals ([isAtmCandidate]): while [atmAutoMove] is off, a sure
  /// one waits in review too, so the review sheet asks whether to move it
  /// to Cash. Once it is on, every new one stays pending through the save,
  /// then moves to Cash ([moveToCash]), counts at once as a transfer, and is
  /// kept for the import toast's Undo ([takeAtmMoves]). It never counts as
  /// spending in between, so the budget monitors never see it as spend.
  /// A row held as a possible duplicate by its bank reference ([_refHolds]),
  /// or for a closed account ([_onClosedAccount]), is neither moved nor
  /// linked as a refund: it waits in review.
  ///
  /// Rule handling: a matching spam rule drops the message entirely; a
  /// matching category rule overrides the parser's category guess and clears
  /// any spam suspicion (an explicit user rule outranks the heuristic) —
  /// income rules only apply to income, expense rules to expenses.
  ///
  /// Duplicate rules: same bank reference id + same direction, on a row
  /// dated within [kRefDuplicateWindow], drops the alert; further apart it
  /// imports and waits in review as a possible duplicate ([_holdReasonOf]),
  /// unless every row with that reference is [kRefRepeatMinDays] or more
  /// calendar days away (a monthly repeat, [_refHolds]). A row stored before
  /// arrival times were kept drops the alert at any distance only when its
  /// stored text is the alert's text or it has none; otherwise the alert
  /// imports and waits in review.
  /// Without a ref, same type + amount with a date within 3 minutes is
  /// treated as the same bank alert sent twice, unless both are inbox alerts
  /// stating different balances after them. Fuzzy matching is only used to
  /// *skip* an import, never to touch existing user data.
  Future<(int, int, int)> addImported(List<ParsedTxn> incoming) async {
    _lastImportCounted = 0;
    // A row whose amount is not a finite figure up to the parser's ceiling,
    // or whose stated balance is not finite, is skipped. The paise
    // conversion below throws on such an amount and the ledger encode
    // rejects such a balance, so one bad row would stop this import and,
    // never saved, every later one.
    final parsed = [
      for (final p in incoming)
        if (p.amount.isFinite &&
            p.amount.abs() <= SmsTxnParser.maxAmount &&
            (p.balanceAfter?.isFinite ?? true))
          p,
    ];
    if (parsed.isEmpty) return (0, 0, 0);
    // This call's own figure: _lastImportCounted can be reset by another
    // import while this one awaits its save.
    var counted = 0;
    // Rows are only appended below, so everything from here on is new.
    final firstNew = _transactions.length;
    var added = 0;
    var spamDropped = 0;
    // Taken before any row or account is added, so the sure test below
    // sees the ledger as it was and row order decides nothing.
    final keysWithConfirmed = _keysWithConfirmedRows();
    // Built on the first alert no rule places, from the ledger as it was:
    // the merchant lookup is a regex per row.
    CategoryGuesser? guesser;
    // Duplicate lookups, built once per batch — a linear scan of the ledger
    // per parsed message made a year-long backfill against a 10k-row ledger
    // cost tens of millions of comparisons.
    //
    // Ref matching pairs the bank reference with the direction: both sides
    // of a credit-card bill payment (bank-side debit, issuer-side credit)
    // often quote the same reference — they are two different transactions,
    // not duplicates. A transaction without a ref is never a ref-match, so
    // it won't block a genuinely new message from the same bank. A match
    // counts only against a row dated within [kRefDuplicateWindow]: a loan
    // or standing instruction can quote one reference every month, and
    // each later month is a new payment (counted at once when every match
    // is [kRefRepeatMinDays] or more days away, [_refHolds]; held for
    // review when nearer). Dates are the rows' own, so a
    // rescan's message meets its own row, which has its own date. A row
    // stored before arrival times were kept is matched by its text instead
    // (see [refSeen]).
    //
    // Dates and arrival times: a row stored since v2.3.4 carries when its
    // alert reached the phone ([Tx.receivedAt]) and its date by today's
    // rule; an older row carries only its date, worked out by the v2.3.3
    // rule. Against an older row the incoming alert is compared by the date
    // that rule gives it ([ParsedTxn.legacyDate]), so every older row is
    // recognised exactly as v2.3.3 recognised it.
    //
    // The fuzzy bucket (same type + amount + bank, dates compared within
    // the bucket) treats a matching alert within 3 minutes as the same bank
    // message sent twice; the bank prevents cross-bank collisions (two banks
    // sending ₹500 alerts within 3 minutes), and two different account keys
    // mean two different payments. The bank, not the raw sender: one alert
    // reaches the app from the inbox as "VM-HDFCBK" and from the messaging
    // app's notification as "HDFC Bank", and both must meet. Every existing
    // row goes in the bucket — carrying a ref does not exempt a row from
    // fuzzy-blocking a ref-less incoming copy of itself.
    //
    // An incoming copy WITH a new ref is checked only against ref-less rows
    // that came from a notification (a display-name sender): that is the one
    // copy that can lose its ref, to a truncated notification text. An
    // inbox alert with no ref (a card swipe, an ATM withdrawal) is a real
    // payment and must not swallow the next one. Each such match pairs one
    // to one, so a second payment with another ref still imports.
    //
    // Two inbox alerts that both state the balance after them, and state
    // different ones, are two payments: a second withdrawal of the same
    // amount minutes later. Only inbox alerts: a notification's cut-off
    // text can leave a partial balance figure.
    final refKeys = <String, List<_RefEntry>>{};
    // [bal] is the balance an inbox alert states ([inboxBalance] below);
    // [text] a legacy row's alert text.
    void rememberRef(
      TxType type,
      String? ref,
      DateTime date,
      bool legacy,
      double? bal, {
      String text = '',
    }) {
      if (ref == null) return;
      (refKeys['${type.name}|$ref'] ??= []).add((
        date: date,
        legacy: legacy,
        bal: bal,
        text: text,
      ));
    }

    // The incoming alert's date to compare with a stored entry's.
    DateTime dateFor(ParsedTxn p, bool legacy) =>
        legacy ? (p.legacyDate ?? p.date) : p.date;
    // A row stored before arrival times were kept matches at any distance,
    // since its date may be one the user picked before the original was
    // kept ([Tx.smsAt]), weeks from the alert's; but only when its stored
    // text is the very text the new row would store (a rescan of that
    // alert), or it has no text to tell (a row restored from a backup,
    // which leaves the text out). Any other text is another alert, such as
    // next month's instalment quoting the loan's one reference: it imports
    // and [_refHolds] holds it for review, as the row has no arrival time.
    // Against a newer row, within [kRefDuplicateWindow], and two inbox
    // alerts stating different balances after them are two payments (a
    // mandate's reference on two daily debits), as in the fuzzy check.
    bool refSeen(ParsedTxn p, double? bal) {
      final text = p.rawBody.isNotEmpty ? p.rawBody : p.merchant;
      return refKeys['${p.type.name}|${p.ref}']?.any(
            (e) => e.legacy
                ? e.text.isEmpty || e.text == text
                : p.date.difference(e.date).abs() <= kRefDuplicateWindow &&
                      (bal == null || e.bal == null || e.bal == bal),
          ) ??
          false;
    }

    // Whether stored entry [r] and [p] are within 3 minutes. When either
    // date is the end-of-day stamp of an alert that arrived just after its
    // day ended ([SmsTxnParser.isEndOfDayStamp]), both dates fall on the
    // same calendar day and both arrival times are known, the arrival times
    // decide: the stamp says nothing about the hour of the payment, and the
    // same alert by two routes names the same day. Dates on different days
    // are compared as they are, so a late alert of the 5th and a payment
    // early on the 6th stay two payments.
    bool within3Minutes(_FuzzyEntry r, ParsedTxn p) {
      const window = Duration(minutes: 3);
      final at = dateFor(p, r.legacy);
      final rArrived = r.arrived;
      final pArrived = p.arrivedAt;
      if (!r.legacy &&
          rArrived != null &&
          pArrived != null &&
          (SmsTxnParser.isEndOfDayStamp(r.date) ||
              SmsTxnParser.isEndOfDayStamp(at)) &&
          calendarDaysBetween(r.date, at) == 0) {
        return rArrived.difference(pArrived).abs() <= window;
      }
      return r.date.difference(at).abs() <= window;
    }

    final fuzzyDates = <String, List<_FuzzyEntry>>{};
    final fuzzyDatesNoRef = <String, List<_FuzzyEntry>>{};
    final bankOf = <String, String>{};
    String fuzzyKeyOf(TxType type, double amount, String sender) =>
        '${type.name}|$amount|'
        '${bankOf[sender] ??= SmsTxnParser.dedupBankOf(sender)}';
    // One exception to "two account keys, two payments": a linked debit
    // card's key and its bank's keys are one account. Many banks send a
    // card alert ("Debit Card XX5678 used") and an account alert ("debited
    // from a/c XX1234") for one spend, and both would lower the bank's
    // balance. Card against card stays two payments: two cards on one bank
    // can make two real ones. A debit card this batch creates links by
    // [_soleBankFor] as [_ensureAccount] will, so it joins the maps on its
    // first alert below.
    final linkedCardBank = <String, String>{};
    final cardLinkedBank = <String, String>{};
    for (final a in _accounts) {
      final bank = linkedAccountOf(a);
      if (bank == null) continue;
      for (final k in a.keys) {
        linkedCardBank[k] = bank.id;
      }
      for (final k in bank.keys) {
        cardLinkedBank[k] = bank.id;
      }
    }
    // Numbers linked by hand, read once: [_alertArrivedOn] searches the
    // accounts only for an alert on one of them, not for every alert. An
    // account this batch creates links nothing by hand.
    final handLinked = {for (final a in _accounts) ...a.linkedByHand};
    bool sameAccount(String a, String b) {
      if (a == b) return true;
      final cardSide = linkedCardBank[a] ?? linkedCardBank[b];
      return cardSide != null &&
          (linkedCardBank[a] == null) != (linkedCardBank[b] == null) &&
          (cardLinkedBank[a] ?? linkedCardBank[a]) ==
              (cardLinkedBank[b] ?? linkedCardBank[b]);
    }

    // The balance an inbox alert states; null for a notification copy.
    double? inboxBalance(String sender, double? balance) =>
        balance != null && SmsTxnParser.isDltSender(sender) ? balance : null;
    int nearIndex(
      List<_FuzzyEntry>? rows,
      ParsedTxn p,
      String? acct,
      double? bal,
    ) =>
        rows?.indexWhere(
          (r) =>
              within3Minutes(r, p) &&
              (acct == null || r.acct == null || sameAccount(r.acct!, acct)) &&
              (bal == null || r.bal == null || r.bal == bal),
        ) ??
        -1;
    void remember(
      TxType type,
      double amount,
      String sender,
      String? ref,
      DateTime date,
      String? acct,
      double? balance, {
      required DateTime? arrived,
      bool legacy = false,
    }) {
      final key = fuzzyKeyOf(type, amount, sender);
      final _FuzzyEntry entry = (
        date: date,
        arrived: arrived,
        legacy: legacy,
        acct: acct,
        bal: inboxBalance(sender, balance),
      );
      (fuzzyDates[key] ??= []).add(entry);
      if (ref == null && !SmsTxnParser.isDltSender(sender)) {
        (fuzzyDatesNoRef[key] ??= []).add(entry);
      }
    }

    // The very same message again (a rescan): same sender, text and time.
    // It must drop even when a newer parser reads another ref or direction
    // from it than the stored row has. Rows already on record only, so two
    // identical ref-less swipes in one batch both import.
    //
    // The time is when the alert reached the phone ([Tx.receivedAt],
    // [ParsedTxn.arrivedAt]): an instant no date rule, re-dating or time
    // zone moves. A row stored before that was kept is found by its date
    // as the old rule worked it out ([Tx.smsArrivedAt], so a re-dated row
    // still matches) against the incoming alert's old-rule date
    // ([ParsedTxn.legacyDate]), exactly as v2.3.3 found it.
    String sameMessage(String sender, DateTime date, String body) =>
        '$sender|${date.millisecondsSinceEpoch}|$body';
    final seenArrivals = <String>{};
    final seenLegacy = <String>{};
    // Older rows by sender and text, for the time-zone case below.
    final legacyByText = <String, List<DateTime>>{};
    for (final t in _transactions) {
      if (t.source != TxSource.sms || t.smsText.isEmpty) continue;
      final received = t.receivedAt;
      if (received != null) {
        seenArrivals.add(sameMessage(t.sender, received, t.smsText));
      } else {
        seenLegacy.add(sameMessage(t.sender, t.smsArrivedAt, t.smsText));
        (legacyByText['${t.sender}|${t.smsText}'] ??= []).add(t.smsArrivedAt);
      }
    }
    // An older row's date is local wall time with no zone, so after the
    // phone's time zone changes it reads back off by the change of offset,
    // a whole number of quarter hours. Only for an alert the old rule dated
    // by its arrival alone (no usable date in the text): that date keeps
    // the arrival's milliseconds, and the same sender and text arriving a
    // whole number of quarter hours apart to the millisecond, within a
    // day's span of offsets, is the same message. A date read from the
    // text has no milliseconds and is left to the plain test above.
    const zoneSpan = Duration(hours: 26);
    const quarterHour = Duration.millisecondsPerMinute * 15;
    bool seenAcrossZones(ParsedTxn p) {
      final legacy = p.legacyDate;
      if (legacy == null || legacy.millisecond == 0) return false;
      if (p.arrivedAt == null || !legacy.isAtSameMomentAs(p.arrivedAt!)) {
        return false;
      }
      for (final d
          in legacyByText['${p.sender}|${p.rawBody}'] ?? const <DateTime>[]) {
        final gap = d.difference(legacy);
        if (gap == Duration.zero || gap.abs() > zoneSpan) continue;
        if (gap.inMilliseconds % quarterHour == 0) return true;
      }
      return false;
    }

    bool seenMessage(ParsedTxn p) {
      if (p.rawBody.isEmpty) return false;
      final arrived = p.arrivedAt;
      if (arrived != null &&
          seenArrivals.contains(sameMessage(p.sender, arrived, p.rawBody))) {
        return true;
      }
      return seenLegacy.contains(
            sameMessage(p.sender, p.legacyDate ?? p.date, p.rawBody),
          ) ||
          seenAcrossZones(p);
    }

    // A split payment was one alert: it stands here once, at its total, as
    // the row holding the alert (its anchor); the other parts never were
    // alerts.
    final splits = _splitAnchorsAndTotals();
    for (final t in _transactions) {
      // No bank sends an alert for what someone else paid.
      if (t.isFriendPaid) continue;
      final sms = t.source == TxSource.sms;
      final date = sms ? t.smsArrivedAt : t.date;
      final legacy = sms && t.receivedAt == null;
      rememberRef(
        t.type,
        t.externalRef,
        date,
        legacy,
        inboxBalance(t.sender, t.balanceAfter),
        text: legacy ? t.smsBody : '',
      );
      var amount = t.amount;
      final split = splits[t.splitId];
      if (split != null) {
        if (split.anchor.id != t.id) continue;
        amount = split.total;
      }
      remember(
        t.type,
        amount,
        t.sender,
        t.externalRef,
        date,
        t.acctKey,
        t.balanceAfter,
        arrived: t.receivedAt,
        legacy: legacy,
      );
    }
    // Alerts the user deleted or discarded. Each still stands in the
    // duplicate maps as if its row were there, so the bank's second copy
    // of it (a notification, or the same alert sent twice) drops too
    // instead of importing in its place. Before the main pass, so a copy
    // earlier in the batch is caught as well.
    final discarded = <ParsedTxn>{};
    // An older row deleted after the phone's time zone changed was recorded
    // by its date as it read back then, off by the change of offset, as in
    // [seenAcrossZones]: this alert's old-rule keys are tried again at each
    // whole number of quarter hours within a day's span of offsets. Only
    // for an alert the old rule dated by its arrival alone, whose date keeps
    // the arrival's milliseconds, so no other alert's keys meet these. The
    // keys on record stay as they are.
    //
    // 208 shifts of up to three keys an alert: each key ([_alertKeys], old
    // rule) is hashed ([stableHash]) up to its time once, and only the time
    // and what follows it per shift, against the remembered hashes read
    // once as numbers. Hashing each key text whole made a 2,000-alert scan
    // with any deleted alert on record take about 3.5 s longer.
    Set<int>? discardedHashes;
    bool discardedAcrossZones(ParsedTxn p) {
      final legacy = p.legacyDate;
      if (legacy == null || legacy.millisecond == 0) return false;
      if (p.arrivedAt == null || !legacy.isAtSameMomentAs(p.arrivedAt!)) {
        return false;
      }
      final known = discardedHashes ??= {
        for (final k in _discardedImports) ?stableHashValue(k),
      };
      final type = p.type.name;
      // Each key's text before the time and after it.
      final forms = [
        if (p.rawBody.isNotEmpty) ('m|${p.sender}|', '|${p.rawBody}'),
        if (p.ref != null) ('r|${p.sender}|', '|$type|${p.ref}'),
        ('a|${p.sender}|', '|$type|${(p.amount * 100).round()}'),
      ];
      final heads = [for (final (head, _) in forms) stableHashStart(head)];
      final tails = [for (final (_, tail) in forms) utf8.encode(tail)];
      final steps = zoneSpan.inMilliseconds ~/ quarterHour;
      final at = legacy.millisecondsSinceEpoch;
      for (var k = -steps; k <= steps; k++) {
        if (k == 0) continue;
        final time = '${at + k * quarterHour}'.codeUnits;
        for (var f = 0; f < forms.length; f++) {
          final h = stableHashMore(stableHashMore(heads[f], time), tails[f]);
          if (known.contains(h)) return true;
        }
      }
      return false;
    }

    if (_discardedImports.isNotEmpty) {
      for (final p in parsed) {
        // By arrival time against rows discarded since v2.3.4, by the old
        // rule's date against older ones ([_discardKeysOf]).
        final arrived = p.arrivedAt;
        final keys = [
          if (arrived != null)
            ..._alertKeys(
              sender: p.sender,
              arrived: arrived,
              type: p.type,
              amount: p.amount,
              body: p.rawBody,
              ref: p.ref,
              all: true,
              received: true,
            ),
          ..._alertKeys(
            sender: p.sender,
            arrived: p.legacyDate ?? p.date,
            type: p.type,
            amount: p.amount,
            body: p.rawBody,
            ref: p.ref,
            all: true,
          ),
        ];
        if (!keys.any(_discardedImports.contains) &&
            !_nearDiscardedCopy(p) &&
            !discardedAcrossZones(p)) {
          continue;
        }
        discarded.add(p);
        rememberRef(
          p.type,
          p.ref,
          p.date,
          false,
          inboxBalance(p.sender, p.balanceAfter),
        );
        remember(
          p.type,
          p.amount,
          p.sender,
          p.ref,
          p.date,
          p.acctKey,
          p.balanceAfter,
          arrived: p.arrivedAt,
        );
      }
    }
    for (final p in parsed) {
      final ruleText = p.rawBody.isNotEmpty ? p.rawBody : p.merchant;
      final rule = _matchRule(ruleText, p.type);
      if (rule != null && rule.isSpamRule) {
        spamDropped++;
        continue;
      }
      if (discarded.contains(p)) continue;
      if (seenMessage(p)) continue;

      // A new debit card key: the bank it is about to draw from.
      final newCard = p.acctKey;
      if (newCard != null &&
          p.isDebitCard &&
          !p.isCard &&
          !_keyIndex.containsKey(newCard) &&
          !linkedCardBank.containsKey(newCard)) {
        final bankId = _soleBankFor({newCard.split(':').first});
        if (bankId != null) {
          linkedCardBank[newCard] = bankId;
          for (final k in _accounts.firstWhere((a) => a.id == bankId).keys) {
            cardLinkedBank[k] = bankId;
          }
        }
      }
      final key = fuzzyKeyOf(p.type, p.amount, p.sender);
      final bal = inboxBalance(p.sender, p.balanceAfter);
      final bool isDuplicate;
      if (p.ref != null) {
        if (refSeen(p, bal)) {
          isDuplicate = true;
        } else {
          final twins = fuzzyDatesNoRef[key];
          final i = nearIndex(twins, p, p.acctKey, bal);
          // Paired: that ref-less copy is spent, and the ref now known.
          if (i != -1) {
            twins!.removeAt(i);
            rememberRef(p.type, p.ref, p.date, false, bal);
            isDuplicate = true;
          } else {
            // The other alert for one spend on a linked debit card: the
            // card's ref-less inbox alert, then the account's with a UPI ref
            // (or the other way round). The rule above only pairs a ref'd
            // copy with a notification's, so it would import both and lower
            // the bank twice. Only across the card and its bank's keys, one
            // to one, so a second real payment still imports.
            final rows = fuzzyDates[key];
            final at = p.acctKey;
            final j = at == null
                ? -1
                : rows?.indexWhere(
                        (r) =>
                            r.acct != null &&
                            r.acct != at &&
                            sameAccount(r.acct!, at) &&
                            within3Minutes(r, p),
                      ) ??
                      -1;
            if (j != -1) rows!.removeAt(j);
            isDuplicate = j != -1;
          }
        }
      } else {
        isDuplicate = nearIndex(fuzzyDates[key], p, p.acctKey, bal) != -1;
      }
      if (isDuplicate) continue;

      var categoryId = p.categoryId;
      var suspectedSpam = p.spamSuspect;
      // _matchRule already guarantees the type agrees.
      if (rule != null && !rule.isSpamRule) {
        categoryId = rule.categoryId;
        // Only an explicit user rule outranks the spam heuristic; a seeded
        // keyword ("recharge") must not let promos skip the spam queue.
        if (!rule.isBuiltIn) suspectedSpam = false;
      }
      // The parser pairs its category guess with the parsed direction, but
      // built-ins are user-editable now: a flipped target (e.g. card_bill
      // made income) would mint rows violating tx.type == category.type on
      // every import. The parsed direction is authoritative — money really
      // moved that way — so re-target to the type-correct Other instead.
      if (categoryById(categoryId).type != p.type) {
        categoryId = p.type == TxType.expense
            ? 'other_expense'
            : 'other_income';
      }

      var row = Tx(
        id: _newId(),
        type: p.type,
        categoryId: categoryId,
        amount: p.amount,
        note: '',
        // Full SMS text so the original alert is always reviewable;
        // fall back to the extracted merchant for synthetic inputs.
        smsBody: p.rawBody.isNotEmpty ? p.rawBody : p.merchant,
        date: p.date,
        source: TxSource.sms,
        sender: p.sender,
        externalRef: p.ref,
        pending: true,
        suspectedSpam: suspectedSpam,
        acctKey: p.acctKey,
        balanceAfter: p.balanceAfter,
        receivedAt: p.arrivedAt,
      );
      // An alert no rule placed: a guess from past payments, or To sort.
      if (rule?.categoryId != categoryId && isFallbackCategory(categoryId)) {
        row = _placed(
          row,
          guesser ??= CategoryGuesser.from(_transactions.take(firstNew)),
        );
      }
      // The rule's Paid to and tags come with its category.
      if (rule != null && !rule.isSpamRule) row = _withRuleExtras(row, rule);
      _transactions.add(row);
      if (p.acctKey != null) {
        _ensureAccount(
          p.acctKey!,
          isCard: p.isCard,
          isDebitCard: p.isDebitCard,
        );
        if (handLinked.remove(p.acctKey!)) _alertArrivedOn(p.acctKey!);
      }
      // The new row must block later duplicates in this same batch, exactly
      // as it would have when the old code rescanned _transactions each time.
      rememberRef(p.type, p.ref, p.date, false, bal);
      remember(
        p.type,
        p.amount,
        p.sender,
        p.ref,
        p.date,
        p.acctKey,
        p.balanceAfter,
        arrived: p.arrivedAt,
      );
      added++;
    }
    // This batch's rows, for the ATM moves after the save.
    final newIds = <String>[];
    if (added > 0) {
      // Sure rows count at once, marked new; the rest wait in review. Every
      // row was added pending first, so the pair check sees the whole batch,
      // later rows included, and neither leg of a transfer counts.
      Map<int, List<Tx>>? byPaise;
      Map<int, List<Tx>> pairPool() => byPaise ??= _rowsByPaise(_transactions);
      Map<String, List<Tx>>? byRef;
      Map<String, List<Tx>> refPool() => byRef ??= _rowsByRef(_transactions);
      // Earlier rows that counted at once but are the other leg of a new
      // row's possible transfer: they go back to review with it.
      final backToReview = <String>{};
      // What a purchase had left before this batch ([refundableLeftOf]),
      // less what this batch's links take on top, so two refunds in one
      // batch cannot both claim it. The links are worked out here, before
      // any link below; the new rows were added pending, so they describe
      // the ledger as it was until the notify after this pass.
      _refundLinks;
      final taken = <String, double>{};
      // The money-out rows by calendar day ([refundDayGap]'s day), as
      // ledger positions, built on the first refund alert: a refund looks
      // back only [kRefundWindowDays], so it reads those days, not the
      // whole ledger. No row is added or removed during this pass and no
      // row's direction or date changes, so the positions hold; the rows
      // are read as they stand, in ledger order, as the full scan read
      // them.
      Map<int, List<int>>? outByDay;
      int dayNo(DateTime d) =>
          DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
          Duration.millisecondsPerDay;
      List<Tx> refundPool(Tx refund) {
        final days = outByDay ??= () {
          final map = <int, List<int>>{};
          for (var i = 0; i < _transactions.length; i++) {
            final t = _transactions[i];
            if (t.type == TxType.expense) (map[dayNo(t.date)] ??= []).add(i);
          }
          return map;
        }();
        final last = dayNo(refund.date);
        final at = [
          for (var d = last - kRefundWindowDays; d <= last; d++) ...?days[d],
        ]..sort();
        return [for (final i in at) _transactions[i]];
      }

      // New rows another row with their bank reference holds as a possible
      // duplicate ([_refHolds]), and rows for a closed account
      // ([_onClosedAccount]). The refund link and the ATM move below act
      // before or apart from [_isSureImport], so each skips them.
      final refHeld = <String>{};
      for (var i = firstNew; i < _transactions.length; i++) {
        final t = _transactions[i];
        final held = _refDuplicate(t, refPool) || _onClosedAccount(t);
        if (held) refHeld.add(t.id);
        // A refund alert for one clear purchase is linked and counts at
        // once, marked new, like a sure import.
        if (!held &&
            t.type == TxType.income &&
            !t.suspectedSpam &&
            !isTransferCategory(t.categoryId) &&
            isRefundWorded(t.smsText)) {
          final purchase = sureRefundPurchase(
            t,
            refundCandidatesFor(
              t,
              refundPool(t),
              remainingOf: (p) => refundableLeftOf(p) - (taken[p.id] ?? 0),
              counts: countsInTotals,
            ),
          );
          if (purchase != null) {
            _transactions[i] = _linkedRefund(t, purchase.id, unseen: true);
            taken[purchase.id] = (taken[purchase.id] ?? 0) + t.amount;
            counted++;
            continue;
          }
        }
        final sure = _isSureImport(
          t,
          keysWithConfirmed: keysWithConfirmed,
          pairPool: pairPool,
          refPool: refPool,
          refundPool: refundPool,
        );
        // An ATM withdrawal waits for the review sheet's question until the
        // person has answered Move once.
        if (sure && !isAtmCandidate(t)) {
          _transactions[i] = t.copyWith(pending: false, unseen: true);
          counted++;
          continue;
        }
        // With the flag on, a sure withdrawal stays pending until moveToCash
        // below pairs it, so no listener sees it count as spending first.
        if (sure && _atmAutoMove) continue;
        // The review queue never suggests a pair with a spam suspect, nor
        // with a row held for a closed account, so neither may pull a
        // counted row back into review.
        if (t.suspectedSpam || _onClosedAccount(t)) continue;
        for (final other in pairPool()[_inPaise(t.amount)] ?? const <Tx>[]) {
          // The pool holds this batch's rows as added, pending, so only
          // earlier rows can match here.
          // A row on a closed account gets no Pair card, so it stays put.
          if (other.pending ||
              !other.unseen ||
              other.userCategorized ||
              _onClosedAccount(other) ||
              !_couldPair(t, other) ||
              other.date.difference(t.date).abs() > kPairDateWindow) {
            continue;
          }
          backToReview.add(other.id);
        }
      }
      var paid = false;
      if (backToReview.isNotEmpty) {
        for (var i = 0; i < firstNew; i++) {
          final t = _transactions[i];
          if (!backToReview.contains(t.id)) continue;
          _transactions[i] = t.copyWith(pending: true, unseen: false);
        }
        // Back in review, they pay no reminder until confirmed again.
        paid = _unmarkRemindersPaidBy(backToReview);
      }
      for (var i = firstNew; i < _transactions.length; i++) {
        newIds.add(_transactions[i].id);
      }
      // A bank alert for a reminder's amount near its due day pays it, once
      // it counts: the sure rows here, the rest when confirmed.
      paid = _markRemindersPaidBy(_transactions.sublist(firstNew)) || paid;
      // A card payment that counted at once pays its card's bill.
      _markCardCyclesPaid();
      _lastImportCounted = counted;
      // The import and its ATM moves are one change ([_batch]): listeners
      // hear once and the ledger is saved once, not once per move step.
      await _batch(() async {
        notifyListeners();
        await _persist(tx: true, accounts: true, reminders: paid);
        // Once the person has answered Move, each ATM withdrawal moves to
        // Cash; the import toast offers Undo ([takeAtmMoves]). A move
        // confirms a row that waited in review, so it counts at once.
        if (!_atmAutoMove) return;
        for (final (k, id) in newIds.indexed) {
          // A move replaces its bank row in place and only adds (or takes
          // back) its Cash leg after this batch's rows, so each row is
          // still where it was added. The id check covers anything else.
          final at = firstNew + k;
          final t = at < _transactions.length && _transactions[at].id == id
              ? _transactions[at]
              : _transactions.where((r) => r.id == id).firstOrNull;
          if (t == null || !isAtmCandidate(t) || refHeld.contains(id)) {
            continue;
          }
          final wasPending = t.pending;
          final move = await moveToCash(id);
          if (move == null) continue;
          _atmMoves.add(move);
          if (wasPending) counted++;
        }
        _lastImportCounted = counted;
      });
    }
    return (added, spamDropped, counted);
  }

  /// Whether the SMS import [row], carrying its final category, is sure
  /// enough to count without review: nothing holds it ([_holdReasonOf]).
  bool _isSureImport(
    Tx row, {
    required Set<String> keysWithConfirmed,
    required Map<int, List<Tx>> Function() pairPool,
    required Map<String, List<Tx>> Function() refPool,
    List<Tx> Function(Tx refund)? refundPool,
  }) =>
      _holdReasonOf(
        row,
        keysWithConfirmed: keysWithConfirmed,
        pairPool: pairPool,
        refPool: refPool,
        refundPool: refundPool,
      ) ==
      null;

  /// Why the SMS import [row], carrying its final category, waits in review
  /// instead of counting at once; null when nothing holds it. The first of
  /// these that is true:
  ///  * [HoldReason.spam]: suspected spam;
  ///  * [HoldReason.duplicate]: another row of the same direction carries
  ///    the same bank reference, at any amount, less than
  ///    [kRefRepeatMinDays] calendar days apart or stored before arrival
  ///    times were kept ([_refHolds]; the import drops such an alert only
  ///    within [kRefDuplicateWindow], or against an older row holding the
  ///    same text or none); or another row of
  ///    the same direction and
  ///    amount, to the paisa, within a day, on the same account key, or
  ///    with no account key on either row. Both copies in one batch stay
  ///    pending. Two rows that both carry a bank reference
  ///    ([Tx.externalRef]) are two payments and hold nothing, unless one
  ///    reference starts with the other: a copy of the alert whose text
  ///    was cut inside the reference;
  ///  * [HoldReason.transferLeg]: a row of the same amount, to the paisa,
  ///    within [kPairDateWindow] that could be its other leg ([_couldPair]).
  ///    Such a row stays pending, so the pair suggestion in the review
  ///    queue still shows;
  ///  * [HoldReason.closedAccount]: its account key belongs to a closed
  ///    account ([_onClosedAccount]), a debit card closed with its bank
  ///    included;
  ///  * [HoldReason.noAccount]: the alert named no account;
  ///  * [HoldReason.newAccount]: its account key is not in
  ///    [keysWithConfirmed], so its account has no confirmed row yet;
  ///  * [HoldReason.transfer]: the category is a transfer;
  ///  * [HoldReason.refund]: a refund that may pay back a purchase
  ///    ([refundCandidatesFor]): it waits, so the review sheet can offer
  ///    the link.
  /// A possible duplicate, transfer leg or closed account comes before the
  /// three reasons the review sheet confirms a whole group for, so their
  /// "Confirm N" never takes one. The category itself does not matter
  /// otherwise: a guessed
  /// or To sort row counts like a rule's. [pairPool] and [refPool]
  /// ([_rowsByRef]) are built on first use, once per pass. [refundPool]
  /// gives the rows a refund's purchase is looked for among, at least
  /// every money-out row within [kRefundWindowDays] before it, in ledger
  /// order; the whole ledger without it.
  HoldReason? _holdReasonOf(
    Tx row, {
    required Set<String> keysWithConfirmed,
    required Map<int, List<Tx>> Function() pairPool,
    required Map<String, List<Tx>> Function() refPool,
    List<Tx> Function(Tx refund)? refundPool,
  }) {
    if (row.suspectedSpam) return HoldReason.spam;
    final key = row.acctKey;
    final ref = row.externalRef ?? '';
    if (_refDuplicate(row, refPool)) return HoldReason.duplicate;
    var leg = false;
    for (final other in pairPool()[_inPaise(row.amount)] ?? const <Tx>[]) {
      // No bank sends an alert for what someone else paid: the same amount
      // is another payment, most likely the one that pays them back.
      if (other.id == row.id || other.isFriendPaid) continue;
      final gap = other.date.difference(row.date).abs();
      if (other.type == row.type) {
        // Two different bank references: two payments, not one alert twice.
        // Not when one starts with the other: a copy cut short.
        final otherRef = other.externalRef ?? '';
        if (ref.isNotEmpty &&
            otherRef.isNotEmpty &&
            !ref.startsWith(otherRef) &&
            !otherRef.startsWith(ref)) {
          continue;
        }
        // A possible duplicate: the same alert twice, or two real payments
        // the user should tell apart.
        if ((key == null || other.acctKey == null || other.acctKey == key) &&
            gap <= const Duration(days: 1)) {
          return HoldReason.duplicate;
        }
        continue;
      }
      // The date test first: [_couldPair] runs regular expressions over both
      // alerts, and most rows of the same amount are far apart.
      if (gap > kPairDateWindow || !_couldPair(row, other)) continue;
      // Kept looking: a duplicate further down the pool comes first.
      leg = true;
    }
    if (leg) return HoldReason.transferLeg;
    if (_onClosedAccount(row)) return HoldReason.closedAccount;
    if (key == null) return HoldReason.noAccount;
    if (!keysWithConfirmed.contains(key)) return HoldReason.newAccount;
    if (isTransferCategory(row.categoryId)) return HoldReason.transfer;
    if (row.type == TxType.income &&
        isRefundWorded(row.smsText) &&
        refundCandidatesFor(
          row,
          refundPool?.call(row) ?? _transactions,
          remainingOf: refundableLeftOf,
          counts: countsInTotals,
        ).isNotEmpty) {
      return HoldReason.refund;
    }
    return null;
  }

  /// Whether [row]'s account key belongs to a closed account. A debit card
  /// closed with its bank carries its own closed mark, so its own account
  /// answers. Such a row waits in review ([HoldReason.closedAccount]) and
  /// no automatic path counts it: the sure import, the refund link and the
  /// ATM move at import, and the re-tests after a confirm or on load.
  bool _onClosedAccount(Tx row) => accountForKey(row.acctKey)?.isClosed == true;

  /// Whether [a] and [b] could be the two legs of one own-account move, by
  /// the rules [suggestTransferPairs] applies (dates aside): opposite
  /// directions on different account keys, neither linked already, spam, a
  /// split, a debt or its repayment, or a refund, and accounts [pairKindFor]
  /// accepts (no wallet, no card sending).
  bool _couldPair(Tx a, Tx b) {
    if (a.type == b.type || a.acctKey == b.acctKey) return false;
    bool pairable(Tx t) =>
        t.pairId == null &&
        t.splitId == null &&
        !t.suspectedSpam &&
        !t.isSplit &&
        !t.isPersonMoney &&
        !(t.type == TxType.income &&
            (t.refundOf != null || isRefundWorded(t.smsText)));
    if (!pairable(a) || !pairable(b)) return false;
    final out = a.type == TxType.expense ? a : b;
    final inn = a.type == TxType.expense ? b : a;
    return pairKindFor(
          send: accountForKey(out.acctKey),
          recv: accountForKey(inn.acctKey),
        ) !=
        null;
  }

  static int _inPaise(double amount) => (amount * 100).round();

  /// [rows] by direction and bank reference, as `'<type>|<ref>'`, for the
  /// reference check in [_holdReasonOf].
  static Map<String, List<Tx>> _rowsByRef(Iterable<Tx> rows) {
    final map = <String, List<Tx>>{};
    for (final t in rows) {
      final ref = t.externalRef;
      if (ref == null || ref.isEmpty) continue;
      (map['${t.type.name}|$ref'] ??= []).add(t);
    }
    return map;
  }

  /// Whether another row with [row]'s direction and bank reference, from
  /// [refPool] ([_rowsByRef]), makes [row] a possible duplicate
  /// ([_refHolds]).
  static bool _refDuplicate(Tx row, Map<String, List<Tx>> Function() refPool) {
    final ref = row.externalRef ?? '';
    return ref.isNotEmpty &&
        _refHolds(row, refPool()['${row.type.name}|$ref'] ?? const []);
  }

  /// Whether a row of [sameRef] (the rows with [row]'s direction and bank
  /// reference, [row] among them) makes [row] a possible duplicate. Any
  /// other row does, unless the two came in [kRefRepeatMinDays] or more
  /// calendar days apart, either way round: a loan instalment or mandate
  /// quoting one reference each month, where a copy of one alert comes
  /// minutes to days later. An SMS row is measured by when its alert reached
  /// the phone ([Tx.receivedAt]); a row with no arrival time (stored before
  /// v2.3.4) always does, since its date may be one the user picked weeks
  /// from the alert's. Any other row by its date.
  static bool _refHolds(Tx row, List<Tx> sameRef) {
    DateTime? cameIn(Tx t) => t.source == TxSource.sms ? t.receivedAt : t.date;
    final at = cameIn(row);
    for (final other in sameRef) {
      if (other.id == row.id) continue;
      final otherAt = cameIn(other);
      if (at == null || otherAt == null) return true;
      if (calendarDaysBetween(otherAt, at).abs() < kRefRepeatMinDays) {
        return true;
      }
    }
    return false;
  }

  /// [rows] bucketed by amount in paise, for the pair and duplicate checks
  /// in [_holdReasonOf]. A split payment stands once, as its anchor at the
  /// payment's total: a second alert for the whole payment is a possible
  /// duplicate, and no single part is a payment.
  Map<int, List<Tx>> _rowsByPaise(Iterable<Tx> rows) {
    final splits = _splitAnchorsAndTotals();
    final map = <int, List<Tx>>{};
    for (final t in rows) {
      var amount = t.amount;
      final split = splits[t.splitId];
      if (split != null) {
        if (split.anchor.id != t.id) continue;
        amount = split.total;
      }
      (map[_inPaise(amount)] ??= []).add(t);
    }
    return map;
  }

  /// [t], an import no rule placed, in the category [guesser] gives it
  /// (marked [Tx.categoryGuessed]), else in To sort.
  static Tx _placed(Tx t, CategoryGuesser guesser) {
    final guess = guesser.guess(t);
    if (guess != null) {
      return t.copyWith(categoryId: guess, categoryGuessed: true);
    }
    return t.copyWith(
      categoryId: t.type == TxType.expense ? kToSortExpenseId : kToSortIncomeId,
    );
  }

  /// Account keys whose account has at least one confirmed row. Read from
  /// the ledger directly, not the derived cache, so it is right mid-load and
  /// mid-batch too.
  Set<String> _keysWithConfirmedRows() {
    final withRows = <String>{};
    for (final t in _transactions) {
      if (t.pending) continue;
      final id = _keyIndex[t.acctKey];
      if (id != null) withRows.add(id);
    }
    return {
      for (final e in _keyIndex.entries)
        if (withRows.contains(e.value)) e.key,
    };
  }

  /// The one-time pass on load: every pending, non-spam import gets the
  /// category an import would give it now (a rule's, else a guess or To
  /// sort in place of Other; a category the user picked stays), then
  /// those that meet [_isSureImport] count, marked new, as they would have
  /// on import. Every row is placed before any is tested, and tested
  /// before any counts, so two pending legs of one transfer keep each
  /// other pending. A row that counts pays a reminder or a card bill as a
  /// confirmed import does. Returns how many rows changed, and whether
  /// reminders or accounts did; the caller persists.
  ({int rows, bool reminders, bool accounts}) _countSurePendingImports() {
    final keysWithConfirmed = _keysWithConfirmedRows();
    CategoryGuesser? guesser;
    var placed = 0;
    final waiting = <int>[];
    for (var i = 0; i < _transactions.length; i++) {
      var t = _transactions[i];
      if (!t.pending || t.suspectedSpam || t.source != TxSource.sms) continue;
      final text = t.smsText;
      final rule = text.isEmpty ? null : _matchRule(text, t.type);
      if (rule != null && rule.isSpamRule) continue;
      waiting.add(i);
      if (t.userCategorized) continue;
      if (rule != null) t = t.copyWith(categoryId: rule.categoryId);
      if (rule?.categoryId != t.categoryId &&
          isFallbackCategory(t.categoryId)) {
        // Pending rows are no evidence, so placing one changes no guess.
        t = _placed(t, guesser ??= CategoryGuesser.from(_transactions));
      }
      if (t.categoryId == _transactions[i].categoryId) continue;
      _transactions[i] = t;
      placed++;
    }
    Map<int, List<Tx>>? byPaise;
    Map<String, List<Tx>>? byRef;
    final sure = [
      for (final i in waiting)
        if (_isSureImport(
          _transactions[i],
          keysWithConfirmed: keysWithConfirmed,
          pairPool: () => byPaise ??= _rowsByPaise(_transactions),
          refPool: () => byRef ??= _rowsByRef(_transactions),
        ))
          i,
    ];
    for (final i in sure) {
      _transactions[i] = _transactions[i].copyWith(
        pending: false,
        unseen: true,
      );
    }
    if (sure.isEmpty) return (rows: placed, reminders: false, accounts: false);
    return (
      rows: placed + sure.length,
      reminders: _markRemindersPaidBy([for (final i in sure) _transactions[i]]),
      accounts: _markCardCyclesPaid(),
    );
  }

  /// Keeps a guessed category ([Tx.categoryGuessed]) as the user's own
  /// choice: the row joins budget and unusual spending alerts, rules leave
  /// it alone, and it teaches later guesses.
  Future<void> confirmGuess(String id) async {
    final i = _transactions.indexWhere((t) => t.id == id);
    if (i == -1 || !_transactions[i].categoryGuessed) return;
    _transactions[i] = _transactions[i].copyWith(
      categoryGuessed: false,
      userCategorized: true,
    );
    notifyListeners();
    await _persist(tx: true);
  }

  /// Keep taps from payment-to-check notes (services/import_checks.dart),
  /// applied by the engine that holds the ledger. A row confirms only while
  /// it still carries the guess the note named: a rule or an edit since
  /// then wins. The note showed the row, so it is no longer new either.
  Future<void> confirmGuesses(
    List<({String txId, String categoryId})> kept,
  ) async {
    var changed = false;
    for (final k in kept) {
      final i = _transactions.indexWhere((t) => t.id == k.txId);
      if (i == -1) continue;
      final t = _transactions[i];
      if (!t.categoryGuessed || t.categoryId != k.categoryId) continue;
      _transactions[i] = t.copyWith(
        categoryGuessed: false,
        userCategorized: true,
        unseen: false,
      );
      changed = true;
    }
    if (!changed) return;
    notifyListeners();
    await _persist(tx: true);
  }

  /// The re-test after a confirm. A confirmed row can be its account's
  /// first, so imports that waited only for that count now: every waiting
  /// SMS import nothing holds any more ([_holdReasonOf]) counts, marked new,
  /// as it would have on import. ATM withdrawals keep waiting for the review
  /// sheet's question ([isAtmCandidate]), and spam suspects for their own
  /// review. Every row is tested before any counts. The rows as they were
  /// replace the last confirm's in [_released], for the Undo
  /// ([takeReleased]). A row that counts pays a reminder as a confirmed
  /// import does; returns whether one did. The caller marks card bills
  /// paid, notifies and persists. With [onKeys] only the rows on those
  /// account keys are tested: a reopened account's ([reopenAccount]).
  bool _countNowSure({Set<String>? onKeys}) {
    _released.clear();
    final waiting = [
      for (var i = 0; i < _transactions.length; i++)
        if (_transactions[i].pending &&
            !_transactions[i].suspectedSpam &&
            _transactions[i].source == TxSource.sms &&
            (onKeys == null || onKeys.contains(_transactions[i].acctKey)))
          i,
    ];
    if (waiting.isEmpty) return false;
    // The confirm before this changed the ledger and has not notified yet.
    _d = _Derived();
    final keysWithConfirmed = _keysWithConfirmedRows();
    Map<int, List<Tx>>? byPaise;
    Map<String, List<Tx>>? byRef;
    final sure = [
      for (final i in waiting)
        if (!isAtmCandidate(_transactions[i]) &&
            _isSureImport(
              _transactions[i],
              keysWithConfirmed: keysWithConfirmed,
              pairPool: () => byPaise ??= _rowsByPaise(_transactions),
              refPool: () => byRef ??= _rowsByRef(_transactions),
            ))
          i,
    ];
    if (sure.isEmpty) return false;
    for (final i in sure) {
      _released.add(_transactions[i]);
      _transactions[i] = _transactions[i].copyWith(
        pending: false,
        unseen: true,
      );
    }
    return _markRemindersPaidBy([for (final i in sure) _transactions[i]]);
  }

  /// Confirms one import from review, then lets the imports that waited
  /// only for it count ([_countNowSure], [takeReleased]).
  Future<void> confirmTransaction(String id) async {
    // Whatever happens below, [takeReleased] hands out this call's rows.
    _released.clear();
    final i = _transactions.indexWhere((t) => t.id == id);
    if (i == -1) return;
    final wasPending = _transactions[i].pending;
    _transactions[i] = _confirmed(_transactions[i]);
    // A confirmed bank alert for a reminder's amount near its due day
    // pays it.
    var reminders = wasPending && _markRemindersPaidBy([_transactions[i]]);
    if (wasPending) reminders = _countNowSure() || reminders;
    final cards = wasPending && _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: cards);
  }

  /// Confirms the pending imports among [ids] in one change: the review
  /// sheet's "Confirm N" on a group. Returns the rows as they were before
  /// (still `pending: true`), empty when none waited; the caller offers
  /// Undo through [restoreEditedTransactions], with the rows the confirm
  /// let count ([takeReleased]).
  Future<List<Tx>> confirmTransactions(Iterable<String> ids) async {
    _released.clear();
    final wanted = ids.toSet();
    final before = <Tx>[];
    final confirmed = <Tx>[];
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (!t.pending || !wanted.contains(t.id)) continue;
      before.add(t);
      _transactions[i] = _confirmed(t);
      confirmed.add(_transactions[i]);
    }
    if (before.isEmpty) return before;
    var reminders = _markRemindersPaidBy(confirmed);
    reminders = _countNowSure() || reminders;
    final cards = _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: cards);
    return before;
  }

  /// [t] confirmed from review. Confirming is looking at the row's
  /// category, so a guess stands as the user's own, as [confirmGuess]
  /// makes it.
  static Tx _confirmed(Tx t) => t.categoryGuessed
      ? t.copyWith(
          pending: false,
          categoryGuessed: false,
          userCategorized: true,
        )
      : t.copyWith(pending: false);

  /// Imports transactions (e.g. from a CSV). With [replace] all existing
  /// transactions are replaced (goals stay); otherwise entries whose ids
  /// already exist are skipped. Returns how many were added.
  /// CSV rows carry `type` and `category` as independent columns; the app's
  /// invariant is `tx.type == category.type`. When the category is known,
  /// its type wins (a disagreeing row would count in filters but not in
  /// budget bars); an unknown category id is remapped to the row-type's
  /// "Other" so it can't render under the wrong direction. Must run on the
  /// main isolate — the category registry isn't visible to [compute].
  Tx _sanitizeImportedTx(Tx t) {
    // Amount validity is enforced at the parse boundaries (importData's
    // up-front loop, the CSV row guard) so a bad file is rejected before
    // any state changes — this sanitizer may run mid-mutation (sanitizeTail)
    // and must never throw. Non-throwing cleanses only:
    if (t.balanceAfter != null && !t.balanceAfter!.isFinite) {
      t = t.copyWith(clearBalanceAfter: true);
    }
    // copyWith normalizes: trims, dedupes and caps whatever the file held.
    if (t.tags.isNotEmpty) t = t.copyWith(tags: t.tags);
    if (t.payee.isNotEmpty) t = t.copyWith(payee: normalizePayee(t.payee));
    // What someone else paid, in a category that is not spending here, goes
    // to Other: the file's debt must not go with the category.
    if (t.isFriendPaid &&
        t.acctKey == null &&
        !kPersonCategoryIds.contains(t.categoryId)) {
      final c = categoryById(t.categoryId, fallbackType: t.type);
      if (c.type == TxType.income || c.isTransfer) {
        t = t.copyWith(categoryId: 'other_expense');
      }
    }
    var tx = _sanitizeSplit(t);
    final known = allCategories.any((c) => c.id == tx.categoryId);
    if (known) {
      final cat = categoryById(tx.categoryId);
      tx = tx.type == cat.type ? tx : tx.copyWith(type: cat.type);
      // Re-typing can turn an expense row into income — re-check the share.
      return _sanitizeSplit(tx);
    }
    return _sanitizeSplit(
      tx.copyWith(
        categoryId: tx.type == TxType.expense
            ? 'other_expense'
            : 'other_income',
      ),
    );
  }

  /// The split invariants, enforced on every path that writes a row:
  /// - only expense rows outside the transfer categories carry a share or
  ///   people;
  /// - a share sits inside `[0, amount]` (a hand-edited CSV must not mint
  ///   negative spend);
  /// - people have a name and a positive amount, one entry per person
  ///   (duplicates merge), at most [kMaxSplitPeople];
  /// - when people are named they are the record: the share is what they
  ///   leave of the bill. People who no longer fit (the amount was edited
  ///   down below what they owe) are dropped;
  /// - a Paid for Others row, while that category is a money-out transfer,
  ///   may name the one person its whole amount was lent to ([Tx.isLent]):
  ///   a bill one person owed in full, moved there, keeps them, and any
  ///   other people are dropped as on any transfer;
  /// - only a Repaid to me or Paid back row names who paid or was paid;
  /// - a Borrowed row is owed to someone, the whole of it, and so may be
  ///   spending on no account that is not split or paired: someone else paid
  ///   it ([Tx.isFriendPaid]); a repayment holds what was let go of it
  ///   ([Tx.letGo]), settled, never more than its amount and only for the
  ///   person it names; no other row has either.
  ///
  /// Returns [t] itself when nothing changed.
  Tx _sanitizeSplit(Tx t) {
    var payer = t.repaidBy;
    if (payer != null) {
      final name = normalizePersonName(payer);
      payer =
          (t.categoryId == kRepaidToMeCategoryId ||
                  t.categoryId == kPaidBackCategoryId) &&
              name.isNotEmpty
          ? name
          : null;
    }
    // Null for a share without a name or a positive amount.
    SplitShare? clean(SplitShare p) {
      final name = normalizePersonName(p.name);
      if (name.isEmpty || !p.amount.isFinite || p.amount <= 0) return null;
      return SplitShare(
        name: name,
        amount: p.amount,
        settled: p.settled,
        // What repayments had paid only means something on a settled share,
        // and never more than the share.
        paid: p.settled && p.paid.isFinite
            ? p.paid.clamp(0.0, p.amount).toDouble()
            : 0.0,
      );
    }

    SplitShare? owedTo;
    var people = t.people;
    if (t.owedTo case final o?) {
      final paidForUser =
          t.isFriendPaid &&
          !isTransferCategory(t.categoryId) &&
          t.acctKey == null &&
          t.splitId == null &&
          t.pairId == null &&
          t.myShare == null &&
          // The payer named again as owing the user: the debt to them wins.
          people.every((p) => personKey(p.name) == personKey(o.name));
      if (t.categoryId == kBorrowedCategoryId || paidForUser) {
        owedTo = clean(o.copyWith(amount: t.amount));
        if (paidForUser && owedTo != null) people = const [];
      } else if (payer != null &&
          o.settled &&
          personKey(o.name) == personKey(payer)) {
        owedTo = clean(
          o.copyWith(
            name: payer,
            amount: math.min(o.amount, t.amount),
            paid: 0,
          ),
        );
      }
    }
    final share = t.myShare;
    var newShare = share;
    if (t.type != TxType.expense || isTransferCategory(t.categoryId)) {
      newShare = null;
      final lent =
          t.type == TxType.expense &&
              t.categoryId == kPaidForOthersCategoryId &&
              t.splitId == null &&
              people.length == 1
          ? clean(people.single)
          : null;
      people = [
        if (lent != null && _inPaise(lent.amount) == _inPaise(t.amount)) lent,
      ];
    } else {
      final merged = <String, SplitShare>{};
      for (final raw in people) {
        final p = clean(raw);
        if (p == null) continue;
        final k = personKey(p.name);
        final seen = merged[k];
        if (seen != null) {
          final settled = seen.settled && p.settled;
          merged[k] = SplitShare(
            name: seen.name,
            amount: seen.amount + p.amount,
            settled: settled,
            paid: settled ? seen.paid + p.paid : 0,
          );
        } else if (merged.length < kMaxSplitPeople) {
          merged[k] = p;
        }
      }
      people = List.unmodifiable(merged.values);
      final owed = people.fold(0.0, (s, p) => s + p.amount);
      final left = ((t.amount - owed) * 100).round() / 100;
      if (people.isNotEmpty && left >= 0) {
        newShare = left;
      } else {
        people = const [];
        // NaN survives clamp (every comparison is false) — clear it outright.
        newShare = share == null || !share.isFinite
            ? null
            : share.clamp(0.0, t.amount).toDouble();
      }
    }
    if (newShare == share &&
        payer == t.repaidBy &&
        owedTo == t.owedTo &&
        listEquals(people, t.people)) {
      return t;
    }
    return t.copyWith(
      myShare: newShare,
      clearMyShare: newShare == null,
      people: people,
      repaidBy: payer,
      clearRepaidBy: payer == null,
      owedTo: owedTo,
      clearOwedTo: owedTo == null,
    );
  }

  /// [_sanitizeSplit] over the whole ledger. Caller persists when true.
  bool _sanitizeAllSplits() {
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      final clean = _sanitizeSplit(t);
      if (identical(clean, t)) continue;
      _transactions[i] = clean;
      changed = true;
    }
    return changed;
  }

  /// [_sanitizeSplit] over [categoryId]'s rows, after that category's
  /// direction or transfer flag changed. What someone else paid goes to
  /// Other when it became a transfer, which names nobody ([_retypeRows]
  /// covers a new direction). Caller persists when true.
  bool _sanitizeSplitsIn(String categoryId) {
    var changed = false;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (t.categoryId != categoryId) continue;
      final clean = t.isFriendPaid && isTransferCategory(categoryId)
          ? t.copyWith(categoryId: 'other_expense')
          : _sanitizeSplit(t);
      if (identical(clean, t)) continue;
      _transactions[i] = clean;
      changed = true;
    }
    return changed;
  }

  /// Imports rows from a CSV. With [replace] the rows replace the ledger;
  /// the accounts stay, as categories and rules do: the CSV holds no
  /// account names, balances, limits or links, and a hand-assigned row's
  /// `manual:` key resolves only through the device's account. A key no
  /// account owns gets one, of the kind [acctKinds] gives (the CSV's
  /// acctKind column), else derived from the alert text.
  Future<int> importTransactions(
    List<Tx> txs, {
    required bool replace,
    Map<String, String> acctKinds = const {},
  }) async {
    final sanitized = txs.map(_sanitizeImportedTx).toList();
    void ensureAccounts() {
      _acctKindHints = acctKinds;
      _ensureAccountsForTransactions();
      _acctKindHints = const {};
    }

    if (replace) {
      _transactions
        ..clear()
        ..addAll(sanitized);
      _clearOrphanPairs();
      _moveOldEmiCharges();
      ensureAccounts();
      notifyListeners();
      await _persist(tx: true, accounts: true);
      return sanitized.length;
    }
    final ids = _transactions.map((t) => t.id).toSet();
    final fresh = sanitized.where((t) => !ids.contains(t.id)).toList();
    _transactions.addAll(fresh);
    if (fresh.isNotEmpty) {
      _moveOldEmiCharges();
      _clearOrphanPairs();
      ensureAccounts();
      notifyListeners();
      await _persist(tx: true, accounts: true);
    }
    return fresh.length;
  }

  /// Card, debit card or bank for [key]'s account, for the CSV's acctKind
  /// column ([_acctKinds]' words); '' for a key no card or bank owns.
  String acctKindOfKey(String? key) {
    if (key == null || key.startsWith('manual:')) return '';
    return switch (accountForKey(key)?.type) {
      AccountType.creditCard => 'card',
      AccountType.debitCard => 'debit',
      AccountType.bank => 'bank',
      _ => '',
    };
  }

  /// Deletes every transaction and account, plus the fired budget-alert
  /// and unusual-spending markers. A stale marker would otherwise suppress
  /// this month's alerts after the data that earned them is gone.
  ///
  /// With [includeConfig] the wipe also covers rules, import rules, groups,
  /// budgets, custom categories and built-in overrides, then reseeds the
  /// built-in defaults — a true factory reset.
  ///
  /// Answers whether the emptied data reached storage: false when the
  /// ledger or the save after it could not be written, which the storage
  /// banner also shows.
  Future<bool> clearAll({bool includeConfig = false}) async {
    // Everything in memory is cleared and the listeners told before the
    // first await: a frame built while the storage work runs would mix the
    // emptied lists with figures cached from the old data.
    // A ledger write that took its rows before this point and has not
    // reached the store yet saves nothing ([_persistOrThrow]).
    _txVoidThrough = _txWriteSeq;
    _transactions.clear();
    _accounts.clear();
    _setAsideAccounts.clear();
    _keyIndex.clear();
    // No account is left for an Undo to put a hand-assignment key back on.
    _manualKeyOwners.clear();
    _taken.clear();
    // Past refunds waiting for review name rows that are gone.
    _refundReviewIds.clear();
    _reminderMarks.clear();
    // With the rows gone, a rescan may bring back any alert.
    _discardedImports.clear();
    // With no Cash account left, the first ATM alert asks again.
    _atmAutoMove = false;
    _atmMoves.clear();
    _released.clear();
    if (includeConfig) {
      _rules.clear();
      _importRules.clear();
      _groups.clear();
      _groupAssignments.clear();
      _budgets.clear();
      _merchantAliases.clear();
      _reminders.clear();
      _tagColors.clear();
      _savedTags.clear();
      _savedFilters.clear();
      _favourites.clear();
      _subscriptionPins.clear();
      _patternPaid.clear();
      setCustomCategories(const []);
      setBuiltinOverrides(const {});
      // Reseed immediately (flags stay set) so the app keeps working
      // without a restart — built-ins are the factory state, not "empty".
      _seedDefaultRules();
      _seedDefaultImportRules();
      _seedDefaultGroups();
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    for (final key
        in prefs
            .getKeys()
            .where(
              (k) =>
                  k.startsWith('budget_alert_fired_') ||
                  k.startsWith(kRangeBudgetAlertPrefix) ||
                  k.startsWith('price_rise_fired_') ||
                  k.startsWith('unusual_alert_fired_'),
            )
            .toList()) {
      await prefs.remove(key);
    }
    // The unreadable alerts kept for the import warning hold bank SMS text.
    await prefs.remove(kImportHealthKey);
    await prefs.remove(_refundSuggestIdsKey);
    await prefs.remove(_discardedImportsKey);
    await prefs.remove(_atmAutoMoveKey);
    // The copies load kept of what it could not read go with the data they
    // copy: the ledger's holds bank alert text.
    for (final key in [
      _txKey,
      _accountsKey,
      if (includeConfig) ...[
        _rulesKey,
        _importRulesKey,
        _customCategoriesKey,
        _builtinOverridesKey,
        _groupsKey,
        _budgetsKey,
        _merchantAliasesKey,
        _remindersKey,
        _tagColorsKey,
        _tagNamesKey,
        _savedFiltersKey,
        _favouritesKey,
        _subscriptionPinsKey,
        _patternPaidKey,
      ],
    ]) {
      await _removeCorruptCopy(prefs, key);
    }
    // The store removes the older copies of the ledger, each holding bank
    // alert text, and writes the empty ledger with no backup, as one job.
    // The save below writes it again (its backup then holds the empty
    // ledger). When the store could not write it, the ledger is left out
    // of that save, whose backup would hold the old rows; the banner shows,
    // and deleting again removes them.
    var ledgerCleared = true;
    try {
      await _ledger.clearForDeleteAll(prefs);
    } catch (_) {
      ledgerCleared = false;
    }
    final saved = await _persist(
      tx: ledgerCleared,
      accounts: true,
      rules: includeConfig,
      importRules: includeConfig,
      categories: includeConfig,
      overrides: includeConfig,
      groups: includeConfig,
      budgets: includeConfig,
      aliases: includeConfig,
      reminders: includeConfig,
      marks: includeConfig,
    );
    if (!ledgerCleared && !_persistFailed) {
      _persistFailed = true;
      notifyListeners();
    }
    return ledgerCleared && saved;
  }

  /// Full snapshot of stored data, suitable for JSON backup.
  ///
  /// Raw SMS bodies are deliberately excluded: they are bulky, privacy-heavy
  /// (they leave the device via Drive backups), and everything a restore
  /// needs — sender, ref, amounts, account links, card-ness — is exported as
  /// its own field. No export carries them: the CSV and PDF omit them too, so
  /// alert text never leaves the app. The merchant each alert names goes as
  /// `smsMerchant`, so a restored row keeps its title, alias and
  /// subscription mark.
  Map<String, dynamic> exportData() => {
    'app': 'expense_tracker',
    // v10: transactions may carry `myShare` (group splits).
    // v11: callers may add a 'settings' block (SettingsProvider.toBackupMap
    // — monthly cap, alert flags, auto-import cadence, theme); applied on
    // replace-mode restores only.
    // v12: `merchantAliases` (identity → display name).
    // v13: `reminders` collection; transactions may carry `pairId`.
    // v14: transactions may carry `tags` (a list of strings).
    // v15: transactions may carry `people` (split shares) and `repaidBy`.
    // v16: `tagColors` (tag key → ARGB) and `subscriptionPins` (recurring
    // key → cycle name).
    // v17: reminders may carry `cycle`, `anchorMonth`, `autoAdd`,
    // `accountId` and `autoSince`.
    // v18: transactions may carry `countIn`.
    // v19: accounts may be type `wallet` and carry `service`, `holdsPoints`
    // and `pointValue`; transactions may carry `walletCounted`.
    // v20: reminders may carry `createdOn`; `patternPaid` (detected
    // payment key → due date marked paid).
    // v21: accounts may carry `linkedByHand` (keys typed in by hand).
    // v22: reminders may carry `onDate` (a one-time reminder).
    // v23: transactions may carry `unseen`.
    // v24: budgets may carry `icon`.
    // v25: reminders and subscription pins may carry cycle `halfYearly`.
    // v26: accounts may be type `debitCard` and carry `linkedAccountId`;
    // `acctKinds` may hold `'debit'`.
    // v27: transactions may carry `refundOf` (the purchase a refund pays
    // back).
    // v28: transactions may carry `payee` (Paid to on a manual entry).
    // v29: SMS transactions may carry `smsMerchant` (the merchant the alert
    // names, in place of the alert text).
    // v30: SMS transactions may carry `smsAt` (when a re-dated row's alert
    // arrived); `discardedImports` (hashes of deleted or discarded alerts,
    // never their text).
    // v31: transactions may carry `splitId`, `guessed` and `noCashback`;
    // credit cards may carry `rewards`; rows may sit in the built-in
    // `to_sort_expense` and `to_sort_income` categories.
    // v32: budgets may carry 'tag', 'from' and 'to'; accounts may be type 'cash' and carry 'cashDefault'; 'atmAutoMove'.
    // v33: transactions may carry 'rewardGroup' and 'rewardPickedAt'; reward
    // groups may carry 'id', 'name', 'merchantWords' and 'minimum';
    // 'tagNames' (tags saved with no payments).
    // v34: rules may carry 'payee' and 'tags'; 'savedFilters'.
    // v35: card rewards may carry 'wholeHundreds'.
    // v36: SMS transactions may carry 'receivedMs' (when the alert reached
    // the phone, epoch milliseconds).
    // v37: credit cards may carry 'emiPlans'; transactions may carry
    // 'emiPlanId' (a card EMI bill's charges).
    // v38: rows may sit in the built-in `fees` category (Fees & Charges);
    // `setAsideAccounts` (stored accounts that did not load, as stored).
    // v39: 'favourites'.
    // v40: bank accounts may carry 'gapCheckOff' and 'lowBalanceAt'; the
    // settings block may carry 'ignoredGaps'.
    // v41: transactions may carry 'owedTo' (beside 'repaidBy': the part of
    // the repayment let go, always settled); rows may sit in the built-in
    // `borrowed` and `paid_back` categories, the latter with 'repaidBy', and
    // a `paid_for_others` row may carry one of 'people'.
    // v42: 'owedTo' may be on spending with no 'acctKey': who paid it for
    // the user, 'amount' being the user's share alone.
    'version': backupVersion,
    'transactions': [for (final t in _transactions) _backupJsonOf(t)],
    'discardedImports': _discardedImports.toList(),
    'accounts': _accounts.map((a) => a.toJson()).toList(),
    if (_setAsideAccounts.isNotEmpty)
      'setAsideAccounts': List.of(_setAsideAccounts),
    // v9 addition: card/bank (v26: or debit) kind per SMS-derived account
    // key. Bodies are
    // stripped from the export, so a restore can no longer derive card-ness
    // from the SMS — without this, an orphaned card key (account deleted
    // pre-export) would re-materialise as a BANK account and its
    // outstanding would inflate the restored net worth.
    'acctKinds': _acctKinds(),
    // v4 addition: without these, restoring on a fresh install left rows
    // pointing at unknown category ids (displayed as "Other").
    'categories': customCategories.map((c) => c.toJson()).toList(),
    // v6 additions: parent groups, their assignments, and spend budgets.
    'groups': _groups.map((g) => g.toJson()).toList(),
    'groupAssignments': Map<String, String>.from(_groupAssignments),
    'budgets': _budgets.map((b) => b.toJson()).toList(),
    // v7 addition: cosmetic edits to built-in categories.
    'builtinOverrides': builtinOverrides.values.map((c) => c.toJson()).toList(),
    // v8 additions: classifier and import rules — a restore used to lose
    // every user rule silently (built-ins reseed, so the Cockpit Rules tab
    // looked populated and the loss was invisible).
    'rules': _rules.map((r) => r.toJson()).toList(),
    'importRules': _importRules.map((r) => r.toJson()).toList(),
    'merchantAliases': Map<String, String>.from(_merchantAliases),
    'reminders': _reminders.map((r) => r.toJson()).toList(),
    'tagColors': Map<String, int>.from(_tagColors),
    'tagNames': List<String>.from(_savedTags),
    'savedFilters': _savedFilters.map((f) => f.toJson()).toList(),
    'favourites': _favourites.map((f) => f.toJson()).toList(),
    'subscriptionPins': {
      for (final e in _subscriptionPins.entries) e.key: e.value.name,
    },
    'patternPaid': Map<String, String>.from(_patternPaid),
    // v32 addition: whether ATM withdrawals move to Cash on import.
    'atmAutoMove': _atmAutoMove,
  };

  /// Removes the copy [load] keeps of [key]'s bytes when they could not be
  /// read whole. Best effort: a copy left behind only takes space. The
  /// ledger's copy may also be a file in the ledger's folder.
  Future<void> _removeCorruptCopy(SharedPreferences prefs, String key) async {
    try {
      await prefs.remove('${key}_corrupt');
    } catch (_) {}
    if (key == _txKey) await _ledger.removeCorrupt();
  }

  /// The backup format [exportData] writes; see the history beside its
  /// 'version' entry. [importData] refuses a file from a newer format.
  @visibleForTesting
  static const int backupVersion = 42;

  /// Where in decoded JSON [node] the first number that is not finite sits,
  /// as `.accounts[2].manualBalance`, or null when every number is finite.
  /// Builds no text on the way down, so a clean file costs one walk.
  static String? _nonFinitePath(Object? node) {
    if (node is double) return node.isFinite ? null : '';
    if (node is Map) {
      for (final e in node.entries) {
        final at = _nonFinitePath(e.value);
        if (at != null) return '.${e.key}$at';
      }
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        final at = _nonFinitePath(node[i]);
        if (at != null) return '[$i]$at';
      }
    }
    return null;
  }

  /// [t] as a backup holds it: no alert text, the merchant it names instead.
  static Map<String, dynamic> _backupJsonOf(Tx t) {
    final json = t.toJson()..remove('smsBody');
    final merchant = alertMerchantOf(t);
    if (merchant.isNotEmpty) json['smsMerchant'] = merchant;
    return json;
  }

  /// Card/bank kind for every SMS-derived account key in the ledger.
  /// Prefers the owning account's actual type; falls back to deriving from
  /// the SMS body (still present on-device); records nothing when there is
  /// no evidence either way.
  Map<String, String> _acctKinds() {
    final kinds = <String, String>{};
    for (final t in _transactions) {
      final key = t.acctKey;
      if (key == null || key.startsWith('manual:') || kinds.containsKey(key)) {
        continue;
      }
      final owner = accountForKey(key);
      final String kind;
      if (owner != null) {
        kind = switch (owner.type) {
          AccountType.creditCard => 'card',
          AccountType.debitCard => 'debit',
          _ => 'bank',
        };
      } else if (t.smsText.isNotEmpty) {
        final (_, card, debit) = SmsTxnParser.accountKeyAndKindOf(
          t.sender,
          t.smsText,
        );
        kind = card
            ? 'card'
            : debit
            ? 'debit'
            : 'bank';
      } else {
        continue;
      }
      kinds[key] = kind;
    }
    return kinds;
  }

  /// Moves the EMI charges rows v2.3.8 recorded in Bills & Utilities to
  /// Fees & Charges ([kEmiChargesCategoryId]) in place; a row the user
  /// picked a category for stays. Runs on every launch and restore. True
  /// when a row moved.
  bool _moveOldEmiCharges() {
    var moved = false;
    for (var i = 0; i < _transactions.length; i++) {
      final t = _transactions[i];
      if (t.emiPlanId == null || t.categoryId != 'bills' || t.userCategorized) {
        continue;
      }
      _transactions[i] = t.copyWith(categoryId: kEmiChargesCategoryId);
      moved = true;
    }
    return moved;
  }

  /// Restores data from an [exportData]-shaped map.
  ///
  /// With [replace] everything is overwritten; otherwise entries are merged,
  /// skipping ids that already exist. Returns transactions added. Any
  /// `goals` from older backups are ignored (the feature was removed).
  /// A second transaction or account with an id already in the file is
  /// dropped. Throws [FormatException] when the payload is not a valid
  /// backup, holds a number that is not finite or is too large, or comes
  /// from a newer format; and on a replace whose save failed, after putting
  /// the data from before back.
  Future<int> importData(
    Map<String, dynamic> data, {
    required bool replace,
  }) async {
    final rawTx = data['transactions'];
    if (data['app'] != 'expense_tracker' || rawTx is! List) {
      throw const FormatException('Not an Expense Tracker backup file');
    }
    // jsonDecode reads a figure such as 1e999 as Infinity, which every
    // later save fails to encode. Any such number, in any field (card
    // rewards and the settings block included), rejects the file before
    // any state changes.
    final badNumber = _nonFinitePath(data);
    if (badNumber != null) {
      throw FormatException(
        'Backup contains an invalid number '
        '(${badNumber.replaceFirst('.', '')}).',
      );
    }
    // Parse everything up front so a malformed entry rejects the whole file
    // instead of leaving a half-imported state.
    //
    // Pre-v5 backups stored the raw SMS body in `note`; move it into smsBody.
    // v5+ backups are trusted verbatim — an sms row there with an empty
    // smsBody and a non-empty note carries a genuine user note.
    final version = (data['version'] as num?)?.toInt() ?? 0;
    // A newer build's fields would be dropped without a word.
    if (version > backupVersion) {
      throw const FormatException(
        'This backup was made by a newer version of the app. Update the '
        'app, then restore it.',
      );
    }
    var txs = rawTx
        .map((e) => Tx.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    // Mirrors the CSV importer's amount guard: a non-finite amount poisons
    // every jsonEncode persist for the rest of the session, and a
    // non-positive one silently corrupts totals — reject the file up here,
    // BEFORE any state is touched, like every other malformed entry.
    for (final t in txs) {
      if (!t.amount.isFinite ||
          t.amount <= 0 ||
          t.amount > SmsTxnParser.maxAmount) {
        throw const FormatException(
          'Backup contains a transaction with an invalid amount.',
        );
      }
    }
    // Other figures may be negative (a card in credit, a balance after an
    // overdraft) but none may pass the ceiling the alert parser uses.
    void notTooLarge(double? v, String where) {
      if (v != null && v.abs() > SmsTxnParser.maxAmount) {
        throw FormatException(
          'Backup contains an amount that is too large ($where).',
        );
      }
    }

    for (final (i, t) in txs.indexed) {
      notTooLarge(t.balanceAfter, 'transactions[$i].balanceAfter');
      notTooLarge(t.myShare, 'transactions[$i].myShare');
      for (final p in t.people) {
        notTooLarge(p.amount, 'transactions[$i].people');
        notTooLarge(p.paid, 'transactions[$i].people');
      }
      notTooLarge(t.owedTo?.amount, 'transactions[$i].owedTo');
      notTooLarge(t.owedTo?.paid, 'transactions[$i].owedTo');
    }
    // The first row with an id wins: a second one would reach the ledger
    // as a duplicate, in a merge as well as a replace. Dropped after the
    // checks, so their messages count entries as the file does.
    final seenTxIds = <String>{};
    txs = txs.where((t) => seenTxIds.add(t.id)).toList();
    if (version < 5) {
      txs = txs.map((t) => t.migrateSmsBodyFromNote()).toList();
    }
    // Accounts are a v2 addition — absent in older backups (defaults to none).
    final rawAccounts = data['accounts'];
    final fileAccounts = rawAccounts is List
        ? rawAccounts
              .map((e) => Account.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList()
        : <Account>[];
    for (final (i, a) in fileAccounts.indexed) {
      notTooLarge(a.manualBalance, 'accounts[$i].manualBalance');
      notTooLarge(a.creditLimit, 'accounts[$i].creditLimit');
      notTooLarge(a.goalAmount, 'accounts[$i].goalAmount');
      notTooLarge(a.lowBalanceAt, 'accounts[$i].lowBalanceAt');
      notTooLarge(a.pointValue, 'accounts[$i].pointValue');
    }
    // The first account with an id wins, as for rows above.
    final seenAccountIds = <String>{};
    final accounts = fileAccounts
        .where((a) => seenAccountIds.add(a.id))
        .toList();
    // v38: the accounts set aside when the backup was made, as stored. A
    // replace restore sets them aside again, so the backup loses nothing.
    final rawSetAside = data['setAsideAccounts'];
    final fileSetAside = [
      if (rawSetAside is List)
        for (final e in rawSetAside)
          if (_writable(e)) e,
    ];
    // Custom categories are a v4 addition — absent in older backups (null,
    // meaning "leave whatever the device already has").
    final rawCategories = data['categories'];
    final categories = rawCategories is List
        ? rawCategories
              .map(
                (e) => TxCategory.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList()
        : null;
    // Groups, assignments and budgets are v6 additions — absent in older
    // backups (null, meaning "leave whatever the device already has").
    final rawGroups = data['groups'];
    final importedGroups = rawGroups is List
        ? rawGroups
              .map(
                (e) =>
                    CategoryGroup.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList()
        : null;
    final rawAssignments = data['groupAssignments'];
    final importedAssignments = rawAssignments is Map
        ? Map<String, String>.from(rawAssignments)
        : null;
    final rawBudgets = data['budgets'];
    final importedBudgets = rawBudgets is List
        ? rawBudgets
              .map(
                (e) =>
                    SpendBudget.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList()
        : null;
    for (final (i, b) in (importedBudgets ?? const <SpendBudget>[]).indexed) {
      notTooLarge(b.limit, 'budgets[$i].limit');
    }
    // v12 addition; absent = leave the device's aliases alone.
    final rawAliases = data['merchantAliases'];
    final importedAliases = rawAliases is Map
        ? _decodeAliases(rawAliases)
        : null;
    // v16 additions, same absent-means-keep rule.
    final rawTagColors = data['tagColors'];
    final importedTagColors = rawTagColors is Map
        ? _decodeTagColors(rawTagColors)
        : null;
    // v33, same absent-means-keep rule.
    final rawTagNames = data['tagNames'];
    final importedTagNames = rawTagNames is List
        ? _decodeTagNames(rawTagNames)
        : null;
    // v34, same absent-means-keep rule.
    final rawSavedFilters = data['savedFilters'];
    final importedSavedFilters = rawSavedFilters is List
        ? _decodeSavedFilters(rawSavedFilters)
        : null;
    // v39, same absent-means-keep rule.
    final rawFavourites = data['favourites'];
    final importedFavourites = rawFavourites is List
        ? _decodeFavourites(rawFavourites)
        : null;
    for (final f in importedFavourites ?? const <Favourite>[]) {
      notTooLarge(f.amount, 'favourites');
    }
    final rawPins = data['subscriptionPins'];
    final importedPins = rawPins is Map ? _decodePins(rawPins) : null;
    final rawPatternPaid = data['patternPaid'];
    final importedPatternPaid = rawPatternPaid is Map
        ? _decodePatternPaid(rawPatternPaid)
        : null;
    // v30 addition, same absent-means-keep rule. Only hash-shaped entries.
    final rawDiscarded = data['discardedImports'];
    final importedDiscarded = rawDiscarded is List
        ? [
            for (final e in rawDiscarded)
              if (e is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(e)) e,
          ]
        : null;
    // v32 addition, same absent-means-keep rule; replace mode only.
    final rawAtmAutoMove = data['atmAutoMove'];
    final importedAtmAutoMove = rawAtmAutoMove is bool ? rawAtmAutoMove : null;
    // v13 addition, same absent-means-keep rule.
    final rawReminders = data['reminders'];
    final importedReminders = rawReminders is List
        ? rawReminders
              .map(
                (e) => Reminder.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList()
        : null;
    for (final (i, r) in (importedReminders ?? const <Reminder>[]).indexed) {
      notTooLarge(r.expectedAmount, 'reminders[$i].expectedAmount');
    }
    // Built-in overrides are a v7 addition. Ids that aren't built-ins are
    // dropped (a hand-edited file must not invent categories); since
    // built-ins became fully editable, type/transfer-ness is TRUSTED from
    // the file — except for the two fallback "Other" ids, whose structure
    // stays anchored to the definition.
    // Rules are a v8 addition — absent in older backups (null, meaning
    // "leave whatever the device already has").
    final rawRules = data['rules'];
    final importedRules = rawRules is List
        ? rawRules
              .map(
                (e) => ClassifierRule.fromJson(
                  Map<String, dynamic>.from(e as Map),
                ),
              )
              .toList()
        : null;
    final rawImportRules = data['importRules'];
    final importedImportRules = rawImportRules is List
        ? rawImportRules
              .map(
                (e) => ImportRule.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList()
        : null;
    final rawOverrides = data['builtinOverrides'];
    Map<String, TxCategory>? importedOverrides;
    if (rawOverrides is List) {
      importedOverrides = {};
      for (final e in rawOverrides) {
        final parsed = TxCategory.fromJson(Map<String, dynamic>.from(e as Map));
        final base = kCategories.where((c) => c.id == parsed.id).firstOrNull;
        if (base == null) continue;
        final structural =
            parsed.id == kPaidForOthersCategoryId ||
            !hasLockedStructure(parsed.id);
        importedOverrides[parsed.id] = TxCategory(
          id: parsed.id,
          label: parsed.label,
          type: structural ? parsed.type : base.type,
          icon: parsed.icon,
          color: parsed.color,
          isTransfer: structural ? parsed.isTransfer : base.isTransfer,
        );
      }
    }

    // v9 addition: card/bank hints for SMS-derived account keys (bodies are
    // stripped, so this is the only card-ness evidence a restore has).
    final rawKinds = data['acctKinds'];
    final kindHints = <String, String>{
      if (rawKinds is Map)
        for (final e in rawKinds.entries)
          if (e.value == 'card' || e.value == 'bank' || e.value == 'debit')
            '${e.key}': e.value as String,
    };

    // Drop assignment entries whose group doesn't exist after the import —
    // possible after a merge that skipped an incoming group.
    void sanitizeAssignments() {
      final ids = _groups.map((g) => g.id).toSet();
      _groupAssignments.removeWhere((_, gid) => !ids.contains(gid));
    }

    // Enforce the tx.type == category.type invariant (and remap unknown
    // category ids to the row-type "Other") on [rows] — the last [count]
    // entries of _transactions. Must run AFTER the category registry
    // reflects the backup, or valid custom-category rows would be remapped.
    void sanitizeTail(int count) {
      for (
        var i = _transactions.length - count;
        i < _transactions.length;
        i++
      ) {
        _transactions[i] = _sanitizeImportedTx(_transactions[i]);
      }
    }

    if (replace) {
      // A replace must land whole or not at all: a write that failed half
      // way used to leave the file's rows with the device's old accounts,
      // categories and reminders. What is in memory is copied here, with no
      // await between the copy and the change, and when a write fails it
      // is put back and saved again through the same writes, so the ledger
      // write keeps its ordering guard.
      final prefs = await SharedPreferences.getInstance();
      // A marks key whose collection failed to load is never saved while
      // its warning stands (see _persistOrThrow), so its stored bytes read
      // now are still current, and are what a failed replace puts back.
      final marksBefore = {
        for (final (name, key) in const [
          ('tag colours', _tagColorsKey),
          ('tag names', _tagNamesKey),
          ('saved filters', _savedFiltersKey),
          ('favourites', _favouritesKey),
          ('subscription marks', _subscriptionPinsKey),
          ('payment marks', _patternPaidKey),
        ])
          if (_loadWarnings.contains(name)) key: prefs.getString(key),
      };
      final before = (
        tx: List.of(_transactions),
        accounts: List.of(_accounts),
        setAside: List.of(_setAsideAccounts),
        categories: customCategories,
        overrides: builtinOverrides,
        groups: List.of(_groups),
        assignments: Map.of(_groupAssignments),
        budgets: List.of(_budgets),
        aliases: Map.of(_merchantAliases),
        reminders: List.of(_reminders),
        tagColors: Map.of(_tagColors),
        savedTags: List.of(_savedTags),
        savedFilters: List.of(_savedFilters),
        favourites: List.of(_favourites),
        pins: Map.of(_subscriptionPins),
        patternPaid: Map.of(_patternPaid),
        rules: List.of(_rules),
        importRules: List.of(_importRules),
        discarded: List.of(_discardedImports),
        atmAutoMove: _atmAutoMove,
        reminderMarks: Map.of(_reminderMarks),
        warnings: List.of(_loadWarnings),
      );
      // A change made while the replace's save was awaited (an import from
      // a notification, say) is lost here with the file's data: keeping it
      // would leave a state that is neither the old data nor the new.
      Future<void> rollBack(Future<void> Function() writeBack) async {
        void refill<T>(List<T> list, List<T> from) => list
          ..clear()
          ..addAll(from);
        void refillMap<K, V>(Map<K, V> map, Map<K, V> from) => map
          ..clear()
          ..addAll(from);
        refill(_transactions, before.tx);
        refill(_accounts, before.accounts);
        refill(_setAsideAccounts, before.setAside);
        setCustomCategories(before.categories);
        setBuiltinOverrides(before.overrides);
        refill(_groups, before.groups);
        refillMap(_groupAssignments, before.assignments);
        refill(_budgets, before.budgets);
        refillMap(_merchantAliases, before.aliases);
        refill(_reminders, before.reminders);
        refillMap(_tagColors, before.tagColors);
        refill(_savedTags, before.savedTags);
        refill(_savedFilters, before.savedFilters);
        refill(_favourites, before.favourites);
        refillMap(_subscriptionPins, before.pins);
        refillMap(_patternPaid, before.patternPaid);
        refill(_rules, before.rules);
        refill(_importRules, before.importRules);
        _discardedImports
          ..clear()
          ..addAll(before.discarded);
        _atmAutoMove = before.atmAutoMove;
        refillMap(_reminderMarks, before.reminderMarks);
        refill(_loadWarnings, before.warnings);
        _rebuildKeyIndex();
        // Storage gets the old data back from memory, through the writes
        // the replace made: memory holds an edit whose own save was still
        // being encoded when the restore began, which stored bytes read
        // then would not. A collection with no key before gets one holding
        // what memory has, often empty. Should a write fail again, memory
        // holds the old data and the save-failed banner's Retry writes it.
        var putBack = true;
        try {
          await writeBack();
        } catch (_) {
          putBack = false;
        }
        for (final MapEntry(:key, :value) in marksBefore.entries) {
          try {
            final ok = value == null
                ? await prefs.remove(key)
                : await prefs.setString(key, value);
            putBack = ok && putBack;
          } catch (_) {
            putBack = false;
          }
        }
        if (!putBack) _persistFailed = true;
        notifyListeners();
      }

      _transactions
        ..clear()
        ..addAll(txs);
      _accounts
        ..clear()
        ..addAll(accounts);
      // The file's accounts replace every stored one, the set aside too,
      // and those the file itself set aside are set aside again.
      _setAsideAccounts
        ..clear()
        ..addAll(fileSetAside);
      if (categories != null) setCustomCategories(categories);
      if (importedOverrides != null) setBuiltinOverrides(importedOverrides);
      if (importedGroups != null) {
        _groups
          ..clear()
          ..addAll(importedGroups);
      }
      if (importedAssignments != null) {
        _groupAssignments
          ..clear()
          ..addAll(importedAssignments);
      }
      if (importedGroups != null || importedAssignments != null) {
        sanitizeAssignments();
      }
      if (importedBudgets != null) {
        _budgets
          ..clear()
          ..addAll(importedBudgets);
      }
      if (importedAliases != null) {
        _merchantAliases
          ..clear()
          ..addAll(importedAliases);
      }
      if (importedReminders != null) {
        _reminders
          ..clear()
          ..addAll(importedReminders);
      }
      if (importedTagColors != null) {
        _tagColors
          ..clear()
          ..addAll(importedTagColors);
      }
      if (importedTagNames != null) {
        _savedTags
          ..clear()
          ..addAll(importedTagNames);
      }
      if (importedSavedFilters != null) {
        _savedFilters
          ..clear()
          ..addAll(importedSavedFilters);
      }
      if (importedFavourites != null) {
        _favourites
          ..clear()
          ..addAll(importedFavourites);
      }
      if (importedPins != null) {
        _subscriptionPins
          ..clear()
          ..addAll(importedPins);
      }
      if (importedPatternPaid != null) {
        _patternPaid
          ..clear()
          ..addAll(importedPatternPaid);
      }
      if (importedRules != null) {
        _rules
          ..clear()
          ..addAll(importedRules);
      }
      if (importedImportRules != null) {
        _importRules
          ..clear()
          ..addAll(importedImportRules);
      }
      if (importedDiscarded != null) {
        _discardedImports
          ..clear()
          ..addAll(importedDiscarded);
        _capDiscarded();
      }
      if (importedAtmAutoMove != null) _atmAutoMove = importedAtmAutoMove;
      // Registry is final now — safe to enforce the type/category invariant
      // (CSV imports get this via importTransactions; this path didn't).
      sanitizeTail(_transactions.length);
      _clearOrphanPairs();
      _moveOldEmiCharges();
      // Rows and reminders come from the file; a record from the replaced
      // ones could undo a mark on a restored row with the same id.
      _reminderMarks.clear();
      // A collection the file supplies is whole again: it may be saved,
      // and its load warning goes.
      _loadWarnings.removeWhere(
        (name) => switch (name) {
          'transactions' ||
          'some transactions' ||
          'accounts' ||
          'some accounts' => true,
          'categories' => categories != null,
          'category styles' => importedOverrides != null,
          'groups' || 'some groups' =>
            importedGroups != null || importedAssignments != null,
          'budgets' || 'some budgets' => importedBudgets != null,
          'merchantAliases' => importedAliases != null,
          'reminders' || 'some reminders' => importedReminders != null,
          'rules' => importedRules != null,
          'import rules' => importedImportRules != null,
          'tag colours' => importedTagColors != null,
          'tag names' => importedTagNames != null,
          'saved filters' => importedSavedFilters != null,
          'favourites' => importedFavourites != null,
          'subscription marks' => importedPins != null,
          'payment marks' => importedPatternPaid != null,
          _ => false,
        },
      );
      // Accounts the backup carried set aside stay set aside, with their
      // warning, so the steps below leave their links alone.
      if (_setAsideAccounts.isNotEmpty) _loadWarnings.add('some accounts');
      final remindersSanitized = _sanitizeReminders();
      _sanitizeAccountLinks();
      _rebuildKeyIndex();
      _acctKindHints = kindHints;
      _ensureAccountsForTransactions();
      _acctKindHints = const {};
      notifyListeners();
      // Writes what memory holds for every collection the file supplies:
      // the restored data, or after a failure the data from before.
      Future<void> writeAll() async {
        await _persistOrThrow(
          tx: true,
          accounts: true,
          categories: categories != null,
          overrides: importedOverrides != null,
          groups: importedGroups != null || importedAssignments != null,
          budgets: importedBudgets != null,
          aliases: importedAliases != null,
          reminders: importedReminders != null || remindersSanitized,
          rules: importedRules != null,
          importRules: importedImportRules != null,
          marks:
              importedTagColors != null ||
              importedTagNames != null ||
              importedSavedFilters != null ||
              importedFavourites != null ||
              importedPins != null ||
              importedPatternPaid != null,
          discards: importedDiscarded != null,
        );
        if (importedAtmAutoMove != null &&
            !await prefs.setBool(_atmAutoMoveKey, _atmAutoMove)) {
          throw StateError('A storage write failed');
        }
      }

      try {
        await writeAll();
      } catch (_) {
        await rollBack(writeAll);
        // A FormatException, so the restore screens show this text after
        // "Import failed:" rather than calling the file unreadable.
        throw const FormatException(
          'Could not save the restored data. The data from before the '
          'restore is kept.',
        );
      }
      // The copy kept of a collection that once failed to load is replaced
      // on purpose by the file's data: it goes, with the bank alert text
      // the ledger copy holds.
      for (final (supplied, key) in [
        (true, _txKey),
        (true, _accountsKey),
        (categories != null, _customCategoriesKey),
        (importedOverrides != null, _builtinOverridesKey),
        (importedGroups != null || importedAssignments != null, _groupsKey),
        (importedBudgets != null, _budgetsKey),
        (importedAliases != null, _merchantAliasesKey),
        (importedReminders != null, _remindersKey),
        (importedRules != null, _rulesKey),
        (importedImportRules != null, _importRulesKey),
        (importedTagColors != null, _tagColorsKey),
        (importedTagNames != null, _tagNamesKey),
        (importedSavedFilters != null, _savedFiltersKey),
        (importedFavourites != null, _favouritesKey),
        (importedPins != null, _subscriptionPinsKey),
        (importedPatternPaid != null, _patternPaidKey),
      ]) {
        if (supplied) await _removeCorruptCopy(prefs, key);
      }
      if (_persistFailed) {
        _persistFailed = false;
        notifyListeners();
      }
      return txs.length;
    }

    final txIds = _transactions.map((t) => t.id).toSet();
    final acctIds = _accounts.map((a) => a.id).toSet();
    final newTxs = txs.where((t) => !txIds.contains(t.id)).toList();
    // Accounts carry a second identity — their key set. Ids are minted
    // per-device, so the same real account arrives from another device
    // under a fresh id; matching by id alone would append a duplicate whose
    // keys then steal every transaction from the device's account (the key
    // index is last-writer-wins). Fold key-overlapping imports into the
    // existing owner instead; the device account's name, balance and limit
    // stay authoritative, matching the merge convention everywhere else.
    final newAccounts = <Account>[];
    // Folding mutates an existing account in place, so the "anything
    // changed" gate below must see it — appended-list emptiness alone would
    // skip the key-index rebuild and the persist.
    var accountKeysFolded = false;
    // Imported account id -> the device account it folded into, so an
    // imported reminder paying from it keeps paying from the same account.
    final foldedInto = <String, String>{};
    // A card's EMI plans join the device's card: new ids are added, and a
    // plan on both keeps the larger count of bills dealt with, so no bill
    // is recorded twice.
    bool foldPlans(int i, Account from) {
      final merged = _mergedEmiPlans(_accounts[i], from);
      if (merged == null) return false;
      _accounts[i] = _accounts[i].copyWith(emiPlans: merged);
      return true;
    }

    // An account set aside at load is the device's too: the file's copy of
    // it takes its place, and its numbers are owned, so no other imported
    // account takes them.
    final setAsideReplaced = <String>{};
    // A backup made while an account was set aside carries it: one this
    // phone holds neither live nor set aside joins the set-aside list, with
    // the warning, so its numbers stay its own and links to it hold, as
    // after a replace restore.
    var setAsideAdded = false;
    final asideIds = {
      for (final e in _setAsideAccounts)
        if (e is Map) e['id'],
    };
    final asideJson = {for (final e in _setAsideAccounts) jsonEncode(e)};
    for (final e in fileSetAside) {
      final id = e is Map ? e['id'] : null;
      if (id is String && (acctIds.contains(id) || asideIds.contains(id))) {
        continue;
      }
      if (!asideJson.add(jsonEncode(e))) continue;
      _setAsideAccounts.add(e);
      asideIds.add(id);
      setAsideAdded = true;
    }
    if (setAsideAdded && !_loadWarnings.contains('some accounts')) {
      _loadWarnings.add('some accounts');
    }
    for (var a in accounts) {
      if (acctIds.contains(a.id)) {
        if (foldPlans(_accounts.indexWhere((e) => e.id == a.id), a)) {
          accountKeysFolded = true;
        }
        continue;
      }
      final asideIndex = _setAsideAccounts.indexWhere(
        (e) => e is Map && e['id'] == a.id,
      );
      if (asideIndex != -1) {
        _setAsideAccounts.removeWhere((e) => e is Map && e['id'] == a.id);
        setAsideReplaced.add(a.id);
        final kept = {
          for (final k in a.keys)
            if (_keyIndex[k] == null) k,
        };
        newAccounts.add(
          a.copyWith(
            keys: kept,
            linkedByHand: a.linkedByHand.intersection(kept),
          ),
        );
        continue;
      }
      final reserved = _setAsideKeys;
      if (a.keys.any(reserved.contains)) {
        final free = a.keys.difference(reserved);
        // All its numbers are the set-aside account's: it is that account.
        if (free.isEmpty) {
          for (final e in _setAsideAccounts) {
            if (e is Map &&
                e['id'] is String &&
                e['keys'] is List &&
                (e['keys'] as List).any(a.keys.contains)) {
              foldedInto[a.id] = e['id'] as String;
              break;
            }
          }
          continue;
        }
        a = a.copyWith(
          keys: free,
          linkedByHand: a.linkedByHand.intersection(free),
        );
      }
      // A same-class owner first: a wallet sharing one stray key mustn't
      // stop a bank from folding into the device's own bank.
      final sameClass = _accounts.indexWhere(
        (e) => e.isWallet == a.isWallet && e.keys.any(a.keys.contains),
      );
      final ownerIdx = sameClass != -1
          ? sameClass
          : _accounts.indexWhere((e) => e.keys.any(a.keys.contains));
      // Never fold across the wallet line (see mergeAccounts): the import
      // comes in as its own account, less the keys the device already owns.
      if (ownerIdx != -1 && _accounts[ownerIdx].isWallet != a.isWallet) {
        final kept = {
          for (final k in a.keys)
            if (_keyIndex[k] == null) k,
        };
        newAccounts.add(
          a.copyWith(
            keys: kept,
            linkedByHand: a.linkedByHand.intersection(kept),
          ),
        );
        continue;
      }
      if (ownerIdx != -1) foldedInto[a.id] = _accounts[ownerIdx].id;
      if (ownerIdx == -1) {
        newAccounts.add(a);
      } else {
        // Only keys no other device account owns: one key, one owner, or
        // a row could cross the wallet line on the next index rebuild.
        final owner = _accounts[ownerIdx];
        final adding = {
          for (final k in a.keys)
            if (_keyIndex[k] == null || _keyIndex[k] == owner.id) k,
        };
        // Only keys new to the owner: a number the device already holds
        // keeps the device's own record of how it was linked.
        final handAdded = a.linkedByHand
            .intersection(adding)
            .difference(owner.keys);
        if (!owner.keys.containsAll(adding)) {
          _accounts[ownerIdx] = owner.copyWith(
            keys: {...owner.keys, ...adding},
            linkedByHand: {...owner.linkedByHand, ...handAdded},
          );
          accountKeysFolded = true;
        }
        if (foldPlans(ownerIdx, a)) accountKeysFolded = true;
      }
    }
    // The last account set aside came back whole from the file.
    if (setAsideReplaced.isNotEmpty && _setAsideAccounts.isEmpty) {
      _loadWarnings.remove('some accounts');
    }
    // Merge categories by id — existing definitions win, like tx/accounts.
    final catIds = customCategories.map((c) => c.id).toSet();
    final newCategories = [
      ...?categories?.where((c) => !catIds.contains(c.id)),
    ];
    // Merge groups/budgets by id (existing wins); assignments only fill
    // categories the device hasn't assigned itself.
    final groupIds = _groups.map((g) => g.id).toSet();
    final newGroups = [
      ...?importedGroups?.where((g) => !groupIds.contains(g.id)),
    ];
    final budgetIds = _budgets.map((b) => b.id).toSet();
    final newBudgets = [
      ...?importedBudgets?.where((b) => !budgetIds.contains(b.id)),
    ];
    // Aliases merge per identity, existing wins.
    final newAliases = <String, String>{
      if (importedAliases != null)
        for (final e in importedAliases.entries)
          if (!_merchantAliases.containsKey(e.key)) e.key: e.value,
    };
    // Tag colours and subscription marks merge per key, existing wins.
    final newTagColors = <String, int>{
      if (importedTagColors != null)
        for (final e in importedTagColors.entries)
          if (!_tagColors.containsKey(e.key)) e.key: e.value,
    };
    // Saved tags merge as a union by key, the device's spelling first.
    final savedKeys = {for (final t in _savedTags) tagKey(t)};
    final newTagNames = [
      if (importedTagNames != null)
        for (final t in importedTagNames)
          if (!savedKeys.contains(tagKey(t))) t,
    ];
    // Saved filters merge by id, existing wins. One on an imported account
    // that folded into a device account lists that account, as reminders
    // follow it below.
    final savedFilterIds = {for (final f in _savedFilters) f.id};
    final newSavedFilters = [
      for (final f in importedSavedFilters ?? const <SavedFilter>[])
        if (!savedFilterIds.contains(f.id))
          foldedInto.containsKey(f.accountId)
              ? f.copyWith(accountId: foldedInto[f.accountId])
              : f,
    ];
    // Favourites merge the same way, up to [kMaxFavourites] in all. One the
    // device has under another id is skipped, and a different one whose
    // name is taken gets a number after it.
    final newFavourites = <Favourite>[];
    for (var f in importedFavourites ?? const <Favourite>[]) {
      final have = [..._favourites, ...newFavourites];
      if (have.length >= kMaxFavourites) break;
      if (foldedInto.containsKey(f.accountId)) {
        f = f.copyWith(accountId: foldedInto[f.accountId]);
      }
      if (have.any((o) => o.id == f.id || o.sameAs(f))) continue;
      final taken = {for (final o in have) o.name.toLowerCase()};
      var name = f.name;
      for (var n = 2; taken.contains(name.toLowerCase()); n++) {
        name = '${f.name} $n';
      }
      newFavourites.add(f.copyWith(name: name));
    }
    final newPins = <String, SubscriptionCycle>{
      if (importedPins != null)
        for (final e in importedPins.entries)
          if (!_subscriptionPins.containsKey(e.key)) e.key: e.value,
    };
    // The later date per payment: either side may have marked it.
    final newPatternPaid = <String, String>{
      if (importedPatternPaid != null)
        for (final e in importedPatternPaid.entries)
          if ((_patternPaid[e.key] ?? '').compareTo(e.value) < 0)
            e.key: e.value,
    };
    final reminderIds = _reminders.map((r) => r.id).toSet();
    final newReminders = [
      for (final r in importedReminders ?? const <Reminder>[])
        if (!reminderIds.contains(r.id))
          foldedInto.containsKey(r.accountId)
              ? r.copyWith(accountId: foldedInto[r.accountId])
              : r,
    ];
    // A reminder on both sides keeps the device's copy, but the later paid
    // month: the backup may carry Add it for me rows this device never
    // added, and the older mark would add those months again.
    var remindersAdvanced = false;
    for (final r in importedReminders ?? const <Reminder>[]) {
      final paid = r.lastPaidMonth;
      if (paid == null) continue;
      final i = _reminders.indexWhere((x) => x.id == r.id);
      if (i == -1) continue;
      final was = _reminders[i].lastPaidMonth;
      if (was != null && paid.compareTo(was) <= 0) continue;
      _reminders[i] = _reminders[i].copyWith(lastPaidMonth: paid);
      remindersAdvanced = true;
    }
    // Rules merge by id, existing wins. Order is match priority: imported
    // user rules slot in at the END of the device's user segment (device
    // rules keep top priority) while imported built-in-id rules append at
    // the very end, mirroring where seeding would put them.
    final ruleIds = _rules.map((r) => r.id).toSet();
    final newRules = [...?importedRules?.where((r) => !ruleIds.contains(r.id))];
    final importRuleIds = _importRules.map((r) => r.id).toSet();
    // A sender code this phone already chose for keeps its choice, as an
    // existing entry wins everywhere in a merge: both kept, the bank one
    // would win over "Not a bank".
    bool isSender(ImportRule r) =>
        r.kind == ImportRuleKind.bankSender ||
        r.kind == ImportRuleKind.notBankSender;
    final chosenCodes = {
      for (final r in _importRules)
        if (isSender(r)) r.pattern.toUpperCase(),
    };
    final newImportRules = [
      ...?importedImportRules?.where(
        (r) =>
            !importRuleIds.contains(r.id) &&
            !(isSender(r) && !chosenCodes.add(r.pattern.toUpperCase())),
      ),
    ];
    // Overrides merge per built-in id — an existing device edit wins.
    final newOverrides = <String, TxCategory>{
      if (importedOverrides != null)
        for (final e in importedOverrides.entries)
          if (!isBuiltinOverridden(e.key)) e.key: e.value,
    };
    // Not Paid for Others' direction and transfer flag, while a row here
    // would lose the person it was lent to by them or change direction: only
    // its look is taken.
    final fileLent = importedOverrides?[kPaidForOthersCategoryId];
    if (newOverrides[kPaidForOthersCategoryId] case final look?
        when _transactions.any(
          (t) =>
              t.categoryId == kPaidForOthersCategoryId &&
              (t.isLent || t.type != look.type),
        )) {
      final here = categoryById(kPaidForOthersCategoryId);
      newOverrides[kPaidForOthersCategoryId] = TxCategory(
        id: look.id,
        label: look.label,
        type: here.type,
        icon: look.icon,
        color: look.color,
        isTransfer: here.isTransfer,
      );
    }
    // The file's own rows in it that this phone's would turn around, or
    // whose split it would drop where the file counts them as spending, go
    // to Other of their own direction; to Transfer in or out where the file
    // counts them as neither, except money lent, which Other keeps the
    // person of at no spending.
    String elsewhere(Tx t) {
      final out = t.type == TxType.expense;
      final id = out ? kTransferOutCategoryId : kTransferInCategoryId;
      final move = newOverrides[id] ?? categoryById(id);
      return (fileLent?.isTransfer ?? true) &&
              !t.isLent &&
              move.isTransfer &&
              move.type == t.type
          ? id
          : (out ? 'other_expense' : 'other_income');
    }

    final lent =
        newOverrides[kPaidForOthersCategoryId] ??
        categoryById(kPaidForOthersCategoryId);
    final splitsGo = lent.isTransfer && fileLent?.isTransfer == false;
    for (final (i, t) in newTxs.indexed) {
      if (t.categoryId == lent.id &&
          (t.type != lent.type || (splitsGo && t.isSplit))) {
        newTxs[i] = t.copyWith(categoryId: elsewhere(t));
      }
    }
    var assignmentsChanged = false;
    _transactions.addAll(newTxs);
    final emiChargesMoved = _moveOldEmiCharges();
    // A debit card drawing from an imported bank that folded into a device
    // account draws from that account, as reminders follow it above.
    _accounts.addAll([
      for (final a in newAccounts)
        foldedInto.containsKey(a.linkedAccountId)
            ? a.copyWith(linkedAccountId: foldedInto[a.linkedAccountId])
            : a,
    ]);
    if (newCategories.isNotEmpty) {
      setCustomCategories([...customCategories, ...newCategories]);
    }
    if (newOverrides.isNotEmpty) {
      // An incoming override can flip a built-in's direction (device had no
      // edit of its own for that id — device wins otherwise). Existing
      // LOCAL rows of that category must be re-typed, or they'd disagree
      // with the new definition; sanitizeTail below only covers the
      // appended rows.
      for (final e in newOverrides.entries) {
        if (categoryById(e.key).type != e.value.type) {
          _retypeRows(e.key, e.value.type);
        }
      }
      setBuiltinOverrides({...builtinOverrides, ...newOverrides});
      // And a flipped direction or transfer flag clears their splits, as a
      // local category edit does.
      for (final id in newOverrides.keys) {
        _sanitizeSplitsIn(id);
      }
    }
    _groups.addAll(newGroups);
    importedAssignments?.forEach((catId, gid) {
      if (_groupAssignments.containsKey(catId)) return;
      _groupAssignments[catId] = gid;
      assignmentsChanged = true;
    });
    if (newGroups.isNotEmpty || assignmentsChanged) sanitizeAssignments();
    _budgets.addAll(newBudgets);
    _merchantAliases.addAll(newAliases);
    _tagColors.addAll(newTagColors);
    _savedTags.addAll(newTagNames);
    _savedFilters.addAll(newSavedFilters);
    _favourites.addAll(newFavourites);
    _subscriptionPins.addAll(newPins);
    _patternPaid.addAll(newPatternPaid);
    _reminders.addAll(newReminders);
    if (newRules.isNotEmpty) {
      final firstBuiltin = _rules.indexWhere((r) => r.isBuiltIn);
      final userEnd = firstBuiltin == -1 ? _rules.length : firstBuiltin;
      _rules.insertAll(userEnd, newRules.where((r) => !r.isBuiltIn));
      _rules.addAll(newRules.where((r) => r.isBuiltIn));
    }
    _importRules.addAll(newImportRules);
    final groupsChanged = newGroups.isNotEmpty || assignmentsChanged;
    if (newTxs.isNotEmpty ||
        emiChargesMoved ||
        newAccounts.isNotEmpty ||
        accountKeysFolded ||
        setAsideAdded ||
        newCategories.isNotEmpty ||
        newOverrides.isNotEmpty ||
        groupsChanged ||
        newBudgets.isNotEmpty ||
        newAliases.isNotEmpty ||
        newTagColors.isNotEmpty ||
        newTagNames.isNotEmpty ||
        newSavedFilters.isNotEmpty ||
        newFavourites.isNotEmpty ||
        newPins.isNotEmpty ||
        newPatternPaid.isNotEmpty ||
        newReminders.isNotEmpty ||
        remindersAdvanced ||
        newRules.isNotEmpty ||
        newImportRules.isNotEmpty) {
      // Merged categories are registered above, so the invariant check sees
      // the final registry; only the appended rows are sanitized.
      sanitizeTail(newTxs.length);
      _clearOrphanPairs();
      _sanitizeReminders();
      _sanitizeAccountLinks();
      _rebuildKeyIndex();
      _acctKindHints = kindHints;
      _ensureAccountsForTransactions();
      _acctKindHints = const {};
      notifyListeners();
      await _persist(
        tx: true,
        accounts: true,
        categories: newCategories.isNotEmpty,
        overrides: newOverrides.isNotEmpty,
        groups: groupsChanged,
        budgets: newBudgets.isNotEmpty,
        aliases: newAliases.isNotEmpty,
        reminders: newReminders.isNotEmpty || remindersAdvanced,
        rules: newRules.isNotEmpty,
        importRules: newImportRules.isNotEmpty,
        marks:
            newTagColors.isNotEmpty ||
            newTagNames.isNotEmpty ||
            newSavedFilters.isNotEmpty ||
            newFavourites.isNotEmpty ||
            newPins.isNotEmpty ||
            newPatternPaid.isNotEmpty,
      );
    }
    // Alerts discarded on either side stay discarded.
    final newDiscards = [
      for (final k in importedDiscarded ?? const <String>[])
        if (!_discardedImports.contains(k)) k,
    ];
    if (newDiscards.isNotEmpty) {
      _discardedImports.addAll(newDiscards);
      _capDiscarded();
      await _persist(discards: true);
    }
    return newTxs.length;
  }

  /// Confirms all pending imports EXCEPT suspected spam — those must be
  /// reviewed one at a time. Returns the rows as they were before (still
  /// `pending: true`), empty when none waited; the caller offers Undo
  /// through [restoreEditedTransactions], which puts them back in review.
  Future<List<Tx>> confirmAllPending() async {
    final before = <Tx>[];
    final confirmed = <Tx>[];
    for (var i = 0; i < _transactions.length; i++) {
      if (_transactions[i].pending && !_transactions[i].suspectedSpam) {
        before.add(_transactions[i]);
        _transactions[i] = _confirmed(_transactions[i]);
        confirmed.add(_transactions[i]);
      }
    }
    if (before.isEmpty) return before;
    final reminders = _markRemindersPaidBy(confirmed);
    final cards = _markCardCyclesPaid();
    notifyListeners();
    await _persist(tx: true, reminders: reminders, accounts: cards);
    return before;
  }

  /// The reject counterpart of [confirmAllPending]: removes every pending
  /// import EXCEPT suspected spam and returns the removed rows (still
  /// `pending: true`). Both return rows for Undo: here the caller restores
  /// them via [restoreTransactions], and they rejoin the review sheet.
  Future<List<Tx>> discardAllPending() async {
    final removed = [
      for (final t in _transactions)
        if (t.pending && !t.suspectedSpam) t,
    ];
    if (removed.isEmpty) return removed;
    _takeOut({for (final t in removed) t.id});
    final reminders = _unmarkRemindersPaidBy(removed.map((t) => t.id));
    final discards = _rememberDiscarded(removed);
    final accounts = _dropManualKeys(removed);
    notifyListeners();
    await _persist(
      tx: true,
      reminders: reminders,
      discards: discards,
      accounts: accounts,
    );
    return removed;
  }
}
