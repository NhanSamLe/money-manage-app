import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/labeled_field.dart';

import '../../core/ui/select_field.dart';

import '../../app/theme/moma_theme.dart';
import '../../core/icons.dart';
import '../../core/models.dart';
import '../../core/money/money.dart';
import '../../core/money/money_input.dart';
import '../../core/network/api_client.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart';
import '../../core/sheets.dart';
import '../../core/quick_parse.dart';
import '../../core/ui/moma_switch.dart';
import '../../core/widgets.dart' show showSnack;
import '../../core/bo/bo_assist.dart';
import '../classify/classify_page.dart' show suggestCategory;
import '../planning/debts_view.dart' show openDebt;
import '../transfers/transfers_data.dart';
import 'tx_attachments.dart';
import 'transactions_page.dart' show txKindLabel;
import '../../app/theme/palette.dart';

import 'package:material_symbols_icons/symbols.dart';

String _accountName(List<Account> accounts, String? id) {
  for (final a in accounts) {
    if (a.id == id) return a.name;
  }
  return '—';
}

class TxDetailSheet extends ConsumerStatefulWidget {
  const TxDetailSheet({super.key, required this.tx, required this.category});
  final MomaTx tx;
  final Category? category;
  @override
  ConsumerState<TxDetailSheet> createState() => _TxDetailSheetState();
}

class _TxDetailSheetState extends ConsumerState<TxDetailSheet> {
  late final FormRunner _run = FormRunner(setState);
  final _reason = TextEditingController(text: 'Nhập nhầm');
  bool _cancelling = false;
  final String _reverseId = ApiClient.newId();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _reverse() async {
    if (_reason.text.trim().isEmpty) {
      setState(() => _run.error = 'Cần nhập lý do.');
      return;
    }
    final tx = widget.tx;
    final ok = await _run.run(
      () => ref.read(apiProvider).command('TX_REVERSE', {
        'tx_id': tx.id,
        'reason': _reason.text.trim(),
        'expected_version': tx.version,
      }, commandId: _reverseId),
    );
    if (ok && mounted) {
      refreshPlanning(ref);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tx = widget.tx;
    final accounts = ref.watch(accountsProvider).value ?? <Account>[];
    final d = tx.effectiveAt;
    final rows = <(String, String)>[
      ('Loại', txKindLabel(tx.kind)),
      ('Tài khoản', _accountName(accounts, tx.accountId)),
      if (tx.toAccountId != null)
        ('Đến tài khoản', _accountName(accounts, tx.toAccountId)),
      if (widget.category != null) ('Danh mục', widget.category!.name),
      if (tx.fee > 0) ('Phí', formatVnd(tx.fee)),
      (
        'Thời gian',
        '${dateLabel(d)} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}',
      ),
      if ((tx.merchant ?? '').isNotEmpty) ('Nơi chi/thu', tx.merchant!),
      if ((tx.note ?? '').isNotEmpty) ('Ghi chú', tx.note!),
      if (tx.isVoid) ('Trạng thái', 'Đã hủy (còn lưu lịch sử)'),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          formatVnd(tx.amount),
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: context.pal.accentInk,
          ),
        ),
        const SizedBox(height: 8),
        for (final r in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 110,
                  child: Text(r.$1, style: TextStyle(color: context.pal.muted)),
                ),
                Expanded(child: Text(r.$2)),
              ],
            ),
          ),
        if (tx.debtLinked)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Giao dịch này thuộc một khoản công nợ nên chỉ sửa được ghi chú. '
              'Muốn sửa số tiền, hãy thao tác trong mục Công nợ.',
              style: TextStyle(color: context.pal.muted),
            ),
          ),
        if (_cancelling) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _reason,
            decoration: const InputDecoration(
              prefixIcon: Icon(Symbols.edit_note_rounded),
              labelText: 'Lý do hủy',
            ),
          ),
          BoChips(
            items: boCancelReasons,
            selected: _reason.text.trim(),
            onPick: (v) => setState(() => _reason.text = '$v'),
          ),
        ],
        FormError(_run.error),
        const SizedBox(height: 16),
        if (!tx.isVoid && tx.kind != 'OPENING')
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _run.busy
                      ? null
                      : () {
                          Navigator.pop(context);
                          showFormSheet<void>(
                            context,
                            (_) => TxEditSheet(tx: tx),
                          );
                        },
                  child: const Text('Sửa'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: MomaColors.expense,
                  ),
                  onPressed: _run.busy || tx.debtLinked
                      ? null
                      : (_cancelling
                            ? _reverse
                            : () => setState(() => _cancelling = true)),
                  child: Text(_cancelling ? 'Xác nhận hủy' : 'Hủy giao dịch'),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

enum TxEditKind { expense, income, transfer }

/// Full edit of one transaction. Ledger paths:
/// - category / merchant / note only: TX_ANNOTATE (same transaction, also classifies "chưa phân loại" in place);
/// - kind, amount, account, date or time: TX_CORRECT (the old one is cancelled, history kept, a new one is posted);
/// - an automatic own-account transfer that is really a purchase or an income ("Đây không phải chuyển khoản"):
///   POST /transfers/:pair/undo {as: …} splits it back and categorises the kept side in one step (migration 027).
/// Debt-linked transactions only take a note here; their money is edited in Công nợ.
class TxEditSheet extends ConsumerStatefulWidget {
  const TxEditSheet({super.key, required this.tx});
  final MomaTx tx;
  @override
  ConsumerState<TxEditSheet> createState() => _TxEditSheetState();
}

class _TxEditSheetState extends ConsumerState<TxEditSheet> {
  late final FormRunner _run = FormRunner(setState);
  late final TextEditingController _amount = TextEditingController(
    text: formatVnd(widget.tx.amount).replaceAll(' ₫', ''),
  );
  late final TextEditingController _note = TextEditingController(
    text: widget.tx.note ?? '',
  );
  late final TextEditingController _merchant = TextEditingController(
    text: widget.tx.merchant ?? '',
  );
  late TxEditKind _kind = kindOf(widget.tx);
  late String? _accountId = widget.tx.accountId;
  late String? _toAccountId = widget.tx.toAccountId;
  late String? _categoryId = widget.tx.categoryId;
  late DateTime _when = widget.tx.effectiveAt.toLocal();
  bool _dropOther = false;
  bool _touched = false;
  String? _suggestedId;
  final String _id = ApiClient.newId();
  final _marks = BoMarks();
  BoHistory _history = BoHistory();

  /// "Bơ điền giúp" on an edit: one sentence corrects any field ("hôm qua 65k quán Highlands").
  void _applyBo(BoFill r, BoForm form, {required bool fromPhoto}) {
    final cats = ref.read(categoriesProvider).value ?? <Category>[];
    setState(() {
      if (_full && !_locked) {
        final amount = r.get<int>('amount');
        if (amount != null) {
          _amount.text = formatVnd(amount).replaceAll(' ₫', '');
          boMarkFrom(_marks, r, 'amount', label: (v) => formatVnd(v as int));
        }
        final acc = r.get<String>(form == BoForm.transfer ? 'from_account_id' : 'account_id');
        if (acc != null) {
          _accountId = acc;
          _marks.guess('account', boReason(r, 'account'), confidence: 0.9);
        }
        final to = r.get<String>('to_account_id');
        if (to != null && _kind == TxEditKind.transfer) _toAccountId = to;
        final date = DateTime.tryParse(r.get<String>('date') ?? '');
        final time = r.get<String>('time')?.split(':');
        if (date != null || time != null) {
          final d = date ?? _when;
          _when = DateTime(
            d.year,
            d.month,
            d.day,
            time == null ? _when.hour : int.parse(time[0]),
            time == null ? _when.minute : int.parse(time[1]),
          );
          _marks.guess('date', boReason(r, 'date'), confidence: 0.9);
        }
      }
      final cat = r.get<String>('category_id');
      if (_full && cat != null && _kind != TxEditKind.transfer && cats.any((c) => c.id == cat)) {
        _categoryId = cat;
        boMarkFrom(_marks, r, 'category_id', markAs: 'category', label: (v) => cats.where((c) => c.id == v).firstOrNull?.name ?? '');
      }
      final merchant = r.get<String>('merchant');
      if (merchant != null) {
        _merchant.text = merchant;
        boMarkFrom(_marks, r, 'merchant');
      }
      final note = r.get<String>('note');
      if (note != null && note.isNotEmpty) {
        _note.text = note;
        boMarkFrom(_marks, r, 'note');
      }
      _touched = true;
    });
  }

  static const _fullKinds = {
    'INCOME',
    'EXPENSE',
    'UNKNOWN_DEBIT',
    'UNKNOWN_CREDIT',
    'TRANSFER',
  };

  static TxEditKind kindOf(MomaTx t) => t.kind == 'TRANSFER'
      ? TxEditKind.transfer
      : (t.isIncome ? TxEditKind.income : TxEditKind.expense);

  MomaTx get tx => widget.tx;

  /// Everything editable (kind, money, account, time, category) unless the money belongs to a debt.
  bool get _full => !tx.debtLinked && _fullKinds.contains(tx.kind);

  /// A paired transfer or a merge result: amount, account and date come from the bank (undo with "Tách ra").
  bool get _locked => tx.pairId != null || tx.mergeId != null;

  @override
  void initState() {
    super.initState();
    _amount.addListener(_changed);
    _note.addListener(_changed);
    _merchant.addListener(_changed);
    if (_full && tx.kind != 'TRANSFER') _suggest();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final h = await boHistoryOf(ref);
      if (mounted) setState(() => _history = h);
    });
  }

  void _changed() => setState(() => _touched = true);

  @override
  void dispose() {
    _marks.dispose();
    _amount.dispose();
    _note.dispose();
    _merchant.dispose();
    super.dispose();
  }

  /// One AI chip from the note / merchant (server classifier; offline: local keywords).
  Future<void> _suggest() async {
    final text = '${tx.merchant ?? ''} ${tx.note ?? ''}'.trim();
    if (text.isEmpty) return;
    final income = _kind == TxEditKind.income;
    final s = await suggestCategory(
      ref.read(apiProvider),
      text,
      income: income,
      amount: tx.amount,
    );
    final type = income ? 'INCOME' : 'EXPENSE';
    final cats = ref.read(categoriesProvider).value ?? <Category>[];
    String? id;
    if (s != null && cats.any((c) => c.id == s.categoryId && c.type == type)) {
      id = s.categoryId;
    } else {
      final q = parseQuickText(text);
      id = cats
          .where((c) => c.name == q.categoryName && c.type == type)
          .firstOrNull
          ?.id;
    }
    if (mounted && id != null && id != _categoryId) {
      setState(() => _suggestedId = id);
    }
  }

  // ---------------------------------------------------------------- validation
  int? get _amountValue => parseVndInput(_amount.text);

  String? get _amountError {
    final a = _amountValue;
    return a == null || a <= 0 ? 'Nhập số tiền lớn hơn 0' : null;
  }

  String? get _accountError => _accountId == null ? 'Chọn tài khoản' : null;

  String? get _toAccountError {
    if (_kind != TxEditKind.transfer) return null;
    if (_toAccountId == null) return 'Chọn tài khoản nhận';
    if (_toAccountId == _accountId) {
      return 'Tài khoản nhận phải khác tài khoản chuyển';
    }
    return null;
  }

  /// Side kept when an automatic transfer is split back, or why it cannot be.
  (String?, String?) _unpairPlan(TransferPair pair) {
    if (_kind == TxEditKind.expense) {
      return pair.out != null
          ? ('out', null)
          : (null, 'Khoản này chỉ có tiền vào, hãy chọn Thu nhập');
    }
    return pair.inLeg != null
        ? ('in', null)
        : (null, 'Khoản này chỉ có tiền ra, hãy chọn Chi tiêu');
  }

  bool _moneyChanged() {
    final a = _amountValue ?? -1;
    return kindOf(tx) != _kind ||
        a != tx.amount ||
        _accountId != tx.accountId ||
        (_kind == TxEditKind.transfer && _toAccountId != tx.toAccountId) ||
        !_sameMinute(_when, tx.effectiveAt.toLocal());
  }

  static bool _sameMinute(DateTime a, DateTime b) =>
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day &&
      a.hour == b.hour &&
      a.minute == b.minute;

  bool get _anyChange =>
      _touched ||
      _kind != kindOf(tx) ||
      _categoryId != tx.categoryId ||
      _accountId != tx.accountId ||
      _toAccountId != tx.toAccountId ||
      !_sameMinute(_when, tx.effectiveAt.toLocal());

  String _replacementKind() => switch (_kind) {
    TxEditKind.transfer => 'TRANSFER',
    TxEditKind.income => _categoryId == null ? 'UNKNOWN_CREDIT' : 'INCOME',
    TxEditKind.expense => _categoryId == null ? 'UNKNOWN_DEBIT' : 'EXPENSE',
  };

  String _message(ApiException e) => switch (e.code) {
    'SPLIT_LINKED' => 'Hóa đơn này đã chia tiền cho người khác. Hãy hoàn tác chia tiền trong chi tiết giao dịch rồi sửa.',
    'DEBT_LINKED' =>
      'Giao dịch thuộc một khoản công nợ. Hãy sửa số tiền trong mục Công nợ.',
    'CATEGORY_MISMATCH' => 'Danh mục không hợp với loại giao dịch.',
    'VERSION_CONFLICT' =>
      'Giao dịch vừa được thay đổi ở nơi khác. Hãy mở lại rồi sửa.',
    _ => e.message,
  };

  Future<void> _save(TransferPair? pair) async {
    final note = _note.text.trim();
    final merchant = _merchant.text.trim();
    final unpair =
        pair != null &&
        pair.isPaired &&
        pair.canUndo &&
        _kind != TxEditKind.transfer;
    final ok = await _run.run(() async {
      final api = ref.read(apiProvider);
      try {
        if (unpair) {
          final keep = _unpairPlan(pair).$1!;
          await api.post('/transfers/${pair.id}/undo', {
            'as': {
              'keep': keep,
              'category_id': ?_categoryId,
              if (merchant.isNotEmpty) 'merchant': merchant,
              'note': note,
              if (!pair.oneLeg) 'drop_other': _dropOther,
            },
          });
        } else if (_full && _moneyChanged()) {
          await api.command('TX_CORRECT', {
            'tx_id': tx.id,
            'reason': 'Sửa trên ứng dụng',
            'expected_version': tx.version,
            'replacement': {
              'kind': _replacementKind(),
              'account_id': _accountId,
              'amount': '${_amountValue!}',
              'effective_at': _when.toUtc().toIso8601String(),
              if (_kind == TxEditKind.transfer) 'to_account_id': _toAccountId,
              if (_kind != TxEditKind.transfer) 'category_id': ?_categoryId,
              if (note.isNotEmpty) 'note': note,
              if (merchant.isNotEmpty) 'merchant': merchant,
            },
          }, commandId: _id);
        } else {
          await api.command('TX_ANNOTATE', {
            'tx_id': tx.id,
            'expected_version': tx.version,
            'note': note,
            if (merchant.isNotEmpty) 'merchant': merchant,
            if (_full &&
                _kind != TxEditKind.transfer &&
                _categoryId != null &&
                _categoryId != tx.categoryId)
              'category_id': _categoryId,
          }, commandId: _id);
        }
      } on ApiException catch (e) {
        throw ApiException(e.code, _message(e), retryable: e.retryable);
      }
    });
    if (ok && mounted) {
      if (unpair) {
        ref.invalidate(transferPairForTxProvider);
        ref.invalidate(transferSuggestionsProvider);
      }
      refreshPlanning(ref);
      refreshAll(ref);
      Navigator.pop(context);
      showSnack(
        context,
        unpair ? 'Đã tách và lưu thành khoản riêng.' : 'Đã lưu thay đổi.',
      );
    }
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_when),
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (t != null) {
      setState(
        () => _when = DateTime(
          _when.year,
          _when.month,
          _when.day,
          t.hour,
          t.minute,
        ),
      );
    }
  }

  // ---------------------------------------------------------------- UI
  Widget _fieldError(String? e) => e == null || !_touchedValidation
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 6, left: 4),
          child: Text(
            e,
            style: const TextStyle(
              fontSize: 12,
              color: MomaColors.expense,
              fontWeight: FontWeight.w600,
            ),
          ),
        );

  bool get _touchedValidation => _anyChange;

  Widget _info(IconData icon, String title, List<String> lines) {
    final pal = context.pal;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pal.tintSoft,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: pal.accentInk, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: pal.ink,
                  ),
                ),
                for (final l in lines) ...[
                  const SizedBox(height: 4),
                  Text(
                    l,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: pal.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final accounts = ref.watch(accountsProvider).value ?? <Account>[];
    final pair = tx.kind == 'TRANSFER'
        ? ref.watch(transferPairForTxProvider(tx.id)).value
        : null;
    final unpairing =
        pair != null &&
        pair.isPaired &&
        pair.canUndo &&
        _kind != TxEditKind.transfer;
    final plan = unpairing ? _unpairPlan(pair) : (null, null);
    final type = _kind == TxEditKind.income ? 'INCOME' : 'EXPENSE';
    final cats = (ref.watch(categoriesProvider).value ?? <Category>[])
        .where((c) => c.type == type)
        .toList();
    final suggested = cats.where((c) => c.id == _suggestedId).firstOrNull;
    final valid = !_full
        ? true
        : unpairing
        ? plan.$2 == null
        : _amountError == null &&
              _accountError == null &&
              _toAccountError == null;
    final canSave = !_run.busy && _anyChange && valid;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Sửa giao dịch',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        BoSentenceBar(
          form: _kind == TxEditKind.transfer
              ? BoForm.transfer
              : _kind == TxEditKind.income
              ? BoForm.txIncome
              : BoForm.txExpense,
          onFill: _applyBo,
          photo: _full && !_locked && _kind == TxEditKind.expense,
          // ui-guard-allow: example of what the owner may say (ⓘ dialog only)
          example: 'hôm qua 65k ở Highlands',
        ),
        const SizedBox(height: 12),
        if (tx.debtLinked) ...[
          _info(Symbols.handshake_rounded, 'Khoản thuộc công nợ', const [
            'Ở đây chỉ sửa được ghi chú và nơi chi/thu.',
            'Số tiền, người và hạn trả sửa trong Công nợ.',
          ]),
          if (tx.debtId != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(context);
                openDebt(context, tx.debtId!);
              },
              icon: const Icon(Symbols.open_in_new_rounded),
              label: const Text('Mở khoản nợ'),
            ),
          ],
          const SizedBox(height: 12),
        ] else if (!_full) ...[
          _info(Symbols.info_rounded, 'Khoản điều chỉnh số dư', const [
            'Ở đây chỉ sửa được ghi chú và nơi chi/thu.',
            'Số dư tài khoản sửa trong mục Tài khoản.',
          ]),
          const SizedBox(height: 12),
        ],
        if (_full) ...[
          if (tx.mergeId == null)
            PillTabs<TxEditKind>(
              segments: const [
                ButtonSegment(
                  value: TxEditKind.expense,
                  label: Text('Chi tiêu'),
                ),
                ButtonSegment(
                  value: TxEditKind.income,
                  label: Text('Thu nhập'),
                ),
                ButtonSegment(
                  value: TxEditKind.transfer,
                  label: Text('Chuyển khoản'),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() {
                _kind = s.first;
                _categoryId = null;
                _suggestedId = null;
                if (_kind != TxEditKind.transfer) _suggest();
              }),
            ),
          const SizedBox(height: 14),
          if (unpairing) ...[
            _info(Symbols.call_split_rounded, 'Đây không phải chuyển khoản', [
              'MoMa đã tự ghép khoản này từ thông báo.',
              'Lưu sẽ tách lại thành khoản ${_kind == TxEditKind.expense ? 'chi' : 'thu'} riêng.',
              if (plan.$1 == 'out' && pair.out != null)
                'Giữ: ${pair.out!.accountName} ${formatVnd(pair.out!.amount)}',
              if (plan.$1 == 'in' && pair.inLeg != null)
                'Giữ: ${pair.inLeg!.accountName} ${formatVnd(pair.inLeg!.amount)}',
            ]),
            _fieldError(plan.$2),
            if (!pair.oneLeg && plan.$2 == null) ...[
              const SizedBox(height: 12),
              Text(
                plan.$1 == 'out'
                    ? 'Khoản tiền vào ${pair.inLeg!.accountName}'
                    : 'Khoản tiền ra ${pair.out!.accountName}',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 8),
              PillTabs<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Giữ lại')),
                  ButtonSegment(value: true, label: Text('Bỏ, là bản trùng')),
                ],
                selected: {_dropOther},
                onSelectionChanged: (s) => setState(() => _dropOther = s.first),
              ),
              const SizedBox(height: 4),
              Text(
                'Chọn "Bỏ" khi đó chỉ là thông báo của ví cho cùng một lần trả tiền.',
                style: TextStyle(fontSize: 12, color: pal.muted),
              ),
            ],
            const SizedBox(height: 14),
          ] else if (_locked) ...[
            // AUTO-04: built from the bank's own records; the server refuses a replacement (TX_CORRECT).
            _info(
              Symbols.lock_rounded,
              tx.mergeId != null ? 'Khoản đã gộp' : 'Chuyển khoản MoMa đã ghép',
              const [
                'Số tiền, tài khoản và ngày lấy từ ngân hàng.',
                'Muốn sửa, bấm Tách ra ở trang chi tiết.',
              ],
            ),
            const SizedBox(height: 14),
          ] else ...[
            BoField(
              marks: _marks,
              field: 'amount',
              onAlternative: (v) => setState(() {
                _amount.text = formatVnd(v as int).replaceAll(' ₫', '');
                _marks.clear('amount');
              }),
              child: MoneyField(controller: _amount, onChanged: (_) => _marks.clear('amount')),
            ),
            _fieldError(_amountError),
            const SizedBox(height: 12),
            PickField<String>(
              isExpanded: true,
              initialValue: _accountId,
              decoration: InputDecoration(
                labelText: _kind == TxEditKind.transfer
                    ? 'Từ tài khoản'
                    : 'Tài khoản',
                hintText: 'Chọn tài khoản',
              ),
              items: [
                for (final a in accounts)
                  DropdownMenuItem(value: a.id, child: Text(a.name)),
              ],
              onChanged: (v) => setState(() => _accountId = v),
            ),
            _fieldError(_accountError),
            if (_kind == TxEditKind.transfer) ...[
              const SizedBox(height: 12),
              PickField<String>(
                isExpanded: true,
                initialValue: _toAccountId,
                decoration: const InputDecoration(
                  labelText: 'Đến tài khoản',
                  hintText: 'Chọn tài khoản nhận',
                ),
                items: [
                  for (final a in accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: (v) => setState(() => _toAccountId = v),
              ),
              _fieldError(_toAccountError),
            ],
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: DateField(
                    label: 'Ngày',
                    value: _when,
                    firstDate: DateTime(2000),
                    lastDate: DateTime.now().add(const Duration(days: 1)),
                    onChanged: (d) {
                      if (d == null) return;
                      setState(
                        () => _when = DateTime(
                          d.year,
                          d.month,
                          d.day,
                          _when.hour,
                          _when.minute,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Giờ',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        key: const ValueKey('edit-time'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: _pickTime,
                        icon: const Icon(Symbols.schedule_rounded),
                        label: Text(
                          '${_when.hour.toString().padLeft(2, '0')}:${_when.minute.toString().padLeft(2, '0')}',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          if (_kind != TxEditKind.transfer) ...[
            const Text(
              'Danh mục',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            if (suggested != null && _categoryId != suggested.id) ...[
              ActionChip(
                key: const ValueKey('ai-suggestion'),
                avatar: Icon(
                  Symbols.auto_awesome_rounded,
                  color: pal.accentInk,
                ),
                label: Text('Gợi ý: ${suggested.name}'),
                onPressed: () => setState(() => _categoryId = suggested.id),
              ),
              const SizedBox(height: 8),
            ],
            BoField(
              marks: _marks,
              field: 'category',
              onAlternative: (v) => setState(() {
                _categoryId = v as String;
                _marks.clear('category');
              }),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in cats)
                    ChoiceChip(
                      avatar: Icon(categoryIcon(c.icon), size: 18),
                      label: Text(c.name),
                      selected: _categoryId == c.id,
                      onSelected: (_) => setState(() {
                        _categoryId = c.id;
                        _marks.clear('category');
                      }),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
        ],
        BoField(
          marks: _marks,
          field: 'merchant',
          child: LabeledField(
            label: 'Nơi chi/thu',
            hint: 'Nhập nơi chi hoặc thu',
            controller: _merchant,
            onChanged: (_) => _marks.clear('merchant'),
          ),
        ),
        BoChips(
          items: [
            for (final m in _history.merchants(income: _kind == TxEditKind.income))
              BoAlt(m, m),
          ],
          selected: _merchant.text.trim(),
          onPick: (v) => setState(() => _merchant.text = '$v'),
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'note',
          child: LabeledField(
            label: 'Ghi chú',
            hint: 'Nhập ghi chú',
            controller: _note,
            onChanged: (_) => _marks.clear('note'),
          ),
        ),
        if (!tx.isVoid && !unpairing) TxAttachmentsSection(txId: tx.id),
        FormError(_run.error),
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('save-edit'),
          onPressed: canSave ? () => _save(pair) : null,
          child: Text(_run.busy ? 'Đang lưu...' : 'Lưu thay đổi'),
        ),
        if (_full && !unpairing && _moneyChanged() && valid) ...[
          const SizedBox(height: 8),
          Text(
            'Giao dịch cũ được hủy (còn lưu lịch sử) và thay bằng giao dịch mới.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: pal.muted),
          ),
        ],
      ],
    );
  }
}
