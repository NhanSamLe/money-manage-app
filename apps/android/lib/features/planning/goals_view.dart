import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/ui/labeled_field.dart';

import '../../core/money/money.dart';
import '../../core/money/money_input.dart';
import '../../core/network/api_client.dart';
import '../../core/planning_models.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart';
import '../../core/sheets.dart';
import '../../core/ui/select_field.dart';
import '../../core/widgets.dart';
import '../goals/goal_insights.dart';
import '../goals/goal_widgets.dart';
import '../collect/collect.dart' show GoalAutoSection;
import '../../core/ui/moma_switch.dart';
import '../../app/theme/palette.dart';

import 'package:material_symbols_icons/symbols.dart';

import '../../core/ui/text_format.dart';
import '../../core/bo/bo_assist.dart';

/// "Tiết kiệm" tab: overview, status filter and one card per goal. Tapping a card opens the
/// existing save/withdraw sheet.
class GoalsView extends ConsumerStatefulWidget {
  const GoalsView({super.key});

  @override
  ConsumerState<GoalsView> createState() => _GoalsViewState();
}

enum _GoalFilter { all, active, done }

class _GoalsViewState extends ConsumerState<GoalsView> {
  _GoalFilter _filter = _GoalFilter.all;

  @override
  Widget build(BuildContext context) {
    final board = ref.watch(goalsBoardProvider);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(goalsProvider);
        ref.invalidate(goalsBoardProvider);
        await ref.read(goalsBoardProvider.future);
      },
      child: board.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorView(
          error: e,
          onRetry: () => ref.invalidate(goalsBoardProvider),
        ),
        data: (b) {
          final now = DateTime.now();
          final active = b.items.where((i) => !i.done).toList();
          final done = b.items.where((i) => i.done).toList();
          final shown = switch (_filter) {
            _GoalFilter.all => b.items,
            _GoalFilter.active => active,
            _GoalFilter.done => done,
          };
          void create() =>
              showFormSheet<void>(context, (_) => const _AddGoalSheet());
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            children: [
              if (b.items.isEmpty)
                EmptyState(
                  embedded: true,
                  icon: Symbols.savings_rounded,
                  title: 'Chưa có mục tiêu',
                  hint: 'Tạo mục tiêu tiết kiệm đầu tiên của bạn.',
                  actionLabel: 'Tạo mục tiêu mới',
                  onAction: create,
                )
              else ...[
                GoalsSummaryCard(board: b),
                // One-tap proposals (salary / month-end) and each goal's plan (migration 019).
                const GoalAutoSection(),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (f, label, n) in [
                        (_GoalFilter.all, 'Tất cả', b.items.length),
                        (_GoalFilter.active, 'Đang thực hiện', active.length),
                        (_GoalFilter.done, 'Đã hoàn thành', done.length),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GoalFilterChip(
                            label: '$label ($n)',
                            active: _filter == f,
                            onTap: () => setState(() => _filter = f),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      _filter == _GoalFilter.done
                          ? 'Chưa có mục tiêu nào hoàn thành.'
                          : 'Không có mục tiêu đang thực hiện.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: context.pal.muted),
                    ),
                  ),
                for (final i in shown)
                  GoalCard(
                    item: i,
                    now: now,
                    onTap: () => showFormSheet<void>(
                      context,
                      (_) => _GoalMoveSheet(
                        goal: i.goal,
                        accounts: b.data.accounts,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: create,
                  icon: const Icon(Symbols.add_rounded),
                  label: const Text('Tạo mục tiêu mới'),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Goal commands change balances too: refresh planning read models and this tab's board.
void _refreshGoals(WidgetRef ref) {
  refreshPlanning(ref);
  ref.invalidate(goalsBoardProvider);
}

class _AddGoalSheet extends ConsumerStatefulWidget {
  const _AddGoalSheet();
  @override
  ConsumerState<_AddGoalSheet> createState() => _AddGoalSheetState();
}

class _AddGoalSheetState extends ConsumerState<_AddGoalSheet> {
  late final FormRunner _run = FormRunner(setState);
  final _name = TextEditingController();
  final _target = TextEditingController();
  DateTime? _due;
  final String _id = ApiClient.newId();
  final _marks = BoMarks();

  @override
  void dispose() {
    _marks.dispose();
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  void _applyBo(BoFill r, BoForm form, {required bool fromPhoto}) => setState(() {
    final name = r.get<String>('name');
    if (name != null) {
      _name.text = name;
      boMarkFrom(_marks, r, 'name');
    }
    final target = r.get<int>('target_amount');
    if (target != null) {
      _target.text = formatVnd(target).replaceAll(' ₫', '');
      boMarkFrom(_marks, r, 'target_amount', markAs: 'target', label: (v) => formatVnd(v as int));
    }
    final due = DateTime.tryParse(r.get<String>('target_date') ?? '');
    if (due != null) {
      _due = due;
      boMarkFrom(_marks, r, 'target_date', markAs: 'due', label: (v) => dateLabel(DateTime.parse('$v')));
    }
  });

  Future<void> _submit() async {
    final target = parseVndInput(_target.text);
    if (_name.text.trim().isEmpty || target == null || target <= 0) {
      setState(() => _run.error = 'Nhập tên và số tiền mục tiêu.');
      return;
    }
    final ok = await _run.run(
      () => ref.read(apiProvider).command('GOAL_CREATE', {
        'name': _name.text.trim(),
        'target': target.toString(),
        if (_due != null) 'due_date': isoDate(_due!),
      }, commandId: _id),
    );
    if (ok && mounted) {
      _refreshGoals(ref);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Mục tiêu tiết kiệm',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        BoSentenceBar(
          form: BoForm.goal,
          onFill: _applyBo,
          // ui-guard-allow: example of what the owner may say (ⓘ dialog only)
          example: 'mua xe 50tr trong 12 tháng',
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'name',
          child: LabeledField(
            label: 'Tên mục tiêu',
            hint: 'Nhập tên mục tiêu',
            controller: _name,
            onChanged: (_) => _marks.clear('name'),
          ),
        ),
        BoChips(
          items: const [
            BoAlt('Quỹ khẩn cấp', 'Quỹ khẩn cấp'),
            BoAlt('Du lịch', 'Du lịch'),
            BoAlt('Mua xe', 'Mua xe'),
            BoAlt('Mua nhà', 'Mua nhà'),
            BoAlt('Học phí', 'Học phí'),
          ],
          selected: _name.text.trim(),
          onPick: (v) => setState(() {
            _name.text = '$v';
            _marks.clear('name');
          }),
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'target',
          child: MoneyField(
            controller: _target,
            hint: 'Số tiền cần đạt',
            onChanged: (_) => _marks.clear('target'),
          ),
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'due',
          child: DateField(
            label: 'Hạn hoàn thành (không bắt buộc)',
            value: _due,
            firstDate: DateTime.now(),
            onChanged: (d) => setState(() {
              _due = d;
              _marks.clear('due');
            }),
          ),
        ),
        BoChips(
          items: [
            BoAlt('6 tháng nữa', DateTime(DateTime.now().year, DateTime.now().month + 6, DateTime.now().day)),
            BoAlt('1 năm nữa', DateTime(DateTime.now().year + 1, DateTime.now().month, DateTime.now().day)),
            BoAlt('Cuối năm nay', DateTime(DateTime.now().year, 12, 31)),
          ],
          onPick: (v) => setState(() {
            _due = v as DateTime;
            _marks.clear('due');
          }),
        ),
        FormError(_run.error),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _run.busy ? null : _submit,
          child: const Text('Tạo mục tiêu'),
        ),
      ],
    );
  }
}

class _GoalMoveSheet extends ConsumerStatefulWidget {
  const _GoalMoveSheet({required this.goal, required this.accounts});
  final Goal goal;
  final List<GoalAccount> accounts;
  @override
  ConsumerState<_GoalMoveSheet> createState() => _GoalMoveSheetState();
}

class _GoalMoveSheetState extends ConsumerState<_GoalMoveSheet> {
  late final FormRunner _run = FormRunner(setState);
  bool _release = false;
  final _amount = TextEditingController();
  String? _accountId;
  final String _id = ApiClient.newId();
  final _marks = BoMarks();

  @override
  void initState() {
    super.initState();
    // Layer 1: the account with the most money free for saving.
    final best = [...widget.accounts]..sort((a, b) => b.available.compareTo(a.available));
    if (best.isNotEmpty && best.first.available > 0) {
      _accountId = best.first.accountId;
      _marks.guess('account', 'Tài khoản còn nhiều tiền chưa dành nhất');
    }
  }

  @override
  void dispose() {
    _marks.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _applyBo(BoFill r, BoForm form, {required bool fromPhoto}) => setState(() {
    final amount = r.get<int>('amount');
    if (amount != null) {
      _amount.text = formatVnd(amount).replaceAll(' ₫', '');
      boMarkFrom(_marks, r, 'amount', label: (v) => formatVnd(v as int));
    }
    final acc = r.get<String>('from_account_id') ?? r.get<String>('to_account_id');
    if (acc != null && widget.accounts.any((a) => a.accountId == acc)) {
      _accountId = acc;
      boMarkFrom(_marks, r, r.fields.containsKey('from_account_id') ? 'from_account_id' : 'to_account_id', markAs: 'account');
    }
  });

  Future<void> _submit() async {
    final amount = parseVndInput(_amount.text);
    if (amount == null || amount <= 0 || _accountId == null) {
      setState(() => _run.error = 'Chọn tài khoản và nhập số tiền.');
      return;
    }
    final ok = await _run.run(
      () => ref.read(apiProvider).command(
        _release ? 'GOAL_RELEASE' : 'GOAL_ALLOCATE',
        {
          'goal_id': widget.goal.id,
          'account_id': _accountId,
          'amount': amount.toString(),
          'expected_version': widget.goal.version,
        },
        commandId: _id,
      ),
    );
    if (ok && mounted) {
      _refreshGoals(ref);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.goal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          g.name,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        Text(
          '${formatVnd(g.allocated)} / ${formatVnd(g.target)}',
          style: TextStyle(color: context.pal.muted),
        ),
        const SizedBox(height: 12),
        BoSentenceBar(
          form: BoForm.transfer,
          onFill: _applyBo,
          // ui-guard-allow: example of what the owner may say (ⓘ dialog only)
          example: 'dành 2tr từ vcb',
        ),
        const SizedBox(height: 12),
        PillTabs<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Dành thêm')),
            ButtonSegment(value: true, label: Text('Rút lại')),
          ],
          selected: {_release},
          onSelectionChanged: (s) => setState(() => _release = s.first),
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'account',
          child: PickField<String>(
            isExpanded: true,
            initialValue: _accountId,
            decoration: const InputDecoration(labelText: 'Tài khoản'),
            items: [
              for (final a in widget.accounts)
                DropdownMenuItem(
                  value: a.accountId,
                  child: Text(
                    _release
                        ? a.name
                        : inline([a.name, 'khả dụng ${formatVnd(a.available)}']),
                  ),
                ),
            ],
            onChanged: (v) => setState(() {
              _accountId = v;
              _marks.clear('account');
            }),
          ),
        ),
        const SizedBox(height: 12),
        BoField(
          marks: _marks,
          field: 'amount',
          child: MoneyField(
            controller: _amount,
            hint: 'Số tiền',
            onChanged: (_) => _marks.clear('amount'),
          ),
        ),
        BoChips(
          items: [
            if (!_release && g.target > g.allocated)
              BoAlt('Đủ mục tiêu ${formatVnd(g.target - g.allocated)}', g.target - g.allocated),
            if (_release && g.allocated > 0) BoAlt('Rút hết ${formatVnd(g.allocated)}', g.allocated),
            for (final v in const [500000, 1000000, 2000000])
              if (_release ? v < g.allocated : v < g.target - g.allocated) BoAlt(formatVnd(v), v),
          ],
          selected: parseVndInput(_amount.text),
          onPick: (v) => setState(() {
            _amount.text = formatVnd(v as int).replaceAll(' ₫', '');
            _marks.clear('amount');
          }),
        ),
        FormError(_run.error),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _run.busy ? null : _submit,
          child: Text(_release ? 'Rút lại' : 'Dành thêm'),
        ),
      ],
    );
  }
}
