import 'package:material_ui/material_ui.dart';

import '../../core/ui/labeled_field.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme/moma_theme.dart';
import '../../core/icons.dart';
import '../../core/models.dart';
import '../../core/money/money.dart';
import '../../core/money/money_input.dart';
import '../../core/network/api_client.dart';
import '../../core/outbox.dart';
import '../../core/providers.dart';
import '../../core/quick_parse.dart';
import '../../core/ui/select_field.dart';
import '../../core/widgets.dart';

import 'package:material_symbols_icons/symbols.dart';

import 'dart:async';

import '../../core/ui/moma_switch.dart';
import '../classify/classify_page.dart' show suggestCategory;
import '../../core/quick_defaults.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/sheets.dart' show dateLabel;
import '../../app/theme/palette.dart';
import '../../core/ui/text_format.dart';

enum _Kind { expense, income, transfer }

/// Manual quick entry. Intent only: the server decides the journal (no ledger logic here).
class QuickEntryPage extends ConsumerStatefulWidget {
  const QuickEntryPage({super.key});
  @override
  ConsumerState<QuickEntryPage> createState() => _QuickEntryPageState();
}

class _QuickEntryPageState extends ConsumerState<QuickEntryPage> {
  _Kind _kind = _Kind.expense;
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _accountId;
  String? _toAccountId;
  String? _categoryId;
  DateTime _when = DateTime.now();
  bool _datePicked = false;
  DateTime get _shownDate => _datePicked ? _when : DateTime.now();
  bool _busy = false;
  String? _error;

  /// One id per form instance: a retry after a lost response replays instead of double-posting.
  final String _commandId = ApiClient.newId();

  // Category suggested from the note while typing (debounced); cleared as soon as the owner picks one.
  Timer? _suggestTimer;
  bool _aiPicked = false;
  String? _aiReason;
  int _suggestSeq = 0;

  // "Bơ điền giúp": which fields Bơ filled (tag + reason), the owner's history for defaults and chips.
  final _marks = BoMarks();
  BoHistory _history = BoHistory();
  bool _filling = false;

  @override
  void initState() {
    super.initState();
    _note.addListener(_noteChanged);
    _amount.addListener(_amountEdited);
    WidgetsBinding.instance.addPostFrameCallback((_) => _prefill());
  }

  /// The owner typed over a value Bơ filled: it is theirs now.
  void _amountEdited() {
    if (!_filling) _marks.clear('amount');
  }

  /// QE-01: account (and, when clear, category) the owner usually uses at this time of day (core/quick_defaults.dart).
  Future<void> _prefill() async {
    try {
      final accounts = await ref.read(accountsProvider.future);
      final recent = (await ref.read(transactionsProvider.future)).items;
      if (!mounted) return;
      final d = quickDefaults(
        recent: recent,
        accounts: accounts,
        income: _kind == _Kind.income,
      );
      final cats = ref.read(categoriesProvider).value ?? const <Category>[];
      final history = await boHistoryOf(ref);
      if (!mounted) return;
      setState(() {
        _history = history;
        if (_accountId == null && d.accountId != null) {
          _accountId = d.accountId;
          _marks.guess('account', 'Tài khoản bạn hay dùng vào giờ này');
        }
        if (_categoryId == null &&
            _kind != _Kind.transfer &&
            cats.any((c) => c.id == d.categoryId)) {
          _categoryId = d.categoryId;
          _aiPicked = true; // a description typed later may still replace it
          _aiReason = 'Hay dùng vào giờ này';
          _marks.guess('category', 'Loại bạn hay ghi vào giờ này');
        }
      });
    } catch (_) {
      // offline or nothing loaded yet: the owner picks as before
    }
  }

  void _noteChanged() {
    if (!_filling) _marks.clear('note');
    _suggestTimer?.cancel();
    final text = _note.text.trim();
    if (_kind == _Kind.transfer || text.length < 3) return;
    if (_categoryId != null && !_aiPicked) return; // the owner already chose
    _suggestTimer = Timer(
      const Duration(milliseconds: 700),
      () => _suggest(text),
    );
  }

  Future<void> _suggest(String text) async {
    final seq = ++_suggestSeq;
    final income = _kind == _Kind.income;
    final type = income ? 'INCOME' : 'EXPENSE';
    final cats = ref.read(categoriesProvider).value ?? <Category>[];
    String? id;
    String? reason;
    final s = await suggestCategory(
      ref.read(apiProvider),
      text,
      income: income,
      amount: parseVndInput(_amount.text),
    );
    if (s != null && cats.any((c) => c.id == s.categoryId && c.type == type)) {
      id = s.categoryId;
      reason = s.reason;
    } else {
      // Offline or nothing found on the server: the same local keywords as quick text.
      final q = parseQuickText(text);
      id = cats
          .where((c) => c.name == q.categoryName && c.type == type)
          .firstOrNull
          ?.id;
      reason = id == null ? null : 'Từ khóa trong ghi chú';
    }
    if (!mounted || seq != _suggestSeq || id == null) return;
    if (_categoryId != null && !_aiPicked) return;
    setState(() {
      _categoryId = id;
      _aiPicked = true;
      _aiReason = reason;
    });
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _note.removeListener(_noteChanged);
    _amount.removeListener(_amountEdited);
    _marks.dispose();
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _validateSelection() {
    if (_accountId == null) {
      return 'Chọn tài khoản.';
    }
    if (_kind != _Kind.transfer && _categoryId == null) {
      return 'Chọn danh mục.';
    }
    final badTarget = _toAccountId == null || _toAccountId == _accountId;
    if (_kind == _Kind.transfer && badTarget) {
      return 'Chọn tài khoản nhận khác tài khoản gửi.';
    }
    return null;
  }

  Future<void> _save() async {
    final amount = parseVndInput(_amount.text);
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Nhập số tiền hợp lệ.');
      return;
    }
    final problem = _validateSelection();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final payload = <String, dynamic>{
      'kind': switch (_kind) {
        _Kind.expense => 'EXPENSE',
        _Kind.income => 'INCOME',
        _Kind.transfer => 'TRANSFER',
      },
      'account_id': _accountId,
      'amount': amount.toString(),
      'effective_at': (_datePicked ? _when : DateTime.now())
          .toUtc()
          .toIso8601String(),
      if (_kind != _Kind.transfer) 'category_id': _categoryId,
      if (_kind == _Kind.transfer) 'to_account_id': _toAccountId,
      if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
    };
    try {
      await ref
          .read(apiProvider)
          .command('TX_CREATE', payload, commandId: _commandId);
      refreshAll(ref);
      if (mounted) {
        showSnack(context, 'Đã lưu giao dịch.');
        context.pop();
      }
    } on ApiException catch (e) {
      if (e.code == 'OFFLINE') {
        // Keep the exact command (same id) so it can be sent later without any risk of duplicates.
        final queued = await ref
            .read(outboxProvider.notifier)
            .add('TX_CREATE', payload, _commandId);
        if (mounted) {
          if (queued) {
            showSnack(
              context,
              'Đang offline: đã lưu, sẽ tự đồng bộ khi có mạng.',
            );
            context.pop();
          } else {
            await showErrorDialog(
              context,
              'Hàng đợi offline đã đầy. Hãy đồng bộ trước.',
            );
          }
        }
      } else if (mounted) {
        await showErrorDialog(context, e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Which form a sentence fills: the transfer tab stays a transfer; "lương 20tr" on the expense tab is an income.
  BoForm _formFor(String text) => _kind == _Kind.transfer
      ? BoForm.transfer
      : (_kind == _Kind.income || boIsIncome(text))
      ? BoForm.txIncome
      : BoForm.txExpense;

  /// Fills the form from one sentence or a receipt photo. Suggestion only: the owner reviews and taps Lưu.
  void _applyBo(BoFill r, BoForm form, {required bool fromPhoto}) {
    final cats = ref.read(categoriesProvider).value ?? <Category>[];
    String catName(Object id) =>
        cats.where((c) => c.id == id).firstOrNull?.name ?? '';
    final accs = ref.read(accountsProvider).value ?? <Account>[];
    String accName(Object id) =>
        accs.where((a) => a.id == id).firstOrNull?.name ?? '';
    setState(() {
      _filling = true;
      if (!fromPhoto) {
        _kind = switch (form) {
          BoForm.transfer => _Kind.transfer,
          BoForm.txIncome => _Kind.income,
          _ => _Kind.expense,
        };
      }
      final amount = r.get<int>('amount');
      if (amount != null) {
        _amount.text = formatVnd(amount).replaceAll(' ₫', '');
        boMarkFrom(_marks, r, 'amount', label: (v) => formatVnd(v as int));
      }
      final from = form == BoForm.transfer ? 'from_account_id' : 'account_id';
      final acc = r.get<String>(from);
      if (acc != null) {
        _accountId = acc;
        boMarkFrom(_marks, r, from, markAs: 'account', label: accName);
      }
      final to = r.get<String>('to_account_id');
      if (to != null) {
        _toAccountId = to;
        boMarkFrom(_marks, r, 'to_account_id', markAs: 'to_account', label: accName);
      }
      final cat = r.get<String>('category_id');
      if (cat != null && _kind != _Kind.transfer) {
        _categoryId = cat;
        _aiPicked = false; // from the owner's own sentence: a later note does not replace it
        _aiReason = null;
        boMarkFrom(_marks, r, 'category_id', markAs: 'category', label: catName);
      }
      final note = r.get<String>('note') ?? r.get<String>('merchant');
      if (note != null && note.isNotEmpty) {
        _note.text = note;
        boMarkFrom(_marks, r, r.fields.containsKey('note') ? 'note' : 'merchant', markAs: 'note');
      }
      final date = DateTime.tryParse(r.get<String>('date') ?? '');
      final time = r.get<String>('time');
      if (date != null || time != null) {
        final base = date ?? DateTime.now();
        final now = DateTime.now();
        final hm = time?.split(':');
        _when = DateTime(
          base.year,
          base.month,
          base.day,
          hm == null ? now.hour : int.parse(hm[0]),
          hm == null ? now.minute : int.parse(hm[1]),
        );
        _datePicked = true;
        boMarkFrom(_marks, r, date != null ? 'date' : 'time', markAs: 'date', label: (v) => dateLabel(DateTime.parse('$v')));
      }
      _error = null;
      _filling = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider);
    final categories = ref.watch(categoriesProvider);
    final type = _kind == _Kind.income ? 'INCOME' : 'EXPENSE';
    return Scaffold(
      appBar: AppBar(
        title: const Text('Thêm giao dịch'),
        leading: IconButton(
          icon: const Icon(Symbols.close_rounded),
          onPressed: () => context.pop(),
        ),
      ),
      body: accounts.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(
          error: e,
          onRetry: () => ref.invalidate(accountsProvider),
        ),
        data: (accs) {
          if (accs.isEmpty) {
            return const EmptyState(
              icon: Symbols.account_balance_wallet_rounded,
              title: 'Chưa có tài khoản',
              hint: 'Hãy thêm một tài khoản ở tab Tài khoản trước khi nhập giao dịch.',
            );
          }
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              BoSentenceBar(
                form: _formFor(''),
                formFor: _formFor,
                onFill: _applyBo,
                photo: true,
                // ui-guard-allow: example of what the owner may say (shown in the ⓘ dialog only)
                example: 'ăn trưa 65k bằng tiền mặt',
              ),
              const SizedBox(height: 16),
              PillTabs<_Kind>(
                segments: const [
                  ButtonSegment(value: _Kind.expense, label: Text('Chi tiêu')),
                  ButtonSegment(value: _Kind.income, label: Text('Thu nhập')),
                  ButtonSegment(value: _Kind.transfer, label: Text('Chuyển')),
                ],
                selected: {_kind},
                onSelectionChanged: (s) => setState(() {
                  _kind = s.first;
                  _categoryId = null;
                  _aiPicked = false;
                  _aiReason = null;
                  _marks.clear('category');
                }),
              ),
              const SizedBox(height: 20),
              BoField(
                marks: _marks,
                field: 'amount',
                onAlternative: (v) => setState(() {
                  _amount.text = formatVnd(v as int).replaceAll(' ₫', '');
                  _marks.clear('amount');
                }),
                child: TextField(
                  key: const ValueKey('qe-amount'),
                  controller: _amount,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    ThousandsFormatter(),
                  ],
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: context.pal.accentInk,
                  ),
                  decoration: const InputDecoration(
                    hintText: 'Nhập số tiền',
                    suffixText: '₫',
                  ),
                ),
              ),
              if (_kind != _Kind.transfer)
                BoChips(
                  items: [
                    for (final a in _history.amounts(
                      income: _kind == _Kind.income,
                      note: _note.text.trim().isEmpty ? null : _note.text,
                      categoryId: _categoryId,
                    ))
                      BoAlt(formatVnd(a), a),
                  ],
                  selected: parseVndInput(_amount.text),
                  onPick: (v) => setState(() {
                    _amount.text = formatVnd(v as int).replaceAll(' ₫', '');
                    _marks.clear('amount');
                  }),
                ),
              const SizedBox(height: 16),
              BoField(
                marks: _marks,
                field: 'account',
                onAlternative: (v) => setState(() {
                  _accountId = v as String;
                  _marks.clear('account');
                }),
                child: PickField<String>(
                  isExpanded: true,
                  initialValue: _accountId,
                  decoration: InputDecoration(
                    labelText: _kind == _Kind.transfer
                        ? 'Từ tài khoản'
                        : 'Tài khoản',
                  ),
                  items: [
                    for (final a in accs)
                      DropdownMenuItem(
                        value: a.id,
                        child: Text(inline([a.name, accountKindLabel(a.kind)])),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    _accountId = v;
                    _marks.clear('account');
                  }),
                ),
              ),
              if (_kind == _Kind.transfer) ...[
                const SizedBox(height: 12),
                BoField(
                  marks: _marks,
                  field: 'to_account',
                  child: PickField<String>(
                    isExpanded: true,
                    initialValue: _toAccountId,
                    decoration: const InputDecoration(labelText: 'Đến tài khoản'),
                    items: [
                      for (final a in accs)
                        DropdownMenuItem(value: a.id, child: Text(a.name)),
                    ],
                    onChanged: (v) => setState(() {
                      _toAccountId = v;
                      _marks.clear('to_account');
                    }),
                  ),
                ),
              ] else ...[
                const SizedBox(height: 16),
                Text(
                  'Danh mục',
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                BoField(
                  marks: _marks,
                  field: 'category',
                  onAlternative: (v) => setState(() {
                    _categoryId = v as String;
                    _marks.clear('category');
                  }),
                  child: categories.when(
                    loading: () => const LinearProgressIndicator(),
                    error: (e, _) => Text(
                      e is ApiException ? e.message : 'Không tải được danh mục.',
                    ),
                    data: (cats) => Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in cats.where((c) => c.type == type))
                          ChoiceChip(
                            avatar: Icon(categoryIcon(c.icon), size: 18),
                            label: Text(c.name),
                            selected: _categoryId == c.id,
                            onSelected: (_) => setState(() {
                              _categoryId = c.id;
                              _aiPicked = false;
                              _aiReason = null;
                              _marks.clear('category');
                            }),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_aiPicked && _aiReason != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Đã chọn sẵn: ${_aiReason!}. Chạm loại khác nếu chưa đúng.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: context.pal.muted,
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 16),
              BoField(
                marks: _marks,
                field: 'note',
                child: LabeledField(
                  label: 'Ghi chú',
                  hint: 'Nhập ghi chú',
                  controller: _note,
                ),
              ),
              if (_kind != _Kind.transfer)
                BoChips(
                  items: [
                    for (final n in _history.notes(income: _kind == _Kind.income))
                      BoAlt(n, n),
                  ],
                  selected: _note.text.trim(),
                  onPick: (v) => setState(() => _note.text = v as String),
                ),
              const SizedBox(height: 12),
              BoField(
                marks: _marks,
                field: 'date',
                child: DateField(
                  label: 'Ngày giao dịch',
                  value: _shownDate,
                  required: true,
                  firstDate: DateTime(2000),
                  lastDate: DateTime.now().add(const Duration(days: 1)),
                  onChanged: (d) {
                    if (d == null) return;
                    final now = DateTime.now();
                    setState(() {
                      _datePicked = true;
                      _marks.clear('date');
                      _when = DateTime(
                        d.year,
                        d.month,
                        d.day,
                        now.hour,
                        now.minute,
                      );
                    });
                  },
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: MomaColors.expense),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Lưu giao dịch'),
              ),
            ],
          );
        },
      ),
    );
  }
}
