import 'package:intl/intl.dart' hide TextDirection;

import '../models/default_rules.dart';
import '../models/transaction.dart';

/// A financial transaction extracted from a bank/UPI alert SMS.
class ParsedTxn {
  final TxType type;
  final double amount;
  final String merchant;
  final DateTime date;
  final String? ref;
  final String categoryId;

  /// SMS sender id the alert came from (bank DLT code or phone number).
  final String sender;

  /// Full original SMS text, stored in the transaction note for reference.
  final String rawBody;

  /// The message parsed as a transaction but carries promotional/informational
  /// signals — it must be reviewed individually, never bulk-confirmed.
  final bool spamSuspect;

  /// Account-match key `"<bankCode>:<last4>"` derived from the alert, or null
  /// when no account/card fragment was found.
  final String? acctKey;

  /// The `Avl Bal` (bank) or `Avl Lmt` (card) figure the alert reported, or
  /// null when absent.
  final double? balanceAfter;

  /// Whether the account fragment named a card (vs a bank account).
  final bool isCard;

  /// Whether the account fragment named a debit card ("Debit Card XX5678"):
  /// a new key then makes a Debit card account.
  final bool isDebitCard;

  /// When the alert reached the phone: the inbox's or the notification's own
  /// time, as handed to [SmsTxnParser.parse]. The import recognises a
  /// message again by it, whatever [date] the parser works out from the
  /// text. Null on a transaction built some other way.
  final DateTime? arrivedAt;

  /// [date] as v2.3.3 and earlier worked it out
  /// ([SmsTxnParser.resolveDateTimeV233]). Rows those versions stored carry
  /// that date and no arrival time, so a rescan finds them by it. Null where
  /// [date] stands in for it.
  final DateTime? legacyDate;

  const ParsedTxn({
    required this.type,
    required this.amount,
    required this.merchant,
    required this.date,
    required this.ref,
    required this.categoryId,
    this.sender = '',
    this.rawBody = '',
    this.spamSuspect = false,
    this.acctKey,
    this.balanceAfter,
    this.isCard = false,
    this.isDebitCard = false,
    this.arrivedAt,
    this.legacyDate,
  });
}

/// Rule-based parser for Indian bank / UPI transaction alerts.
///
/// Pure string logic — no platform dependencies — so it is fully unit-testable.
/// Formats vary per bank but share vocabulary, so extraction is per-field
/// (amount, direction, merchant, date, ref) rather than one regex per bank.
class SmsTxnParser {
  /// Bank / payment-app codes that appear in DLT sender ids like
  /// `VM-HDFCBK-S` or `AD-SBIUPI`. Data, not code: extend freely.
  static const Set<String> _bankCodes = {
    'HDFC',
    'ICICI',
    'SBI',
    'SBIUPI',
    'SBIINB',
    'AXIS',
    'AXISBK',
    'KOTAK',
    'IDFC',
    'IDFCFB',
    'YESBNK',
    'INDUS',
    'INDBNK', // Indian Bank
    'IDBI',
    'CENTBK', // Central Bank of India
    'MAHABK', // Bank of Maharashtra
    'PNB',
    'BOB',
    'BOI',
    'CANBNK',
    'UNION',
    'UCO',
    'IOB',
    'FEDBNK',
    'RBL',
    'AUBANK',
    'DBS',
    'HSBC',
    'CITI',
    'SCB',
    'PAYTM',
    'PHONPE',
    'GPAY',
    'AMAZONP',
    'MOBIKW',
    'FREECH',
    'BHIMPAY',
    'SLICEIT',
    'AMEX', // American Express, "AMEXIN"
    'AIRBNK', // Airtel Payments Bank
    'SIBSMS', // South Indian Bank, not Indian Bank
    'TMBANK', // Tamilnad Mercantile Bank
    'ONECRD',
  };

  static final RegExp _senderShape = RegExp(
    r'^[A-Z]{2}-?([A-Z0-9]{3,9})(-[A-Z])?$',
    caseSensitive: false,
  );

  // Group 1: a currency-prefixed figure, including UCO's "Rs..50" (50 paise)
  // and Union's "Rs:354.00". Group 2: SBI's unprefixed "debited by 150.0",
  // which needs decimals so a date ("credited by 05-07-2026") never reads as
  // an amount. Read through [_amountText].
  // The paise form must end there: "INR.5000.00" is not ₹0.50.
  // "Rs" and "INR" must not follow a letter: in "2 burgers 1 coke" the
  // "rs 1" inside "burgers" read as the amount. A digit run longer than any
  // real figure never matches, so it is not read as a cut-off number, and
  // one of 309 digits or more would parse to Infinity.
  static final RegExp _amountRe = RegExp(
    r'(?:(?<![a-z])(?:rs|inr)[.:]?|₹)\s*'
    r'(\.\d{1,2}(?!\.?\d)|\d[\d,]{0,24}(?![\d,])(?:\.\d{1,2})?)'
    r'|(?<=\b(?:debited|credited)\s+by\s+)(\d[\d,]{0,24}\.\d{1,2})\b',
    caseSensitive: false,
  );

  /// The largest amount or balance the parser reads, in rupees. A bigger
  /// figure is a misread or a broken message, and every figure up to this
  /// one still converts to whole paise exactly.
  static const double maxAmount = 1e12;

  /// The amount [m] states, or null when it is not a positive finite figure
  /// up to [maxAmount].
  static double? _readAmount(RegExpMatch m) {
    final v = double.tryParse(_amountText(m).replaceAll(',', ''));
    if (v == null || !v.isFinite || v <= 0 || v > maxAmount) return null;
    return v;
  }

  /// Patterns read at most this many characters of a body. A real alert
  /// states its amount, account and verbs well inside it, and the cap keeps
  /// the cost of a very long message bounded.
  static const int _maxMatchLength = 2000;

  /// A whitespace run longer than this is collapsed before patterns run.
  /// Shorter runs are left alone, so a normal alert reaches the patterns
  /// unchanged.
  static final RegExp _longSpaceRunRe = RegExp(r'\s{33,}');

  /// The text the patterns read for [body]: each long whitespace run
  /// collapsed to one newline (when it held one) or one space, then cut to
  /// [_maxMatchLength]. Only for matching: the stored text, and the
  /// duplicate keys built from it, keep the body as it arrived.
  static String _forMatching(String body) {
    var s = body.replaceAllMapped(
      _longSpaceRunRe,
      (m) => m[0]!.contains('\n') ? '\n' : ' ',
    );
    if (s.length > _maxMatchLength) s = s.substring(0, _maxMatchLength);
    return s;
  }

  static String _amountText(RegExpMatch m) => m.group(1) ?? m.group(2)!;

  // Trailing bare `upi` alternative covers Indian Bank's "UPI:418257360914".
  // The digit lookahead keeps words out: "UPI Mandate" used to store the
  // ref "Mandate". RRN, UTR and IMPS carry the bank reference on NEFT/IMPS
  // alerts ("IMPS/412345678901", "Ref ID: …", "reference number …"). A
  // UPI ID ("UPI ID shop123@ybl") is the payee, never the ref: one taken as
  // a ref would drop every later payment to it as a duplicate.
  static final RegExp _refRe = RegExp(
    r'(?:upi\s*ref(?:erence)?|ref(?:erence)?|rrn|utr|txn\s*id|transaction\s*id|imps|upi)'
    r'(?:\s*(?:no|id|num(?:ber)?)\.?)?\s*[.:#/ ]\s*(?=[A-Za-z]*\d)(?![\w.\-]*@)'
    r'([A-Za-z0-9]{6,25})',
    caseSensitive: false,
  );

  // The name starts with a non-space character, so only `\s+` can take the
  // spaces after the keyword. When the name could start with a space too,
  // a long run of spaces took seconds to reject.
  static final RegExp _merchantRe = RegExp(
    r"\b(?:at|to|from|towards|info:?|vpa)\s+"
    r"([A-Za-z0-9@._'&*\-][A-Za-z0-9@._'&*\- ]{1,49}?)"
    r"(?=\s+(?:on|via|ref|upi|avl|bal|a/c|ac|dt)\b|[.,;\n]|$)",
    caseSensitive: false,
  );

  // Account/card fragment: "a/c XX1234", "A/C X5678", "account no. 1234",
  // "Card xxxx1234", "Credit Card XX7031", "Credit Card Account 4xxx7031",
  // "Credit Card ending with 1234". Captures the trailing 3-4 digits; group 1
  // is the "card" keyword when present (bank vs card hint).
  //
  // Two shapes needed widening for credit-card *payment* confirmations:
  //   * ICICI writes "Credit Card Account 4xxx7031" — the keyword is followed
  //     by another noun, and the mask is digit-prefixed rather than "XX"-led.
  //     The optional noun is consumed inside the same match so group 1 still
  //     reports card-ness (falling through to the bare `account` alternative
  //     would create a *bank* account for a card).
  //   * HDFC writes "ENDING WITH 1234".
  // A digit prefix is only accepted when mask characters follow it, so a bare
  // long account number can never be sliced mid-way.
  //
  // Widened after checking published alerts from many banks:
  //   * ICICI writes "Acc XX246"; BOI "A/cXX5468" and SBI "A/cX0398" put the
  //     mask straight after the keyword; Bank of Baroda writes "BOBCARD".
  //   * Masks can end in more digits than the last four (PNB
  //     "XXXXXXXX00341234", Axis "XX589034", IndusInd "201***123456") or mix
  //     mask characters (Federal "XX**3456"): the last 3-4 digits are taken.
  static final RegExp _acctKeyRe = RegExp(
    r'\b(?:(credit\s+card|debit\s+card|(?:bob)?card)|a\/?c|acct|acc|account)(?:\b|(?=x))'
    r'(?:\s+(?:account|acct|a\/?c|no\.?|number))?'
    r'(?:\s*(?:no\.?|number|ending(?:\s+(?:in|with))?))?'
    r'[\s:.#-]*(?:(?:\d{1,6}\s*)?[x*]+\s*\d*?|ending\s*)?(\d{3,4})\b(?![x*])',
    caseSensitive: false,
  );

  /// The other party's account in an inward credit ("Sender A/c XXXX9108"):
  /// never the user's.
  static final RegExp _otherPartyRe = RegExp(
    r'\b(?:sender|remitter|beneficiary)\s*$',
    caseSensitive: false,
  );

  /// Masks with no account keyword: Kotak's "Sent Rs.51.00 from XXXXXX9722",
  /// "credited in XXXX1234". "from XXXX…" only counts beside a debit (in a
  /// credit it is the remitter), "credited to XXXX…" only when nothing was
  /// debited (beside a debit it is the transfer's beneficiary).
  static final RegExp _bareMaskInRe = RegExp(
    r'\bin\s+[x*]{3,}(\d{3,4})\b',
    caseSensitive: false,
  );
  static final RegExp _bareMaskFromRe = RegExp(
    r'\bfrom\s+[x*]{3,}(\d{3,4})\b',
    caseSensitive: false,
  );
  static final RegExp _bareMaskToRe = RegExp(
    r'\bcredited\s+to\s+[x*]{3,}(\d{3,4})\b',
    caseSensitive: false,
  );

  // Post-transaction figure: "Avl Bal Rs.X", "Available Balance INR X",
  // "Avl Lmt INR X", "Avl Limit: X", "AVAILABLE LIMIT IS RS. X". Group 1 is
  // the amount. The optional `is`/`of` matters: HDFC's card-payment
  // confirmation is the one that states the *post-payment* limit, and without
  // it the figure was dropped.
  //
  // Also PNB's "Aval Bal", ICICI's "Avb Bal", Canara's "Total Avail. Bal",
  // Indian Bank's "Avl Bal- Rs.", BOB's "Available credit limit is". A
  // trailing "CR"/"DR" belongs to the figure, so it is never read as a
  // credit or debit verb.
  //
  // Each optional word carries its own trailing spaces, so one run of
  // spaces can be taken by one loop only. With a bare `\s*` between every
  // optional word, a run of a few hundred spaces took seconds to reject.
  // The figure's digit run is bounded as in [_amountRe].
  static final RegExp _balanceAfterRe = RegExp(
    r'(?:avl|avail|available(?:\s+credit)?|avbl|avb|aval|avlbl|a\/v)\.?\s*(?:bal(?:ance)?|lmt|limit|lim)\.?'
    r'\s*(?:(?:is|of)\s*)?(?:[:.\-]\s*)?(?:(?:rs[.:]?|inr[.:]?|₹)\s*)?'
    r'([\d,]{1,25}(?![\d,])(?:\.\d{1,2})?)'
    r'(?:\s*(?:cr|dr)\b\.?)?',
    caseSensitive: false,
  );

  // Only when no "Avl" figure exists: the unprefixed "Bal INR", "Bal:Rs",
  // "Total Bal", "New Bal", "Current Bal" (Canara, AU, Federal, IDFC, BOB,
  // IndusInd). A "bal" after a word naming some other figure (a minimum,
  // an outstanding loan, reward points) is not the account's balance.
  // Spaces are split between loops as in [_balanceAfterRe].
  static final RegExp _bareBalanceRe = RegExp(
    r'(?<![a-z])(?<!(?:minimum|min|average|avg|sufficient|maintain|monthly'
    r'|outstanding|o\/s|loan|principal|points?|rewards?|due|emi)\.?\s+)'
    r'bal(?:ance)?\.?\s*(?:(?:is|of)\s*)?(?:[:.\-]\s*)?'
    r'(?:(?:rs[.:]?|inr[.:]?|₹)\s*)?'
    r'([\d,]{1,25}(?![\d,])(?:\.\d{1,2})?)(?:\s*(?:cr|dr)\b\.?)?',
    caseSensitive: false,
  );

  /// Spans of every stated balance or limit figure, prefixed or bare.
  static List<(int, int)> _balanceSpans(String body) => [
    for (final m in _balanceAfterRe.allMatches(body)) (m.start, m.end),
    for (final m in _bareBalanceRe.allMatches(body)) (m.start, m.end),
  ];

  /// Put before a debit or credit verb: after "be", "not" or "if" the verb
  /// is a promise, a failure or a condition ("will be debited", "has not
  /// been credited", "if debited"), also with "auto" between ("will be
  /// auto-debited"). "Has been debited" still counts. A message needs at
  /// least one verb for money that has moved.
  static const String _notDoneGuard =
      r'(?<!\b(?:be|not|not\s+been|if)\s+(?:auto[\s-]?)?)';

  // Verbs are matched on word boundaries: a bare `credit` would also match
  // "Credit Card" and turn card promos into six-figure incomes. The
  // boundaries are letters only, so Federal's "Rs.1100credited" still reads.
  static final RegExp _expenseVerbRe = RegExp(
    // "used" covers Yes Bank / many debit-card alerts: "has been used for Rs X"
    // "charged" covers card-swipe confirmations: "Rs X charged to your card"
    // "Dr." (Canara, AU, BOB) only before an amount or from/to, never
    // "Dr. Sharma"; "Txn Rs.X" is HDFC's card UPI alert; "w/d" SBI's ATM.
    '(?<![a-z])$_notDoneGuard'
    r'(debited|spent|sent|paid|withdrawn|purchase|deducted|charged|used'
    r'|w\/d|transferred(?=\s+from\b)|txn(?=\s+(?:rs|inr|₹))|done(?=\s+at\b)'
    r'|dr\.?(?=\s*(?:inr|rs|₹|from\b|to\b)))(?![a-z])',
    caseSensitive: false,
  );

  /// "ATM" as a word not next to pos and not followed by pin, card, cum or
  /// debit card (a footer's "Never share your ATM PIN", "Block your
  /// ATM/Debit card", an "ATM cum debit card", a purchase's "POS/ATM
  /// txn"), or "cash withdrawal" / "cash wdl".
  static final RegExp _atmRe = RegExp(
    r'(?<![a-z])(?<!pos[\s/-])atm(?![a-z])'
    r'(?![\s/-]*(?:pin|card|cum|debit[\s/-]*card|pos))'
    r'|cash\s*(?:withdrawal|wdl)',
    caseSensitive: false,
  );

  /// A bank charge ("ATM txn charges", "ATM WDL CHGS", "annual fee"): such an
  /// alert names the ATM but the money went to the bank, not into Cash.
  static final RegExp _bankChargeRe = RegExp(
    r'(?<![a-z])(?:charges?|chgs?|chrgs?|fees?|surcharge)(?![a-z])',
    caseSensitive: false,
  );

  /// Whether [body] reads as an ATM cash withdrawal. Used only to ask about
  /// or move a withdrawal to Cash ([FinanceProvider.isAtmCandidate]), never
  /// to parse: the row's amount, type and account come from the usual rules.
  /// An alert that names a charge or fee never counts, so a missed
  /// withdrawal stays an ordinary expense rather than a fee landing in Cash.
  static bool looksLikeAtmWithdrawal(String body) =>
      _atmRe.hasMatch(body) && !_bankChargeRe.hasMatch(body);

  static final RegExp _incomeVerbRe = RegExp(
    // "Cr." only before an amount or "to <account>", never "Rs 1 Cr to
    // spend" or a balance's trailing "CR."; "Transaction Reversed!" is
    // HDFC's card refund.
    // "will be reversed if unauthorised" is a promise, not money back.
    '(?<![a-z])$_notDoneGuard'
    r'(credited|received|deposited|refunded|refund|(?<!be\s)reversed'
    r'|cr\.?(?=\s*(?:inr|rs|₹|to\s+(?:your\s+)?(?:a\/?c|acct|account)\b)))'
    r'(?![a-z])',
    caseSensitive: false,
  );

  /// Federal's "`<payee>` has received Rs X from your A/c": the payee's
  /// receipt, so the user's expense.
  static final RegExp _payeeReceivedRe = RegExp(
    r'\bhas\s+received\b.{0,40}?\bfrom\s+your\s+(?:a\/?c|account)',
    caseSensitive: false,
  );

  /// Kotak's "Cashback of Rs.50 has been sent to your … A/c": money in.
  /// The account noun matters: "details sent to your registered email" is
  /// a debit's footer.
  static final RegExp _sentToYouRe = RegExp(
    r'\bsent\s+to\s+your\s+(?:\w+\s+){0,3}?(?:a\/?c|account|card|wallet)\b',
    caseSensitive: false,
  );

  /// Credit-card bill payments are money moving between the user's own
  /// accounts, recorded as two ordinary transactions that net out: the
  /// bank-side debit imports as a `card_bill` expense on the bank account,
  /// and the issuer-side confirmation ("payment received on your credit
  /// card") as a `card_payment` income on the card account. This pattern
  /// only picks the category; direction still comes from the verbs. Card
  /// *spends* ("spent on ... credit card") don't match it.
  static final RegExp _cardBillPaymentRe = RegExp(
    r'received\s+(?:on|towards|for)\s+your\s+.{0,40}\b(?:bob)?card\b'
    r'|payment\s+.{0,60}?\breceived\b.{0,60}?\bcredit\s+card'
    r'|towards\s+(?:your\s+)?.{0,30}\bcredit\s+card\s+(?:bill|payment|xx)'
    r'|thank\s+you\s+for\s+your\s+payment'
    r'|we\s+have\s+received\s+your\s+payment',
    caseSensitive: false,
  );

  /// Bank codes the parser can produce in account keys — the choices offered
  /// when manually linking an account/card number in the Accounts UI.
  static List<String> get knownBankCodes =>
      {..._bankCodes, ..._userBankCodes}.toList()..sort();

  /// DLT codes the user chose to import from ("Import from TMBANK"), and
  /// codes marked "Not a bank", which are never suggested again. Both match
  /// a sender's code whole, never by part. Set by FinanceProvider from its
  /// import rules in every isolate that loads it, so the import, Test a
  /// message and account keys read one list.
  static Set<String> _userBankCodes = const {};
  static Set<String> _notBankCodes = const {};

  static void setUserSenders({
    required Iterable<String> banks,
    required Iterable<String> notBanks,
  }) {
    _userBankCodes = {for (final c in banks) c.trim().toUpperCase()};
    _notBankCodes = {for (final c in notBanks) c.trim().toUpperCase()};
  }

  /// Whether the user already chose for [code]: import from it, or not a
  /// bank.
  static bool isChosenSender(String code) {
    final c = code.trim().toUpperCase();
    return _userBankCodes.contains(c) || _notBankCodes.contains(c);
  }

  /// The code inside a DLT sender id ("AD-TMBANK-S" → "TMBANK"), or null
  /// for a sender of another shape.
  static String? dltCodeOf(String sender) =>
      _senderShape.firstMatch(sender.trim())?.group(1)!.toUpperCase();

  /// Timestamp rendering for the "Test a message" diagnosis only.
  static final DateFormat _explainFormat = DateFormat('d MMM yyyy, h:mm a');

  /// Stage 1 filter: does the sender id look like a bank/payment-app DLT id?
  static bool senderLooksFinancial(String sender) {
    final code = dltCodeOf(sender);
    if (code == null) return false;
    return _userBankCodes.contains(code) ||
        _bankCodes.any((b) => code.contains(b) || b.contains(code));
  }

  /// Notification-captured (RCS) senders are brand names like "Yes Bank",
  /// not DLT codes — matched by name instead of shape. Only consulted for
  /// notification captures, never for raw inbox SMS.
  ///
  /// Kept permissive: false positives just fail the body check; false negatives
  /// silently drop real transactions. Added acronym-only senders (SBI, PNB,
  /// IDBI, YES) for RCS senders that omit the word "Bank".
  // No bare `yes` / `bob` / `union`: those are common personal names and
  // words, and a contact named "Bob" texting "I paid Rs.500" imported as a
  // phantom expense. The two-token bank forms ("Yes Bank", "Bank of
  // Baroda", "Union Bank") all match via the `bank` alternative.
  static final RegExp _brandSenderRe = RegExp(
    r'bank|hdfc|icici|axis|kotak|paytm|phonepe|google pay|gpay|cred\b'
    r'|slice|idfc|indusind|rbl|citi|hsbc|canara|bhim|mobikwik|freecharge'
    r'|\bsbi\b|\bpnb\b|\bboi\b|\bidbi\b|\baubank\b'
    r'|\bfederal\b|\buco\b|\biob\b|\bscb\b|\bubs\b',
    caseSensitive: false,
  );

  static bool senderLooksBankBrand(String sender) =>
      _brandSenderRe.hasMatch(sender);

  /// Normalised bank code for an SMS sender, used to build account keys.
  /// From a DLT id (`VM-HDFCBK-S` → `HDFC`) the matching known bank code is
  /// returned; for a brand-name RCS sender ("Yes Bank") the first bank code
  /// whose name appears is used, else an upper-cased alphanumeric squash of
  /// the sender so distinct senders still get distinct keys.
  static String bankCodeOf(String sender) {
    final s = sender.trim();
    final m = _senderShape.firstMatch(s);
    if (m != null) {
      final code = m.group(1)!.toUpperCase();
      // Whole, so "VM-" and "AD-" copies of one sender key one account.
      if (_userBankCodes.contains(code)) return code;
      for (final b in _bankCodes) {
        if (code.contains(b) || b.contains(code)) return b;
      }
    }
    final upper = s.toUpperCase();
    for (final b in _bankCodes) {
      if (upper.contains(b)) return b;
    }
    // Yes Bank brand → YESBNK etc.: map common brand words to codes. Every
    // brand missing here silently mints a *separate* squash-coded account
    // ("Indian Bank" → INDIANBANK:7316) alongside the DLT-coded one
    // (INDBNK:7316), splitting one real account across two tiles.
    // INDUSIND must stay above INDIAN: first contains-match wins. So must
    // SOUTH INDIAN and OVERSEAS: "South Indian Bank" and "Indian Overseas
    // Bank" are other banks than Indian Bank. UNION and CENTRAL stay above
    // BANK OF INDIA, which their full names contain.
    const brandMap = {
      'YES': 'YESBNK',
      'HDFC': 'HDFC',
      'ICICI': 'ICICI',
      'AXIS': 'AXIS',
      'KOTAK': 'KOTAK',
      'SBI': 'SBI',
      'STATE BANK': 'SBI',
      'IDFC': 'IDFC',
      'INDUSIND': 'INDUS',
      'SOUTH INDIAN': 'SIBSMS',
      'OVERSEAS': 'IOB',
      'INDIAN': 'INDBNK',
      'IDBI': 'IDBI',
      'FEDERAL': 'FEDBNK',
      'CANARA': 'CANBNK',
      'UNION': 'UNION',
      'CENTRAL': 'CENTBK',
      'BANK OF INDIA': 'BOI',
      'PUNJAB NATIONAL': 'PNB',
      'AU SMALL': 'AUBANK',
      'BARODA': 'BOB',
      'MERCANTILE': 'TMBANK',
      'RBL': 'RBL',
      'CITI': 'CITI',
      'HSBC': 'HSBC',
      'PAYTM': 'PAYTM',
      'PHONEPE': 'PHONPE',
    };
    for (final e in brandMap.entries) {
      if (upper.contains(e.key)) return e.value;
    }
    final squash = upper.replaceAll(RegExp(r'[^A-Z0-9]'), '');
    // A bank the user added, by its display name: the code's letters in
    // order ("Tamilnad Mercantile Bank" holds T-M-B-A-N-K). Without it a
    // notification copy keys another bank than its inbox copy, the
    // duplicate check never pairs them, and both import.
    // Starting with the code's first letter, so a short code does not
    // claim another bank whose name merely holds its letters.
    if (m == null && senderLooksBankBrand(s)) {
      for (final c in _userBankCodes) {
        if (squash.startsWith(c[0]) && _inOrder(c, squash)) return c;
      }
    }
    return squash;
  }

  /// Whether every character of [code] appears in [text], in order.
  static bool _inOrder(String code, String text) {
    var i = 0;
    for (var j = 0; j < text.length && i < code.length; j++) {
      if (text.codeUnitAt(j) == code.codeUnitAt(i)) i++;
    }
    return i == code.length;
  }

  /// Whether [code] is one the user chose to import from as a bank.
  static bool isUserBankCode(String code) =>
      _userBankCodes.contains(code.trim().toUpperCase());

  /// Whether [sender] is a DLT sender id ("VM-HDFCBK"), as inbox SMS carry;
  /// a messaging app's notification carries a display name instead.
  static bool isDltSender(String sender) =>
      _senderShape.hasMatch(sender.trim());

  /// The bank behind [sender], for duplicate checks only: [bankCodeOf], but
  /// a display name ("State Bank of India", a notification's title) is read
  /// by its full bank name first, so it meets the same bank's DLT sender.
  /// Separate from [bankCodeOf], which also keys accounts and must not
  /// change under existing rows.
  static String dedupBankOf(String sender) {
    if (isDltSender(sender)) return bankCodeOf(sender);
    for (final (re, code) in _dedupOnlyNames) {
      if (re.hasMatch(sender)) return code;
    }
    return _bodyBankCode(sender) ?? bankCodeOf(sender);
  }

  /// Names [_bodyBankNames] lacks or would read as another bank ("Indian
  /// Overseas Bank" is not Indian Bank).
  static final List<(RegExp, String)> _dedupOnlyNames = [
    (RegExp(r'\bindian\s+overseas\b', caseSensitive: false), 'IOB'),
    (RegExp(r'\bbank\s+of\s+maharashtra\b', caseSensitive: false), 'MAHABK'),
    (RegExp(r'\bau\s+small\s+finance\b', caseSensitive: false), 'AUBANK'),
  ];

  /// Bank names as they appear in message text, mapped to the same codes
  /// [bankCodeOf] produces for senders. Order matters: "Union Bank of India"
  /// and "Central Bank of India" must match before the bare "Bank of India".
  static final List<(RegExp, String)> _bodyBankNames = [
    (RegExp(r'\bicici\b', caseSensitive: false), 'ICICI'),
    (RegExp(r'\bhdfc\b', caseSensitive: false), 'HDFC'),
    (RegExp(r'\bsbi\b|\bstate\s+bank\b', caseSensitive: false), 'SBI'),
    (RegExp(r'\baxis\b', caseSensitive: false), 'AXIS'),
    (RegExp(r'\bkotak\b', caseSensitive: false), 'KOTAK'),
    (RegExp(r'\byes\s+bank\b', caseSensitive: false), 'YESBNK'),
    // "South Indian Bank" is its own bank; the lookbehind keeps it from
    // reading as Indian Bank.
    (RegExp(r'\bsouth\s+indian\s+bank\b', caseSensitive: false), 'SIBSMS'),
    (RegExp(r'(?<!south\s)\bindian\s+bank\b', caseSensitive: false), 'INDBNK'),
    (RegExp(r'\bindusind\b', caseSensitive: false), 'INDUS'),
    (RegExp(r'\bidfc\b', caseSensitive: false), 'IDFC'),
    (RegExp(r'\bidbi\b', caseSensitive: false), 'IDBI'),
    (RegExp(r'\bpnb\b|\bpunjab\s+national\b', caseSensitive: false), 'PNB'),
    (RegExp(r'\bcanara\b', caseSensitive: false), 'CANBNK'),
    (RegExp(r'\bfederal\b', caseSensitive: false), 'FEDBNK'),
    (RegExp(r'\brbl\b', caseSensitive: false), 'RBL'),
    (RegExp(r'\bciti\b', caseSensitive: false), 'CITI'),
    (RegExp(r'\bhsbc\b', caseSensitive: false), 'HSBC'),
    (RegExp(r'\bunion\s+bank\b', caseSensitive: false), 'UNION'),
    (
      RegExp(r'\bcentral\s+bank\s+of\s+india\b', caseSensitive: false),
      'CENTBK',
    ),
    (RegExp(r'\bbank\s+of\s+baroda\b', caseSensitive: false), 'BOB'),
    (RegExp(r'\bbank\s+of\s+india\b', caseSensitive: false), 'BOI'),
  ];

  static String? _bodyBankCode(String text) {
    for (final (re, code) in _bodyBankNames) {
      if (re.hasMatch(text)) return code;
    }
    return null;
  }

  /// Extracts the account/card key and card hint from an alert body.
  /// Returns (key, isCard) or (null, false) when no usable fragment exists.
  ///
  /// A fragment introduced by ANOTHER bank's name is the other side of a
  /// transfer — "credited to ICICI Bank Account XXX246" inside an Indian Bank
  /// alert describes the beneficiary, not the sender's account. Keying it to
  /// the sending bank used to mint a chimera ("INDBNK:246"): an account that
  /// doesn't exist, wearing one bank's name and the other's digits. Such
  /// fragments are skipped; if the body names no fragment of the sender's
  /// own, the transaction simply gets no account key.
  static (String?, bool) accountKeyOf(String sender, String body) {
    final (key, isCard, _) = accountKeyAndKindOf(sender, body);
    return (key, isCard);
  }

  /// [accountKeyOf] plus whether the fragment named a debit card
  /// ("Debit Card XX5678"): (key, isCard, isDebitCard). A bare masked
  /// number or an "a/c" fragment is never a debit card.
  static (String?, bool, bool) accountKeyAndKindOf(
    String sender,
    String message,
  ) {
    final body = _forMatching(message);
    final senderCode = bankCodeOf(sender);
    for (final m in _acctKeyRe.allMatches(body)) {
      // The bank name sits directly before the fragment keyword
      // ("ICICI Bank Account…", "YES BANK Card…") — a short window is
      // deliberate, anything wider would catch unrelated mentions.
      final windowStart = m.start < 24 ? 0 : m.start - 24;
      final before = body.substring(windowStart, m.start);
      final named = _bodyBankCode(before);
      if (named != null && named != senderCode) continue;
      // Canara's "credited to XXXX6785 … Sender A/c XXXX9108": the
      // remitter's account, not the user's.
      if (_otherPartyRe.hasMatch(before)) continue;
      // "Debit Card" spends from a BANK account — treating any card keyword
      // as credit-card-ness minted a credit-card account, which hid the
      // account's real cash from netWorth and flagged a bogus
      // "missing credit limit".
      final keyword = m.group(1)?.toLowerCase();
      final isDebit = keyword != null && keyword.contains('debit');
      final isCard = keyword != null && !isDebit;
      return ('$senderCode:${m.group(2)!}', isCard, isDebit);
    }
    final debited = _expenseVerbRe.hasMatch(body);
    final bare =
        _bareMaskInRe.firstMatch(body) ??
        (debited
            ? _bareMaskFromRe.firstMatch(body)
            : _bareMaskToRe.firstMatch(body));
    if (bare != null) return ('$senderCode:${bare.group(1)!}', false, false);
    return (null, false, false);
  }

  /// The pre-foreign-check keying: first fragment + sender's bank code,
  /// unconditionally. Kept ONLY so the one-time re-key migration can tell a
  /// machine-derived key (equal to this) from a hand-assigned one (anything
  /// else) — do not use for new imports. Reads the v1.27 patterns, the last
  /// ones that migration ran against.
  static (String?, bool) legacyAccountKeyOf(String sender, String body) {
    final m = _acctKeyReV127.firstMatch(body);
    if (m == null) return (null, false);
    return ('${_bankCodeOfV127(sender)}:${m.group(2)!}', m.group(1) != null);
  }

  /// [accountKeyOf] exactly as v1.27 derived it, from frozen copies of every
  /// pattern and table it read. Kept ONLY for the v5 re-key migration: a
  /// stored key equal to this was machine-derived and may be re-derived; any
  /// other key was assigned by hand. Never change these copies.
  static (String?, bool) accountKeyOfV127(String sender, String body) {
    final senderCode = _bankCodeOfV127(sender);
    for (final m in _acctKeyReV127.allMatches(body)) {
      final windowStart = m.start < 24 ? 0 : m.start - 24;
      final named = _bodyBankCodeV127(body.substring(windowStart, m.start));
      if (named != null && named != senderCode) continue;
      final keyword = m.group(1)?.toLowerCase();
      final isCard = keyword != null && !keyword.contains('debit');
      return ('$senderCode:${m.group(2)!}', isCard);
    }
    return (null, false);
  }

  static final RegExp _acctKeyReV127 = RegExp(
    r'\b(?:(credit\s+card|debit\s+card|card)|a\/?c|acct|account)\b'
    r'(?:\s+(?:account|acct|a\/?c|no\.?|number))?'
    r'(?:\s*(?:no\.?|number|ending(?:\s+(?:in|with))?))?'
    r'[\s:.#-]*(?:\d{1,6}\s*(?:x+|\*+)|x+|\*+|ending)?\s*(\d{3,4})\b',
    caseSensitive: false,
  );

  static const Set<String> _bankCodesV127 = {
    'HDFC',
    'ICICI',
    'SBI',
    'SBIUPI',
    'SBIINB',
    'AXIS',
    'AXISBK',
    'KOTAK',
    'IDFC',
    'IDFCFB',
    'YESBNK',
    'INDUS',
    'INDBNK',
    'IDBI',
    'CENTBK',
    'MAHABK',
    'PNB',
    'BOB',
    'BOI',
    'CANBNK',
    'UNION',
    'UCO',
    'IOB',
    'FEDBNK',
    'RBL',
    'AUBANK',
    'DBS',
    'HSBC',
    'CITI',
    'SCB',
    'PAYTM',
    'PHONPE',
    'GPAY',
    'AMAZONP',
    'MOBIKW',
    'FREECH',
    'BHIMPAY',
    'SLICEIT',
    'ONECRD',
  };

  static String _bankCodeOfV127(String sender) {
    final s = sender.trim();
    final m = _senderShape.firstMatch(s);
    if (m != null) {
      final code = m.group(1)!.toUpperCase();
      for (final b in _bankCodesV127) {
        if (code.contains(b) || b.contains(code)) return b;
      }
    }
    final upper = s.toUpperCase();
    for (final b in _bankCodesV127) {
      if (upper.contains(b)) return b;
    }
    const brandMap = {
      'YES': 'YESBNK',
      'HDFC': 'HDFC',
      'ICICI': 'ICICI',
      'AXIS': 'AXIS',
      'KOTAK': 'KOTAK',
      'SBI': 'SBI',
      'IDFC': 'IDFC',
      'INDUSIND': 'INDUS',
      'INDIAN': 'INDBNK',
      'IDBI': 'IDBI',
      'FEDERAL': 'FEDBNK',
      'CANARA': 'CANBNK',
      'UNION': 'UNION',
      'CENTRAL': 'CENTBK',
      'BARODA': 'BOB',
      'RBL': 'RBL',
      'CITI': 'CITI',
      'HSBC': 'HSBC',
      'PAYTM': 'PAYTM',
      'PHONEPE': 'PHONPE',
    };
    for (final e in brandMap.entries) {
      if (upper.contains(e.key)) return e.value;
    }
    return upper.replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  static final List<(RegExp, String)> _bodyBankNamesV127 = [
    (RegExp(r'\bicici\b', caseSensitive: false), 'ICICI'),
    (RegExp(r'\bhdfc\b', caseSensitive: false), 'HDFC'),
    (RegExp(r'\bsbi\b|\bstate\s+bank\b', caseSensitive: false), 'SBI'),
    (RegExp(r'\baxis\b', caseSensitive: false), 'AXIS'),
    (RegExp(r'\bkotak\b', caseSensitive: false), 'KOTAK'),
    (RegExp(r'\byes\s+bank\b', caseSensitive: false), 'YESBNK'),
    (RegExp(r'\bindian\s+bank\b', caseSensitive: false), 'INDBNK'),
    (RegExp(r'\bindusind\b', caseSensitive: false), 'INDUS'),
    (RegExp(r'\bidfc\b', caseSensitive: false), 'IDFC'),
    (RegExp(r'\bidbi\b', caseSensitive: false), 'IDBI'),
    (RegExp(r'\bpnb\b|\bpunjab\s+national\b', caseSensitive: false), 'PNB'),
    (RegExp(r'\bcanara\b', caseSensitive: false), 'CANBNK'),
    (RegExp(r'\bfederal\b', caseSensitive: false), 'FEDBNK'),
    (RegExp(r'\brbl\b', caseSensitive: false), 'RBL'),
    (RegExp(r'\bciti\b', caseSensitive: false), 'CITI'),
    (RegExp(r'\bhsbc\b', caseSensitive: false), 'HSBC'),
    (RegExp(r'\bunion\s+bank\b', caseSensitive: false), 'UNION'),
    (
      RegExp(r'\bcentral\s+bank\s+of\s+india\b', caseSensitive: false),
      'CENTBK',
    ),
    (RegExp(r'\bbank\s+of\s+baroda\b', caseSensitive: false), 'BOB'),
    (RegExp(r'\bbank\s+of\s+india\b', caseSensitive: false), 'BOI'),
  ];

  static String? _bodyBankCodeV127(String text) {
    for (final (re, code) in _bodyBankNamesV127) {
      if (re.hasMatch(text)) return code;
    }
    return null;
  }

  /// The bank reference (UPI ref, RRN, UTR, IMPS number), or null.
  static String? refOf(String body) =>
      _refRe.firstMatch(_forMatching(body))?.group(1);

  /// Extracts the `Avl Bal` / `Avl Lmt` figure, else a bare `Bal` one, or
  /// null when absent. "Outstanding Bal Rs.12,000. Avl Lmt Rs.88,000" is
  /// 88,000: the prefixed figure wins wherever it sits. A figure that is not
  /// finite or is above [maxAmount] counts as absent: a non-finite one would
  /// make every later save fail.
  static double? balanceAfterOf(String message) {
    final body = _forMatching(message);
    final m =
        _balanceAfterRe.firstMatch(body) ?? _bareBalanceRe.firstMatch(body);
    if (m == null) return null;
    final v = double.tryParse(m.group(1)!.replaceAll(',', ''));
    if (v == null || !v.isFinite || v > maxAmount) return null;
    return v;
  }

  /// [balanceAfterOf] as v1.27 read it. Kept ONLY for the v5 migration, to
  /// tell a figure v1.27 already had (and a user edit then cleared) from
  /// one only the widened patterns find.
  static double? balanceAfterOfV127(String body) {
    final m = _balanceAfterReV127.firstMatch(body);
    if (m == null) return null;
    return double.tryParse(m.group(1)!.replaceAll(',', ''));
  }

  static final RegExp _balanceAfterReV127 = RegExp(
    r'(?:avl|available|avbl|a\/v)\.?\s*(?:bal(?:ance)?|lmt|limit|lim)\.?'
    r'\s*(?:is|of)?\s*[:.]?\s*(?:rs\.?|inr|₹)?\s*([\d,]+(?:\.\d{1,2})?)',
    caseSensitive: false,
  );

  /// Stage 2 filter: does the body look like a completed transaction alert?
  /// [ignorePhrases] defaults to the built-ins; the import service passes the
  /// user's editable import rules instead.
  static bool bodyLooksTransactional(
    String message, {
    List<String> ignorePhrases = kDefaultIgnorePhrases,
  }) {
    final body = _forMatching(message);
    // Word-boundary matching, same as classifier rules — raw `contains`
    // let signals fire inside words ("earn" in "Learn more").
    for (final p in ignorePhrases) {
      if (patternMatchesText(p, body)) return false;
    }
    if (!_amountRe.hasMatch(body)) return false;
    return _expenseVerbRe.hasMatch(body) || _incomeVerbRe.hasMatch(body);
  }

  /// Whether the body carries promo/informational signals. [spamSignals]
  /// defaults to the built-ins; the import service passes the user's rules.
  static bool looksLikeSpam(
    String body, {
    List<String> spamSignals = kDefaultSpamSignals,
  }) => spamSignals.any((s) => patternMatchesText(s, body));

  /// First currency-prefixed number that is NOT the `Avl Bal` / `Avl Lmt`
  /// figure. A bare `_amountRe.firstMatch` took whichever prefixed number
  /// came first, so a body stating the balance before the amount — or one
  /// whose transaction amount carries no Rs/₹ prefix at all — imported the
  /// balance as the money amount and anchored the direction verb off it.
  /// Null when the only prefixed numbers ARE balance figures: refusing the
  /// import beats minting a known-wrong row.
  static RegExpMatch? _pickAmountMatch(String body) {
    final balanceSpans = _balanceSpans(body);
    for (final m in _amountRe.allMatches(body)) {
      final insideBalance = balanceSpans.any(
        (s) => m.start >= s.$1 && m.end <= s.$2,
      );
      if (!insideBalance) return m;
    }
    return null;
  }

  /// Parse one message. Returns null when it is not a usable transaction
  /// (fails the filters, or amount/direction cannot be extracted).
  ///
  /// [relaxedSender] additionally accepts brand-name senders ("Yes Bank") —
  /// used for notification-captured RCS alerts, which carry the display name
  /// rather than a DLT code.
  static ParsedTxn? parse(
    String sender,
    String message,
    DateTime smsDate, {
    bool relaxedSender = false,
    List<String> ignorePhrases = kDefaultIgnorePhrases,
    List<String> spamSignals = kDefaultSpamSignals,
  }) {
    final senderOk =
        senderLooksFinancial(sender) ||
        (relaxedSender && senderLooksBankBrand(sender));
    if (!senderOk) return null;
    return _parseBody(
      sender,
      message,
      smsDate,
      ignorePhrases: ignorePhrases,
      spamSignals: spamSignals,
    );
  }

  /// A bank alert from a DLT sender the app does not know: [parse] would
  /// read it if the sender passed, it names an account or card number, and
  /// it is no promotion. Null for a known sender, a code marked "Not a
  /// bank", or any other message. The Overview offers to import from it.
  static ParsedTxn? unknownSenderAlert(
    String sender,
    String message,
    DateTime smsDate, {
    List<String> ignorePhrases = kDefaultIgnorePhrases,
    List<String> spamSignals = kDefaultSpamSignals,
  }) {
    final code = dltCodeOf(sender);
    if (code == null ||
        _notBankCodes.contains(code) ||
        senderLooksFinancial(sender)) {
      return null;
    }
    return skippedAlert(
      sender,
      message,
      smsDate,
      ignorePhrases: ignorePhrases,
      spamSignals: spamSignals,
    );
  }

  /// [unknownSenderAlert] past the sender checks: how the Overview card
  /// lists an alert it kept, also once the user chose to import from it.
  static ParsedTxn? skippedAlert(
    String sender,
    String message,
    DateTime smsDate, {
    List<String> ignorePhrases = kDefaultIgnorePhrases,
    List<String> spamSignals = kDefaultSpamSignals,
  }) {
    final t = _parseBody(
      sender,
      message,
      smsDate,
      ignorePhrases: ignorePhrases,
      spamSignals: spamSignals,
    );
    if (t == null || t.spamSuspect || t.acctKey == null) return null;
    return t;
  }

  /// [parse] past its sender check.
  static ParsedTxn? _parseBody(
    String sender,
    String message,
    DateTime smsDate, {
    required List<String> ignorePhrases,
    required List<String> spamSignals,
  }) {
    final body = _forMatching(message);
    if (!bodyLooksTransactional(body, ignorePhrases: ignorePhrases)) {
      return null;
    }

    final amountMatch = _pickAmountMatch(body);
    if (amountMatch == null) return null;
    final amount = _readAmount(amountMatch);
    if (amount == null) return null;

    var type = _direction(body, amountMatch.start);
    if (type == null) return null;
    // "NEFT of Rs.X credited to ICICI Bank Account XXX246" from an Indian
    // Bank sender: the credit verb describes the BENEFICIARY's side — the
    // money left the user, and importing it as income inflated totalIncome
    // permanently.
    if (type == TxType.income && _creditIsOutward(sender, body)) {
      type = TxType.expense;
    }
    // Reversal confirmations restate the original debit ("Rs.500 debited …
    // has been reversed and credited back"), so the nearest-verb heuristic
    // picks the debit — but the alert is about money RETURNING. Importing
    // it as a second expense would double the loss.
    // A money-back verb besides "reversed" itself: "debited … will be
    // reversed if unauthorised" is still a debit.
    if (type == TxType.expense &&
        _reversalRe.hasMatch(body) &&
        _creditBackRe.hasMatch(body)) {
      type = TxType.income;
    }
    type = _flipForParty(type, body);

    final merchant = _merchant(body);
    final ref = refOf(body);
    // From the message as it arrived, as the stored text: the date is part of
    // the duplicate keys, and the date and time patterns are linear.
    final date = resolveDateTime(message, smsDate);
    // Categorisation is rule-driven (built-in keyword mappings are seeded as
    // editable ClassifierRules), except credit-card bill payments, which the
    // parser recognises structurally: issuer-side confirmations become
    // `card_payment` income and bank-side debits `card_bill` expense.
    final String categoryId;
    if (_cardBillPaymentRe.hasMatch(body)) {
      categoryId = type == TxType.income
          ? kCardPaymentCategoryId
          : kCardBillCategoryId;
    } else {
      categoryId = type == TxType.expense ? 'other_expense' : 'other_income';
    }
    final (acctKey, isCard, isDebitCard) = accountKeyAndKindOf(sender, body);

    return ParsedTxn(
      type: type,
      amount: amount,
      merchant: merchant,
      date: date,
      ref: ref,
      categoryId: categoryId,
      sender: sender.trim(),
      // The message as it arrived: duplicate checks key on this text.
      rawBody: message.trim(),
      spamSuspect: looksLikeSpam(body, spamSignals: spamSignals),
      acctKey: acctKey,
      balanceAfter: balanceAfterOf(body),
      isCard: isCard,
      isDebitCard: isDebitCard,
      arrivedAt: smsDate,
      legacyDate: resolveDateTimeV233(message, smsDate),
    );
  }

  /// True when [message] from [sender] passes the sender and transactional
  /// checks [parse] applies first, but yields no positive amount or no
  /// direction: a bank alert this parser cannot read, often because the
  /// bank changed its format. Promotions ([looksLikeSpam]) never count.
  /// Mirrors [parse]'s order.
  ///
  /// A body the transactional check rejects counts only when it still states
  /// a finished debit or credit beside an amount ([_droppedButDone]): a
  /// built-in ignore phrase in a real alert's footer, or a foreign-currency
  /// spend.
  static bool looksUnreadable(
    String sender,
    String message, {
    bool relaxedSender = false,
    List<String> ignorePhrases = kDefaultIgnorePhrases,
    List<String> spamSignals = kDefaultSpamSignals,
  }) {
    final senderOk =
        senderLooksFinancial(sender) ||
        (relaxedSender && senderLooksBankBrand(sender));
    if (!senderOk) return false;
    final body = _forMatching(message);
    // A promotion quoting a limit ("available limit of Rs.1,50,000")
    // has no amount the parser takes, but it is no alert either.
    // Link signals are left out: real alerts carry "Not you? https://..."
    // footers, and one of those changing format must still be noticed.
    if (looksLikeSpam(
      body,
      spamSignals: [
        for (final s in spamSignals)
          if (!s.toLowerCase().contains('http')) s,
      ],
    )) {
      return false;
    }
    if (!bodyLooksTransactional(body, ignorePhrases: ignorePhrases)) {
      return _droppedButDone(body, ignorePhrases);
    }
    final amountMatch = _pickAmountMatch(body);
    if (amountMatch == null) return true;
    if (_readAmount(amountMatch) == null) return true;
    return _direction(body, amountMatch.start) == null;
  }

  /// A debit or credit that has happened ([_notDoneGuard]).
  static final RegExp _doneVerbRe = RegExp(
    '(?<![a-z])$_notDoneGuard'
    r'(?:debited|credited|spent|withdrawn|deducted|charged)(?![a-z])',
    caseSensitive: false,
  );

  /// An amount in a currency the import does not read.
  static final RegExp _foreignAmountRe = RegExp(
    r'\b(?:usd|eur|gbp|aed)\s*[.:]?\s*\d[\d,]*(?:\.\d{1,2})?',
    caseSensitive: false,
  );

  /// An OTP delivery: "123456 is your OTP", "OTP is 123456", "OTP: 123456".
  /// A footer such as "Never share your OTP" carries no code.
  static final RegExp _otpCodeRe = RegExp(
    r'\b\d{4,8}\s+is\s+(?:your|the)\b[^.]{0,30}?'
    r'\b(?:otp|one[\s-]time\s+password)\b'
    r'|\b(?:otp|one[\s-]time\s+password)(?:\s+(?:is|code))?\s*[:=-]?\s*'
    r'\d{4,8}\b',
    caseSensitive: false,
  );

  /// The verb and the amount at most this many characters apart.
  static const int _doneVerbReach = 20;

  static final RegExp _sentenceEndRe = RegExp(r'[.!?;](?:\s|$)');

  /// Whether [body], which [bodyLooksTransactional] rejected, still states a
  /// finished debit or credit beside an amount, in the same sentence. Only
  /// when every ignore phrase it hit is a built-in, and it is no OTP
  /// delivery: a phrase the user added drops a message on purpose.
  static bool _droppedButDone(String body, List<String> ignorePhrases) {
    for (final p in ignorePhrases) {
      if (!patternMatchesText(p, body)) continue;
      final builtIn = kDefaultIgnorePhrases.contains(p.toLowerCase().trim());
      if (!builtIn) return false;
    }
    if (_otpCodeRe.hasMatch(body)) return false;
    final balances = _balanceSpans(body);
    final amounts = [
      for (final m in _amountRe.allMatches(body))
        if (!balances.any((s) => m.start >= s.$1 && m.end <= s.$2)) m,
      ..._foreignAmountRe.allMatches(body),
    ];
    for (final v in _doneVerbRe.allMatches(body)) {
      for (final a in amounts) {
        final String gap;
        if (v.start >= a.end) {
          gap = body.substring(a.end, v.start);
        } else if (v.end <= a.start) {
          gap = body.substring(v.end, a.start);
        } else {
          continue;
        }
        if (gap.length <= _doneVerbReach && !_sentenceEndRe.hasMatch(gap)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Step-by-step diagnosis of how [parse] treats one message — backs the
  /// "Test a message" tool in the Cockpit → Import tab. Mirrors the real
  /// pipeline (dedup against existing transactions is not simulated).
  static String explain(
    String sender,
    String message,
    DateTime smsDate, {
    List<String> ignorePhrases = kDefaultIgnorePhrases,
    List<String> spamSignals = kDefaultSpamSignals,
  }) {
    final body = _forMatching(message);
    final strictOk = senderLooksFinancial(sender);
    final brandOk = senderLooksBankBrand(sender);
    // A DLT sender is an inbox SMS, which the import checks strictly: the
    // brand check passed "AD-TMBANK-S" here on its "BANK" while the inbox
    // scan dropped it.
    final dlt = _senderShape.firstMatch(sender.trim());
    if (!strictOk && dlt != null) {
      final code = dlt.group(1)!.toUpperCase();
      if (_notBankCodes.contains(code)) {
        return 'Not imported. You marked sender code "$code" as not a bank '
            'under Bank senders in this tab.';
      }
      return 'Not imported. Sender code "$code" is not in the app\'s list '
          'of banks, so SMS from it are skipped. Add it under Bank senders '
          'in this tab to import from it.';
    }
    if (!strictOk && !brandOk) {
      return 'Not imported. Sender "$sender" is not recognised as a bank or '
          'payment app.';
    }

    // Same boundary matcher as bodyLooksTransactional, or this tool reports
    // a rejection ("due" inside "overdue") for messages the real pipeline
    // imports — the diagnostic must never contradict the pipeline.
    for (final p in ignorePhrases) {
      if (p.isNotEmpty && patternMatchesText(p, body)) {
        return 'Not imported. It matches the ignore rule "$p".';
      }
    }

    final amountMatch = _pickAmountMatch(body);
    if (amountMatch == null) {
      return _amountRe.hasMatch(body)
          ? 'Not imported. The only amount found is the balance or limit '
                'figure, not a transaction amount.'
          : 'Not imported. No amount in Rs, INR or ₹ found.';
    }
    if (_readAmount(amountMatch) == null) {
      return 'Not imported. The amount could not be read.';
    }

    final type = _direction(body, amountMatch.start);
    if (type == null) {
      return 'Not imported. No debit verb (debited, spent, paid…) or '
          'credit verb (credited, received…) found.';
    }

    final result = parse(
      sender,
      message,
      smsDate,
      relaxedSender: true,
      ignorePhrases: ignorePhrases,
      spamSignals: spamSignals,
    )!;
    final cat = categoryById(result.categoryId);
    // Same boundary matcher as the real check, or the reported signal can
    // disagree with the one that actually fired.
    final spamHit = result.spamSuspect
        ? spamSignals.firstWhere(
            (s) => patternMatchesText(s, body),
            orElse: () => '',
          )
        : '';

    // Read from the message as it arrived, as [parse] reads the date.
    final dateMatch = _bodyDateMatch(message, smsDate);
    final bodyTime = dateMatch == null
        ? null
        : _bodyTimeOfDay(message, dateMatch);
    // An alert that names the day before it arrived, with no clock time,
    // just after midnight: the end of that day ([isEndOfDayStamp]), not
    // the arrival's clock.
    final timeSource = bodyTime != null
        ? 'from the message'
        : dateMatch != null && isEndOfDayStamp(result.date)
        ? 'date from the message; the bank gave no time, so the end of '
              'that day'
        : (dateMatch != null
              ? 'date from the message, time of arrival'
              : 'time of arrival');

    final parts = <String>[
      'Imports as ${result.type == TxType.expense ? 'expense' : 'income'} '
          'of ₹${result.amount.toStringAsFixed(2)} · ${cat.label}',
      'Dated: ${_explainFormat.format(result.date)} ($timeSource)',
      if (result.acctKey != null)
        'Account: ${result.acctKey}${result.isCard ? ' (card)' : ''}'
      else
        'Account: none detected',
      if (result.balanceAfter != null)
        'Reported balance or limit: ₹${result.balanceAfter!.toStringAsFixed(2)}',
      if (result.ref != null) 'Reference: ${result.ref}',
      if (result.spamSuspect)
        'Flagged as suspected spam (matches "$spamHit"), held for review one by one',
      if (type == TxType.income && result.type == TxType.expense)
        _payeeReceivedRe.hasMatch(body)
            ? 'Note: "has received … from your A/c" is the payee\'s side. '
                  'Imported as money leaving your account.'
            : 'Note: "credited to" names another bank or the beneficiary. '
                  'Treated as an outward transfer (money leaving your '
                  'account).',
      if (type == TxType.expense && result.type == TxType.income)
        _sentToYouRe.hasMatch(body) && !_reversalRe.hasMatch(body)
            ? 'Note: "sent to your" account. Imported as money coming in.'
            : 'Note: reversal alert. Imported as money returned, not a '
                  'second expense.',
      if (!strictOk)
        'Note: sender only matches as a brand name. Imported through '
            'notification capture, not inbox SMS scans.',
    ];
    return parts.join('\n');
  }

  /// Income or expense — from the account holder's perspective. When a message
  /// contains both kinds of verb (UPI "debited from X and credited to Y"),
  /// the verb closest to the amount wins.
  ///
  /// A balance's own "CR"/"DR" is no verb, and "Txn" only means a spend
  /// when no other verb says which way the money went ("Txn Rs.500
  /// credited to … Card as refund", "… will be reversed if unauthorised").
  static TxType? _direction(String body, int amountIndex) {
    int? bestDist;
    TxType? best;
    final balances = _balanceSpans(body);
    final otherVerb =
        _incomeVerbRe.hasMatch(body) ||
        _expenseVerbRe
            .allMatches(body)
            .any((m) => m.group(1)!.toLowerCase() != 'txn');
    void scan(RegExp verbRe, TxType t) {
      for (final m in verbRe.allMatches(body)) {
        if (balances.any((s) => m.start >= s.$1 && m.end <= s.$2)) continue;
        if (otherVerb && m.group(1)!.toLowerCase() == 'txn') continue;
        final d = (m.start - amountIndex).abs();
        if (bestDist == null || d < bestDist!) {
          bestDist = d;
          best = t;
        }
      }
    }

    scan(_expenseVerbRe, TxType.expense);
    scan(_incomeVerbRe, TxType.income);
    return best;
  }

  /// Alerts whose verb describes the other party: Federal's "`<payee>` has
  /// received Rs X from your A/c" is money out, Kotak's "Cashback … has been
  /// sent to your A/c. Credited on …" money in.
  static TxType _flipForParty(TxType type, String body) {
    if (type == TxType.income && _payeeReceivedRe.hasMatch(body)) {
      return TxType.expense;
    }
    // Only when "sent" is the one debit word: "INR 10,000 debited … Amount
    // sent to your Credit Card XX5678 will be credited" is money out.
    if (type == TxType.expense &&
        _sentToYouRe.hasMatch(body) &&
        _incomeVerbRe.hasMatch(body) &&
        _expenseVerbRe
            .allMatches(body)
            .every((m) => m.group(1)!.toLowerCase() == 'sent')) {
      return TxType.income;
    }
    return type;
  }

  static final RegExp _creditedToRe = RegExp(
    r'\bcredited\s+to\b',
    caseSensitive: false,
  );

  static final RegExp _reversalRe = RegExp(
    r'\brevers(?:ed|al)\b',
    caseSensitive: false,
  );

  static final RegExp _creditBackRe = RegExp(
    r'\b(credited|received|deposited|refunded|refund)\b',
    caseSensitive: false,
  );

  static final RegExp _beneficiaryCreditRe = RegExp(
    r'\bcredited\s+to\s+the\s+beneficiary',
    caseSensitive: false,
  );

  /// True when a credit verb in the body describes the OTHER side of an
  /// outward transfer: "credited to `<some other bank's>` account". The
  /// receiving bank's name must follow "credited to" directly; "credited to
  /// your …" is the user's own inward credit and never flips. ICICI's NEFT
  /// confirmation "… has been credited to the beneficiary account" flips too.
  static bool _creditIsOutward(String sender, String body) {
    if (_beneficiaryCreditRe.hasMatch(body)) return true;
    final senderCode = bankCodeOf(sender);
    for (final m in _creditedToRe.allMatches(body)) {
      final windowEnd = m.end + 32 > body.length ? body.length : m.end + 32;
      final segment = body.substring(m.end, windowEnd);
      if (RegExp(r'^\s*your\b', caseSensitive: false).hasMatch(segment)) {
        continue;
      }
      final named = _bodyBankCode(segment);
      if (named != null && named != senderCode) return true;
    }
    return false;
  }

  /// Extracts the payee/merchant name from an alert body (`''` when none).
  /// Public: recurring-payment detection re-derives merchant identity from
  /// stored bodies, since [Tx] deliberately has no merchant field.
  static String merchantOf(String body) => _merchant(_forMatching(body));

  /// Account/card fragments that the keyword regex can pick up first, e.g.
  /// "from Card XX7031 at AMAZON" → "Card XX7031".
  static final RegExp _accountFragmentRe = RegExp(
    r'^(a/?c|acct|account|card)\b',
    caseSensitive: false,
  );

  /// Helpline footers: "To dispute call 18002662", "Not you? SMS BLOCK to
  /// 98…", "For disputes call …". They follow the same to/at/from keywords
  /// as a payee, so they surfaced as merchants ("Dispute Call 18002662").
  static final RegExp _footerRe = RegExp(
    r'\b(disputes?|call|sms|block|helpline|contact|enquir(?:y|ies)|customer\s*care|toll\s*free|not\s+you|unauthori[sz]ed)\b',
    caseSensitive: false,
  );

  static String _merchant(String body) {
    // First ACCEPTABLE capture, not first capture: an account fragment or a
    // footer earlier in the body must not hide the real payee after it.
    // A rejected capture can swallow the next keyword ("from Card XX7031 at
    // AMAZON" is one match), so the search resumes just past the rejected
    // keyword rather than past the whole match.
    for (var from = 0; ;) {
      final it = _merchantRe.allMatches(body, from).iterator;
      if (!it.moveNext()) return '';
      final m = it.current;
      from = m.start + 1;
      var name = m.group(1)!.trim();
      // UPI VPA like `merchant.name@okaxis` → keep the readable part.
      if (name.contains('@')) name = name.split('@').first;
      name = name
          .replaceAll(RegExp(r'[._*]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (name.isEmpty) continue;
      if (_accountFragmentRe.hasMatch(name)) continue;
      if (_footerRe.hasMatch(name)) continue;
      // No letters = a phone number, VPA number or bank reference ("SMS
      // BLOCK to 9840909000"), never a payee.
      if (!RegExp('[A-Za-z]').hasMatch(name)) continue;
      return name;
    }
  }

  static final List<DateFormat> _dateFormats = [
    DateFormat('dd-MM-yy'),
    DateFormat('dd-MM-yyyy'),
    DateFormat('dd/MM/yy'),
    DateFormat('dd/MM/yyyy'),
    DateFormat('dd-MMM-yy'),
    DateFormat('dd-MMM-yyyy'),
    DateFormat('ddMMMyy'),
  ];

  static final RegExp _dateRe = RegExp(
    // Standard format: "on 05-07-26" / "on 05Jul26" / "on 14-4-2026" —
    // the month component allows a single digit (HDFC writes "14-4-2026").
    r'\bon\s+(\d{1,2}[-/][A-Za-z0-9]{1,3}[-/]\d{2,4}|\d{1,2}[A-Za-z]{3}\d{2,4})'
    // Yes Bank / some banks: "06-07-2026 03:41:52 pm" — date immediately
    // precedes a time stamp, no "on" required.
    r'|\s(\d{2}[-/]\d{2}[-/]\d{4})\s+\d{1,2}:\d{2}:\d{2}',
    caseSensitive: false,
  );

  // Clock time inside the body: "03:41:52 pm", "18:45", "at 11:23 hrs".
  // A bank reference like "UPI:527180439265" cannot match — the pattern
  // requires digits *before* the colon.
  static final RegExp _timeRe = RegExp(
    r'\b(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?|hrs?)?',
    caseSensitive: false,
  );

  /// Zero-pads a single-digit day/month so the numeric [_dateFormats] patterns
  /// accept it. Alphabetic months ("31-MAY-26") are left untouched — the
  /// second group only matches when the month is numeric.
  static String _padDayMonth(String raw) => raw.replaceFirstMapped(
    RegExp(r'^(\d{1,2})([-/])(\d{1,2})([-/])'),
    (m) => '${m[1]!.padLeft(2, '0')}${m[2]}${m[3]!.padLeft(2, '0')}${m[4]}',
  );

  static DateTime? _parseDate(String raw) {
    final padded = _padDayMonth(raw);
    for (final f in _dateFormats) {
      try {
        final d = f.parseLoose(padded);
        // Guard against two-digit-year parses landing in the far past/future.
        if (d.year > 2000 && d.year < 2100) return d;
      } catch (_) {
        // try next format
      }
    }
    return null;
  }

  /// How far after the end of the chosen body date a clock time may start
  /// and still be that date's time ("06-07-2026 03:41:52 pm", "on 05-07-26
  /// at 18:45").
  static const int _timeAfterDateReach = 20;

  /// How far before the start of the chosen body date a clock time may end
  /// and still be that date's time ("at 14:05 on 05-07-26", "14:05:22 IST
  /// on 05-07-26").
  static const int _timeBeforeDateReach = 6;

  /// Time-of-day the body states for the date [date] matched: a clock time
  /// starting inside the date or at most [_timeAfterDateReach] characters
  /// after it, else one ending at most [_timeBeforeDateReach] characters
  /// before it. Null when no clock time sits next to the date. A time
  /// anywhere else, such as a helpline's "(9:30 am-6:30 pm)" footer, says
  /// nothing about when the payment happened.
  static Duration? _bodyTimeOfDay(String body, Match date) {
    Match? before;
    for (final m in _timeRe.allMatches(body)) {
      if (m.start >= date.start) {
        // Inside the date match too: "06-07-2026 03:41:52" is one match.
        if (m.start - date.end <= _timeAfterDateReach) return _clockOf(m);
        break;
      }
      if (m.end <= date.start && date.start - m.end <= _timeBeforeDateReach) {
        before = m;
      }
    }
    return before == null ? null : _clockOf(before);
  }

  /// The time of day [m], a [_timeRe] match, names; null when out of range.
  static Duration? _clockOf(Match m) {
    var hour = int.tryParse(m.group(1)!);
    final minute = int.tryParse(m.group(2)!);
    final second = int.tryParse(m.group(3) ?? '') ?? 0;
    if (hour == null || minute == null) return null;
    final suffix = m.group(4)?.toLowerCase().replaceAll('.', '');
    if (suffix == 'pm' && hour < 12) hour += 12;
    if (suffix == 'am' && hour == 12) hour = 0;
    if (hour > 23 || minute > 59 || second > 59) return null;
    return Duration(hours: hour, minutes: minute, seconds: second);
  }

  /// A body date at most this far before the arrival day counts as near it:
  /// among several, the nearest is the day the money moved.
  static const int _bodyDateNearDays = 7;

  /// Whole days since the epoch of [d]'s calendar date, for comparing
  /// calendar days without daylight-saving effects.
  static int _dayNumber(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;

  /// The body date [resolveDateTime] goes by, or null when it goes by the
  /// arrival time alone.
  ///
  /// A transaction alert can only describe something that already happened.
  /// A body date materially after the arrival time is a *due* date ("EMI
  /// debited … next due on 05-09-26"), and stamping the row forward would
  /// let it out-rank every newer bank figure, and any manually set balance,
  /// for weeks. One day of slack covers midnight-edge and clock-skew cases.
  ///
  /// A body can name more than one date: "Refund … for your transaction on
  /// 12-05-26 … is credited … on 05-07-26" credits on the second. Among the
  /// dates no later than that slack, the one nearest the arrival day wins
  /// when it lies within [_bodyDateNearDays]; a tie goes to the date not
  /// after the arrival day, then to the earlier one in the text. A date
  /// after the arrival day (within the slack) wins only when no date on or
  /// before it lies that near: "received on 03-07-26 … Next auto debit on
  /// 06-07-26" arriving on the 5th is the 3rd. With none that near, the
  /// first date stands as before, or the arrival when the first date is
  /// unreadable or ahead.
  static Match? _bodyDateMatch(String body, DateTime smsDate) {
    final arrivalDay = _dayNumber(smsDate);
    final slackEnd = smsDate.add(const Duration(days: 1));
    Match? first;
    var firstUsable = false;
    // The nearest date on or before the arrival day, and after it.
    Match? past;
    var pastDistance = 0;
    Match? ahead;
    var isFirst = true;
    for (final m in _dateRe.allMatches(body)) {
      final date = _parseDate(m.group(1) ?? m.group(2)!);
      final usable =
          date != null &&
          !DateTime(date.year, date.month, date.day).isAfter(slackEnd);
      if (isFirst) {
        first = m;
        firstUsable = usable;
        isFirst = false;
      }
      if (!usable) continue;
      final day = _dayNumber(date);
      if (day > arrivalDay) {
        // The slack allows one day ahead, so every such date is as near.
        ahead ??= m;
        continue;
      }
      final distance = arrivalDay - day;
      if (distance > _bodyDateNearDays) continue;
      if (past == null || distance < pastDistance) {
        past = m;
        pastDistance = distance;
      }
    }
    return past ?? ahead ?? (firstUsable ? first : null);
  }

  /// How long after the end of its body day an alert may arrive and still
  /// be stamped at the very end of that day ([resolveDateTime] rule 3): a
  /// payment made just before midnight whose alert lands just after it.
  /// An alert later than that was held up for some other reason, says
  /// nothing about the hour, and keeps the older rule (the body date with
  /// the arrival's clock time).
  static const Duration _endOfDayReach = Duration(hours: 2);

  /// The timestamp to record for an alert. Precedence:
  ///
  /// 1. date **and** clock time from the body, the most precise thing we
  ///    have;
  /// 2. body date + the arrival time-of-day, when the alert names a day but
  ///    no clock time: the moment it arrived is the closest approximation;
  /// 3. body date at the very end of that day ([isEndOfDayStamp]), when the
  ///    alert names the day before it arrived and no clock time, and
  ///    arrived within [_endOfDayReach] after that day ended;
  /// 4. the arrival timestamp verbatim, when the body names no usable date
  ///    ([_bodyDateMatch]).
  ///
  /// Rule 2 matters: a body-dated alert used to collapse to midnight, which
  /// made same-day ordering arbitrary and made the ref-less duplicate check
  /// (same type + amount + sender within 3 minutes) swallow genuinely distinct
  /// transactions from the same day.
  ///
  /// Rule 3: an alert for a payment at 23:55 on the 5th that arrives at 00:05
  /// on the 6th would otherwise be stamped the 5th at 00:05, before every
  /// other row of that day, and an older balance figure from that day would
  /// outrank its own. An alert held up for longer is no evidence of a late
  /// payment, and stamping it last would let its figure outrank the day's
  /// later ones, so it keeps rule 2. The import's duplicate checks compare
  /// two copies of one alert by arrival time while either carries the stamp
  /// (FinanceProvider.addImported).
  static DateTime resolveDateTime(String body, DateTime smsDate) {
    final m = _bodyDateMatch(body, smsDate);
    if (m == null) return smsDate;
    final date = _parseDate(m.group(1) ?? m.group(2)!)!;
    final tod = _bodyTimeOfDay(body, m);
    if (tod != null) return DateTime(date.year, date.month, date.day).add(tod);
    if (_dayNumber(date) < _dayNumber(smsDate) &&
        smsDate.isBefore(
          DateTime(date.year, date.month, date.day + 1).add(_endOfDayReach),
        )) {
      return DateTime(date.year, date.month, date.day, 23, 59, 59, 999);
    }
    return DateTime(
      date.year,
      date.month,
      date.day,
      smsDate.hour,
      smsDate.minute,
      smsDate.second,
    );
  }

  /// Whether [d] is rule 3's end-of-day stamp ([resolveDateTime]): a body
  /// date with no clock time, for an alert that arrived just after that day
  /// ended. No
  /// clock time read from a body or reported by the phone carries 999
  /// milliseconds at 23:59:59 by design, so the stamp tells itself apart.
  static bool isEndOfDayStamp(DateTime d) =>
      d.hour == 23 &&
      d.minute == 59 &&
      d.second == 59 &&
      d.millisecond == 999 &&
      d.microsecond == 0;

  /// Re-stamps a stored transaction date with the clock time its original SMS
  /// body carried, or null when the body states none. Used to backfill history
  /// imported before timestamps were recorded — the SMS arrival time is not
  /// stored anywhere, but a body time can still be recovered. Reads the body
  /// as v2.3.3 did, the rule that one-time backfill was written against.
  static DateTime? dateWithBodyTime(DateTime date, String body) {
    final m = _dateReV233.firstMatch(body);
    final tod = _bodyTimeOfDayV233(body, near: m?.end);
    if (tod == null) return null;
    return DateTime(date.year, date.month, date.day).add(tod);
  }

  /// [resolveDateTime] exactly as v2.3.3 worked it out, from frozen copies
  /// of every pattern and helper it read. Kept ONLY to recognise alerts that
  /// v2.3.3 and earlier imported: their rows carry this date and no arrival
  /// time ([Tx.receivedAt]), so a rescan finds them by it
  /// ([ParsedTxn.legacyDate], FinanceProvider.addImported). Never change
  /// these copies.
  static DateTime resolveDateTimeV233(String body, DateTime smsDate) {
    final m = _dateReV233.firstMatch(body);
    final raw = m == null ? null : (m.group(1) ?? m.group(2));
    final date = raw == null ? null : _parseDateV233(raw);
    if (date == null) return smsDate;
    if (DateTime(
      date.year,
      date.month,
      date.day,
    ).isAfter(smsDate.add(const Duration(days: 1)))) {
      return smsDate;
    }
    final tod = _bodyTimeOfDayV233(body, near: m!.end);
    if (tod != null) return DateTime(date.year, date.month, date.day).add(tod);
    return DateTime(
      date.year,
      date.month,
      date.day,
      smsDate.hour,
      smsDate.minute,
      smsDate.second,
    );
  }

  static final List<DateFormat> _dateFormatsV233 = [
    DateFormat('dd-MM-yy'),
    DateFormat('dd-MM-yyyy'),
    DateFormat('dd/MM/yy'),
    DateFormat('dd/MM/yyyy'),
    DateFormat('dd-MMM-yy'),
    DateFormat('dd-MMM-yyyy'),
    DateFormat('ddMMMyy'),
  ];

  static final RegExp _dateReV233 = RegExp(
    r'\bon\s+(\d{1,2}[-/][A-Za-z0-9]{1,3}[-/]\d{2,4}|\d{1,2}[A-Za-z]{3}\d{2,4})'
    r'|\s(\d{2}[-/]\d{2}[-/]\d{4})\s+\d{1,2}:\d{2}:\d{2}',
    caseSensitive: false,
  );

  static final RegExp _timeReV233 = RegExp(
    r'\b(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?|hrs?)?',
    caseSensitive: false,
  );

  static String _padDayMonthV233(String raw) => raw.replaceFirstMapped(
    RegExp(r'^(\d{1,2})([-/])(\d{1,2})([-/])'),
    (m) => '${m[1]!.padLeft(2, '0')}${m[2]}${m[3]!.padLeft(2, '0')}${m[4]}',
  );

  static DateTime? _parseDateV233(String raw) {
    final padded = _padDayMonthV233(raw);
    for (final f in _dateFormatsV233) {
      try {
        final d = f.parseLoose(padded);
        if (d.year > 2000 && d.year < 2100) return d;
      } catch (_) {
        // try next format
      }
    }
    return null;
  }

  static Duration? _bodyTimeOfDayV233(String body, {int? near}) {
    Match? pick;
    for (final m in _timeReV233.allMatches(body)) {
      if (near != null && m.start >= near && m.start - near <= 20) {
        pick = m;
        break;
      }
      pick ??= m;
    }
    if (pick == null) return null;
    var hour = int.tryParse(pick.group(1)!);
    final minute = int.tryParse(pick.group(2)!);
    final second = int.tryParse(pick.group(3) ?? '') ?? 0;
    if (hour == null || minute == null) return null;
    final suffix = pick.group(4)?.toLowerCase().replaceAll('.', '');
    if (suffix == 'pm' && hour < 12) hour += 12;
    if (suffix == 'am' && hour == 12) hour = 0;
    if (hour > 23 || minute > 59 || second > 59) return null;
    return Duration(hours: hour, minutes: minute, seconds: second);
  }
}
