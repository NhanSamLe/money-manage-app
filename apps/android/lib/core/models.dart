import 'money/money.dart';

class Account {
  Account({
    required this.id,
    required this.kind,
    required this.institution,
    required this.name,
    required this.last4,
    required this.balance,
    required this.version,
  });
  factory Account.fromJson(Map<String, dynamic> j) => Account(
    version: j['version'] as int,
    id: j['id'] as String,
    kind: j['kind'] as String,
    institution: j['institution'] as String,
    name: j['name'] as String,
    last4: j['last4'] as String?,
    balance: j['balance'] == null ? null : parseVnd(j['balance'] as String),
  );
  final String id;
  final String kind;
  final String institution;
  final String name;
  final String? last4;
  final int version;

  /// Null means the baseline is unknown: the UI must show "chưa biết", never 0.
  final int? balance;
  bool get isCard => kind == 'CREDIT_CARD';

  /// Same account with [balance] replaced (offline: balance including transactions still in the outbox).
  Account withBalance(int? balance) => Account(
    id: id,
    kind: kind,
    institution: institution,
    name: name,
    last4: last4,
    balance: balance,
    version: version,
  );
}

class Category {
  Category({
    required this.id,
    required this.type,
    required this.name,
    required this.icon,
    required this.version,
    required this.parentId,
  });
  factory Category.fromJson(Map<String, dynamic> j) => Category(
    version: (j['version'] as int?) ?? 1,
    parentId: j['parent_id'] as String?,
    id: j['id'] as String,
    type: j['type'] as String,
    name: j['name'] as String,
    icon: j['icon'] as String?,
  );
  final String id;
  final String type;
  final String name;
  final String? icon;
  final int version;
  final String? parentId;
}

class MomaTx {
  MomaTx({
    required this.id,
    required this.kind,
    required this.status,
    required this.effectiveAt,
    required this.amount,
    required this.fee,
    required this.accountId,
    required this.toAccountId,
    required this.categoryId,
    required this.merchant,
    required this.note,
    required this.version,
    required this.rawEffectiveAt,
    required this.relatedTxId,
    required this.debtLinked,
    this.source = 'MANUAL',
    this.debtId,
    this.pending = false,
    this.ai,
    this.pairId,
    this.mergeId,
    this.flow,
    this.excluded = false,
  });
  factory MomaTx.fromJson(Map<String, dynamic> j) => MomaTx(
    ai: j['ai'] is Map
        ? TxAi.fromJson((j['ai'] as Map).cast<String, dynamic>())
        : null,
    pairId: j['pair_id'] as String?,
    mergeId: j['merge_id'] as String?,
    flow: j['flow'] as String?,
    excluded: j['excluded'] == true,
    rawEffectiveAt: j['effective_at'] as String,
    relatedTxId: j['related_tx_id'] as String?,
    debtLinked: (j['debt_linked'] as bool?) ?? false,
    debtId: j['debt_id'] as String?,
    source: (j['source'] as String?) ?? 'MANUAL',
    id: j['id'] as String,
    kind: j['kind'] as String,
    status: j['status'] as String,
    effectiveAt: DateTime.parse(j['effective_at'] as String).toLocal(),
    amount: parseVnd((j['amount'] ?? '0') as String),
    fee: parseVnd((j['fee'] ?? '0') as String),
    accountId: j['account_id'] as String?,
    toAccountId: j['to_account_id'] as String?,
    categoryId: j['category_id'] as String?,
    merchant: j['merchant'] as String?,
    note: j['note'] as String?,
    version: j['version'] as int,
  );
  final String id;
  final String kind;
  final String status;
  final DateTime effectiveAt;
  final int amount;
  final int fee;
  final String? accountId;
  final String? toAccountId;
  final String? categoryId;
  final String? merchant;
  final String? note;
  final int version;

  /// Exact server timestamp string; needed to build the next-page cursor without re-formatting.
  final String rawEffectiveAt;
  final String? relatedTxId;

  /// Debt repayments/origins can only be corrected from the debt screen.
  final bool debtLinked;

  /// The debt this LOAN_* / write-off transaction belongs to (migration 014; null on older servers).
  final String? debtId;

  /// Where the entry came from: MANUAL, BANK, AI, NOTIFICATION, IMPORT, RECURRING or SYSTEM (older servers: MANUAL).
  final String source;

  /// Saved on this phone while offline and still waiting in the outbox (not on the server yet).
  final bool pending;

  /// Automatic categorization (migration 015; null on older servers or when never classified).
  final TxAi? ai;

  /// The automatic / accepted own-account transfer this transaction is (migration 030): undo with "Tách ra", never
  /// a plain cancel (the server refuses it with TRANSFER_PAIRED).
  final String? pairId;

  /// The merge that kept this transaction (one payment seen twice): undo with "Tách ra" (SAME_PAYMENT_MERGED).
  final String? mergeId;

  /// 'in' / 'out' for adjustments and opening balances (their amount is unsigned).
  final String? flow;

  /// Left out of income / spending by the owner ("Không tính vào thu chi"); the balance still has it.
  final bool excluded;

  bool get isVoid => status == 'VOID';

  /// Recorded by MoMa itself (bank feed or a bank notification on the phone): the money really moved.
  bool get isAutoCaptured => source == 'BANK' || source == 'NOTIFICATION';
  bool get isIncome => kind == 'INCOME' || kind == 'UNKNOWN_CREDIT';
  bool get isExpense => kind == 'EXPENSE' || kind == 'UNKNOWN_DEBIT';
  bool get isUnknown => kind == 'UNKNOWN_DEBIT' || kind == 'UNKNOWN_CREDIT';

  /// The category was set by the classifier and the owner has not changed it ("AI đã phân loại · Sửa").
  bool get aiApplied => ai?.status == 'APPLIED';

  /// The classifier was not sure: the owner should pick (one tap).
  bool get needsCategory => !isVoid && ai?.status == 'SUGGESTED';
}

/// What the classifier decided for one transaction (status APPLIED | SUGGESTED | CONFIRMED | CORRECTED).
class TxAi {
  const TxAi({
    required this.status,
    required this.method,
    this.categoryId,
    this.confidence = 0,
    this.merchant,
  });
  factory TxAi.fromJson(Map<String, dynamic> j) => TxAi(
    status: '${j['status'] ?? ''}',
    method: '${j['method'] ?? ''}',
    categoryId: j['category_id'] as String?,
    confidence: (j['confidence'] is num)
        ? (j['confidence'] as num).toDouble()
        : double.tryParse('${j['confidence']}') ?? 0,
    merchant: j['merchant'] as String?,
  );
  final String status;
  final String method;
  final String? categoryId;
  final double confidence;
  final String? merchant;

  /// Short Vietnamese label of how it was decided.
  String get methodLabel => switch (method) {
    'MEMORY' => 'theo thói quen của bạn',
    'HISTORY' => 'theo giao dịch trước',
    'DICTIONARY' => 'theo tên cửa hàng',
    'AI' => 'Trợ lý tài chính',
    _ => '',
  };
}

class CategorySpend {
  CategorySpend({
    required this.name,
    required this.icon,
    required this.amount,
    this.categoryId,
    this.unclassified = false,
  });
  factory CategorySpend.fromJson(Map<String, dynamic> j) => CategorySpend(
    name: j['name'] as String,
    icon: j['icon'] as String?,
    amount: parseVnd(j['amount'] as String),
    categoryId: j['category_id'] as String?,
    unclassified: j['unclassified'] == true,
  );
  final String name;
  final String? icon;
  final int amount;
  final String? categoryId;

  /// Money-out not classified yet (server bucket "Chưa phân loại", migration 028).
  final bool unclassified;
}

class Summary {
  Summary({
    required this.income,
    required this.expense,
    required this.netWorth,
    required this.unknownBaselines,
    required this.byCategory,
    this.unclassifiedExpense = 0,
    this.unclassifiedExpenseCount = 0,
    this.unclassifiedIncome = 0,
    this.unclassifiedIncomeCount = 0,
  });
  factory Summary.fromJson(Map<String, dynamic> j) => Summary(
    income: parseVnd(j['income'] as String),
    expense: parseVnd(j['expense'] as String),
    netWorth: parseVnd(j['net_worth'] as String),
    unknownBaselines: j['accounts_unknown_baseline'] as int,
    byCategory: (j['expense_by_category'] as List<dynamic>)
        .map((e) => CategorySpend.fromJson(e as Map<String, dynamic>))
        .toList(),
    unclassifiedExpense: _vndOrZero(j['unclassified_expense']),
    unclassifiedExpenseCount:
        (j['unclassified_expense_count'] as num?)?.toInt() ?? 0,
    unclassifiedIncome: _vndOrZero(j['unclassified_income']),
    unclassifiedIncomeCount:
        (j['unclassified_income_count'] as num?)?.toInt() ?? 0,
  );
  static int _vndOrZero(Object? v) => v is String ? parseVnd(v) : 0;
  final int income;

  /// All money-out of the period, unclassified included (migration 028).
  final int expense;
  final int netWorth;

  /// Part of [expense] / [income] not classified yet, and how many transactions.
  final int unclassifiedExpense;
  final int unclassifiedExpenseCount;
  final int unclassifiedIncome;
  final int unclassifiedIncomeCount;

  /// Accounts whose opening balance is unknown; net worth excludes them and the UI must say so.
  final int unknownBaselines;
  final List<CategorySpend> byCategory;
}
