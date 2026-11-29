import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../core/money/money.dart';
import '../../core/network/api_client.dart';
import '../../core/planning_models.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart';
import '../../core/sheets.dart';
import '../../core/ui/labeled_field.dart';
import '../../core/widgets.dart';
import '../../core/bo/bo_assist.dart';

// AUTO-03 / CLS-01 (D-034): money the bank, a notification or the owner already recorded can BE a loan or a
// repayment. The server reverses that transaction and books it again as the debt principal / the repayment (same
// account, amount and time), so the money never moves twice (DEBT_CREATE / DEBT_REPAY with from_tx_id).

/// One transaction that could be the debt / the repayment (`GET /debts/source-candidates`).
class SourceTx {
  const SourceTx({
    required this.id,
    required this.amount,
    required this.at,
    required this.accountId,
    required this.accountName,
    this.note,
    this.merchant,
  });
  factory SourceTx.fromJson(Map<String, dynamic> j) => SourceTx(
    id: '${j['tx_id']}',
    amount: parseVnd('${j['amount'] ?? '0'}'),
    at: DateTime.tryParse('${j['effective_at']}')?.toLocal() ?? DateTime.now(),
    accountId: '${j['account_id']}',
    accountName: '${j['account_name'] ?? ''}',
    note: (j['note'] as String?)?.trim(),
    merchant: (j['merchant'] as String?)?.trim(),
  );
  final String id;
  final int amount;
  final DateTime at;
  final String accountId;
  final String accountName;
  final String? note;
  final String? merchant;

  /// "Hôm nay, 07:30" / "30/11/2026, 07:30".
  String get when {
    String two(int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final hm = '${two(at.hour)}:${two(at.minute)}';
    if (at.year == now.year && at.month == now.month && at.day == now.day) {
      return 'Hôm nay, $hm';
    }
    return '${two(at.day)}/${two(at.month)}/${at.year}, $hm';
  }

  String get text => [
    merchant,
    note,
  ].whereType<String>().where((s) => s.isNotEmpty).join(' - ');
}

/// Money-out (OUT) or money-in (IN) recorded within 2 days of now, same amount when given. Empty when offline.
Future<List<SourceTx>> fetchSourceTx(
  ApiClient api, {
  required String flow,
  int? amount,
}) async {
  try {
    final r = await api.get(
      '/debts/source-candidates',
      query: {
        'flow': flow,
        if (amount != null && amount > 0) 'amount': '$amount',
      },
    );
    return [
      for (final e in (r as List? ?? const []))
        SourceTx.fromJson((e as Map).cast<String, dynamic>()),
    ];
  } catch (_) {
    return const [];
  }
}

/// "Dùng giao dịch đã có": picks one of the recent transactions, or null.
Future<SourceTx?> pickSourceTx(
  BuildContext context,
  WidgetRef ref, {
  required String flow,
  int? amount,
}) async {
  final list = await fetchSourceTx(
    ref.read(apiProvider),
    flow: flow,
    amount: amount,
  );
  if (!context.mounted) return null;
  if (list.isEmpty) {
    await showErrorDialog(
      context,
      amount != null && amount > 0
          ? 'Không có khoản ${flow == 'OUT' ? 'chi' : 'tiền vào'} ${formatVnd(amount)} nào trong 2 ngày gần đây.'
          : 'Không có khoản ${flow == 'OUT' ? 'chi' : 'tiền vào'} nào trong 2 ngày gần đây.',
      title: 'Chưa thấy giao dịch',
    );
    return null;
  }
  return showChoiceSheet<SourceTx>(
    context,
    title: 'Chọn giao dịch đã có',
    footnote:
        'Giao dịch này được ghi lại thành khoản nợ, số dư tài khoản không đổi.',
    options: [
      for (final t in list)
        ChoiceOption(
          value: t,
          label: [
            formatVnd(t.amount),
            t.accountName,
            t.when,
            if (t.text.isNotEmpty) t.text,
          ].join('\n'),
          icon: flow == 'OUT'
              ? Symbols.north_east_rounded
              : Symbols.south_west_rounded,
        ),
    ],
  );
}

/// The selected transaction shown in a debt form, with "Bỏ chọn".
class SourceTxTile extends StatelessWidget {
  const SourceTxTile({super.key, required this.tx, required this.onClear});
  final SourceTx tx;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: pal.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Symbols.receipt_long_rounded, color: pal.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatVnd(tx.amount),
                  style: TextStyle(fontWeight: FontWeight.w800, color: pal.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  tx.accountName,
                  style: TextStyle(fontSize: 12, color: pal.muted),
                ),
                Text(tx.when, style: TextStyle(fontSize: 12, color: pal.muted)),
                if (tx.text.isNotEmpty)
                  Text(
                    tx.text,
                    style: TextStyle(fontSize: 12, color: pal.muted),
                  ),
              ],
            ),
          ),
          TextButton(onPressed: onClear, child: const Text('Bỏ chọn')),
        ],
      ),
    );
  }
}

/// "Cho vay / Trả nợ" on a transaction (Chọn loại nhanh, CLS-01): repays an open debt of that direction or opens a
/// new one with this exact money. Returns true when booked.
Future<bool> bookTxAsDebt(
  BuildContext context,
  WidgetRef ref, {
  required String txId,
  required int amount,
  required bool income,
  required DateTime at,
}) async {
  final api = ref.read(apiProvider);
  List<Debt> debts;
  try {
    debts = await ref.read(debtsProvider.future);
  } catch (_) {
    debts = const [];
  }
  final open = debts
      .where(
        (d) =>
            (d.state == 'OPEN' || d.state == 'PARTIAL') &&
            d.remaining >= amount &&
            d.direction == (income ? 'RECEIVABLE' : 'PAYABLE'),
      )
      .toList();
  if (!context.mounted) return false;
  final pick = await showChoiceSheet<String>(
    context,
    title: income ? 'Khoản tiền vào này là' : 'Khoản chi này là',
    options: [
      for (final d in open)
        ChoiceOption(
          value: 'repay:${d.id}',
          label: income
              ? '${d.contactAlias} trả nợ\nCòn nợ ${formatVnd(d.remaining)}'
              : 'Trả nợ ${d.contactAlias}\nCòn nợ ${formatVnd(d.remaining)}',
          icon: Symbols.handshake_rounded,
        ),
      ChoiceOption(
        value: 'new',
        label: income ? 'Bạn đi vay' : 'Bạn cho vay',
        icon: Symbols.person_add_rounded,
      ),
    ],
  );
  if (pick == null || !context.mounted) return false;
  final when = at.toUtc().toIso8601String();
  try {
    if (pick.startsWith('repay:')) {
      final d = open.firstWhere((x) => x.id == pick.substring(6));
      await api.command('DEBT_REPAY', {
        'debt_id': d.id,
        'principal': '$amount',
        'effective_at': when,
        'expected_version': d.version,
        'from_tx_id': txId,
      }, commandId: ApiClient.newId());
    } else {
      final contactId = await _pickPerson(context, ref);
      if (contactId == null) return false;
      await api.command('DEBT_CREATE', {
        'direction': income ? 'PAYABLE' : 'RECEIVABLE',
        'contact_id': contactId,
        'principal': '$amount',
        'originated_at': when,
        'from_tx_id': txId,
      }, commandId: ApiClient.newId());
    }
    refreshPlanning(ref);
    return true;
  } on ApiException catch (e) {
    if (context.mounted) await showErrorDialog(context, e.message);
    return false;
  }
}

/// An existing person or a new name. Returns the contact id.
Future<String?> _pickPerson(BuildContext context, WidgetRef ref) async {
  List<Contact> contacts;
  try {
    contacts = await ref.read(contactsProvider.future);
  } catch (_) {
    contacts = const [];
  }
  if (!context.mounted) return null;
  String? choice = '';
  if (contacts.isNotEmpty) {
    choice = await showChoiceSheet<String>(
      context,
      title: 'Chọn người',
      options: [
        ChoiceOption(
          value: '',
          label: 'Người mới',
          icon: Symbols.person_add_rounded,
        ),
        for (final c in contacts)
          ChoiceOption(
            value: c.id,
            label: c.alias,
            icon: Symbols.person_rounded,
          ),
      ],
    );
    if (choice == null) return null;
    if (choice.isNotEmpty) return choice;
  }
  if (!context.mounted) return null;
  final name = await showFormSheet<String>(context, (_) => const _NameForm());
  if (name == null || name.isEmpty) return null;
  final r = await ref.read(apiProvider).command('CONTACT_CREATE', {
    'alias': name,
  }, commandId: ApiClient.newId());
  return r['contact_id'] as String?;
}

class _NameForm extends StatefulWidget {
  const _NameForm();
  @override
  State<_NameForm> createState() => _NameFormState();
}

class _NameFormState extends State<_NameForm> {
  final _name = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final v = _name.text.trim();
    if (v.isEmpty) {
      setState(() => _error = 'Chưa nhập tên');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Người mới',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        BoSentenceBar(
          form: BoForm.contact,
          onFill: (r, _, {required fromPhoto}) {
            final name = r.get<String>('name');
            if (name != null) setState(() => _name.text = name);
          },
          example: 'chị Hoa bán rau đầu hẻm',
        ),
        const SizedBox(height: 12),
        LabeledField(
          label: 'Tên',
          hint: 'Nhập tên',
          controller: _name,
          icon: Symbols.person_rounded,
          required: true,
        ),
        FormError(_error),
        const SizedBox(height: 16),
        FilledButton(onPressed: _save, child: const Text('Lưu')),
      ],
    );
  }
}
