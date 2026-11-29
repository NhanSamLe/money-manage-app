import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/moma_theme.dart';
import '../../app/theme/palette.dart';
import '../../core/models.dart';
import '../../core/money/money.dart';
import '../../core/network/api_client.dart';
import '../../core/planning_providers.dart';
import '../../core/providers.dart';
import '../../core/sheets.dart' show dateLabel;
import '../../core/widgets.dart';
import '../transfers/duplicates.dart' show duplicateForTxProvider;
import '../transfers/transfers_data.dart'
    show transferPairForTxProvider, transferSuggestionsProvider;

/// "Khoản này sai?" (review AUTO-04) for money MoMa recorded by itself (bank feed, bank notification). The money
/// really moved, so the fixes keep the account balance as the bank has it instead of cancelling:
/// - Trùng với khoản khác: merge with the other copy (undo: Tách ra).
/// - Chuyển giữa tài khoản của tôi: book as an own-account transfer (undo: Tách ra).
/// - Không tính vào thu chi: stays in the balance, leaves income / spending and reports (undo: Tính lại).
/// - Sửa thông tin: the edit sheet.
enum TxFix { duplicate, transfer, exclude, edit }

/// The fixes offered for [tx]: the three money fixes only for a money-in / money-out.
List<TxFix> txFixesFor(MomaTx tx) => [
  if (tx.isIncome || tx.isExpense) ...[
    TxFix.duplicate,
    TxFix.transfer,
    TxFix.exclude,
  ],
  TxFix.edit,
];

Future<void> showTxFixSheet(
  BuildContext context,
  WidgetRef ref,
  MomaTx tx, {
  required VoidCallback onEdit,
}) async {
  final pick = await showModalBottomSheet<TxFix>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _FixSheet(fixes: txFixesFor(tx)),
  );
  if (pick == null || !context.mounted) return;
  switch (pick) {
    case TxFix.edit:
      onEdit();
    case TxFix.duplicate:
      await _pickDuplicate(context, ref, tx);
    case TxFix.transfer:
      await _pickTransfer(context, ref, tx);
    case TxFix.exclude:
      await _exclude(context, ref, tx);
  }
}

class _FixSheet extends StatelessWidget {
  const _FixSheet({required this.fixes});
  final List<TxFix> fixes;

  static const _info = {
    TxFix.duplicate: (
      Symbols.content_copy_rounded,
      'Trùng với khoản khác',
      'Gộp với khoản kia, tiền không bị trừ hai lần',
    ),
    TxFix.transfer: (
      Symbols.swap_horiz_rounded,
      'Chuyển giữa tài khoản của tôi',
      'Ví dụ nạp ví MoMo từ ngân hàng, không phải chi tiêu',
    ),
    TxFix.exclude: (
      Symbols.block_rounded,
      'Không tính vào thu chi',
      'Số dư giữ nguyên, báo cáo không tính khoản này',
    ),
    TxFix.edit: (
      Symbols.edit_rounded,
      'Sửa thông tin',
      'Loại, danh mục, số tiền, ngày, ghi chú',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Khoản này sai ở đâu?',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'Tiền đã thật sự đi qua tài khoản, nên MoMa sửa mà không làm lệch số dư.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: pal.muted, height: 1.4),
            ),
            const SizedBox(height: 12),
            for (final f in fixes)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: pal.surface,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    key: ValueKey('fix-${f.name}'),
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.pop(context, f),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: MomaColors.emerald.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              _info[f]!.$1,
                              color: MomaColors.emerald,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _info[f]!.$2,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _info[f]!.$3,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: pal.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(Symbols.chevron_right_rounded, color: pal.muted),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One choice in a pick list: up to three short lines (one fact per line).
class _Pick<T> {
  const _Pick(this.value, this.title, this.lines, {this.key});
  final T value;
  final String title;
  final List<String> lines;
  final String? key;
}

Future<T?> _showPicks<T>(
  BuildContext context, {
  required String title,
  required String hint,
  required List<_Pick<T>> picks,
}) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (ctx) {
    final pal = ctx.pal;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: pal.muted),
            ),
            const SizedBox(height: 12),
            for (final p in picks)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: pal.surface,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    key: p.key == null ? null : ValueKey<String>(p.key!),
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => Navigator.pop(ctx, p.value),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            p.title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          for (final l in p.lines)
                            Text(
                              l,
                              style: TextStyle(fontSize: 13, color: pal.muted),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  },
);

String _when(DateTime d) =>
    '${dateLabel(d)} - ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

Map<String, Account> _accounts(WidgetRef ref) => {
  for (final a in ref.read(accountsProvider).value ?? const <Account>[])
    a.id: a,
};

_Pick<String> _txPick(MomaTx t, Map<String, Account> accounts) {
  final sign = t.isIncome ? '+' : '-';
  return _Pick(
    t.id,
    '${accounts[t.accountId]?.name ?? 'Tài khoản khác'} $sign${formatVnd(t.amount)}',
    [
      _when(t.effectiveAt),
      if ((t.merchant ?? '').isNotEmpty) t.merchant!,
      if ((t.note ?? '').isNotEmpty) t.note!,
    ],
    key: 'pick-${t.id}',
  );
}

Future<List<MomaTx>> _candidates(WidgetRef ref, String path) async {
  final data = await ref.read(apiProvider).get(path);
  return [
    for (final e in (data as List<dynamic>? ?? const []))
      MomaTx.fromJson((e as Map).cast<String, dynamic>()),
  ];
}

void _done(BuildContext context, WidgetRef ref, String message) {
  refreshAll(ref);
  refreshPlanning(ref);
  ref.invalidate(duplicateForTxProvider);
  ref.invalidate(transferPairForTxProvider);
  ref.invalidate(transferSuggestionsProvider);
  if (context.mounted) showSnack(context, message);
}

Future<void> _pickDuplicate(
  BuildContext context,
  WidgetRef ref,
  MomaTx tx,
) async {
  try {
    final list = await _candidates(
      ref,
      '/transactions/${tx.id}/same-candidates',
    );
    if (!context.mounted) return;
    if (list.isEmpty) {
      await showInfoDialog(
        context,
        title: 'Chưa thấy khoản trùng',
        message:
            'Không có khoản nào cùng số tiền trong 3 ngày quanh khoản này. '
            'Nếu bạn ghi tay một bản khác số tiền, hãy hủy bản ghi tay đó.',
      );
      return;
    }
    final accounts = _accounts(ref);
    final other = await _showPicks<String>(
      context,
      title: 'Trùng với khoản nào?',
      hint: 'Chạm khoản kia. MoMa giữ bản của ngân hàng.',
      picks: [for (final t in list) _txPick(t, accounts)],
    );
    if (other == null || !context.mounted) return;
    await ref.read(apiProvider).post('/transactions/${tx.id}/same-merge', {
      'other_tx_id': other,
    });
    if (context.mounted) {
      _done(context, ref, 'Đã gộp hai khoản. Nhầm thì bấm Tách ra.');
    }
  } on ApiException catch (e) {
    if (context.mounted) await showErrorDialog(context, e.message);
  }
}

Future<void> _pickTransfer(
  BuildContext context,
  WidgetRef ref,
  MomaTx tx,
) async {
  try {
    final list = await _candidates(
      ref,
      '/transactions/${tx.id}/transfer-candidates',
    );
    if (!context.mounted) return;
    final accounts = _accounts(ref);
    final own = accounts.values.where((a) => a.id != tx.accountId).toList();
    final pick = await _showPicks<(String, String)>(
      context,
      title: tx.isIncome
          ? 'Tiền từ tài khoản nào?'
          : 'Chuyển sang tài khoản nào?',
      hint: list.isEmpty
          ? 'Chọn tài khoản của bạn ở phía bên kia.'
          : 'Chạm khoản ở phía bên kia, hoặc chỉ chọn tài khoản.',
      picks: [
        for (final t in list)
          _Pick(
            ('tx', t.id),
            _txPick(t, accounts).title,
            _txPick(t, accounts).lines,
            key: 'pick-${t.id}',
          ),
        for (final a in own)
          _Pick(
            ('account', a.id),
            a.name,
            const ['Bên kia chưa ghi nhận khoản này'],
            key: 'pick-account-${a.id}',
          ),
      ],
    );
    if (pick == null || !context.mounted) return;
    await ref.read(apiProvider).post('/transactions/${tx.id}/transfer', {
      pick.$1 == 'tx' ? 'other_tx_id' : 'account_id': pick.$2,
    });
    if (context.mounted) {
      _done(context, ref, 'Đã ghi thành chuyển khoản. Nhầm thì bấm Tách ra.');
    }
  } on ApiException catch (e) {
    if (context.mounted) await showErrorDialog(context, e.message);
  }
}

Future<void> _exclude(BuildContext context, WidgetRef ref, MomaTx tx) async {
  final ok = await showConfirmDialog(
    context,
    title: 'Không tính vào thu chi?',
    message:
        'Số dư vẫn giữ đúng như ngân hàng.\n'
        'Khoản này không còn tính vào thu nhập, chi tiêu và báo cáo.\n'
        'Bạn có thể tính lại bất cứ lúc nào.',
    confirmLabel: 'Không tính',
    cancelLabel: 'Quay lại',
  );
  if (!ok || !context.mounted) return;
  try {
    await ref.read(apiProvider).post('/transactions/${tx.id}/exclude', {
      'expected_version': tx.version,
    });
    if (context.mounted) {
      _done(context, ref, 'Đã bỏ khỏi thu chi. Số dư không đổi.');
    }
  } on ApiException catch (e) {
    if (context.mounted) await showErrorDialog(context, e.message);
  }
}

/// "Tính lại vào thu chi": the excluded adjustment becomes money-in / money-out again (category asked as usual).
Future<void> includeAgain(
  BuildContext context,
  WidgetRef ref,
  MomaTx tx,
) async {
  try {
    await ref.read(apiProvider).command('TX_CORRECT', {
      'tx_id': tx.id,
      'expected_version': tx.version,
      'reason': 'Tính lại vào thu chi',
      'replacement': {
        'kind': tx.flow == 'in' ? 'UNKNOWN_CREDIT' : 'UNKNOWN_DEBIT',
        'account_id': tx.accountId,
        'amount': '${tx.amount}',
        'effective_at': tx.rawEffectiveAt,
        if ((tx.note ?? '').isNotEmpty) 'note': tx.note,
        if ((tx.merchant ?? '').isNotEmpty) 'merchant': tx.merchant,
      },
    }, commandId: ApiClient.newId());
    if (context.mounted) _done(context, ref, 'Đã tính lại vào thu chi.');
  } on ApiException catch (e) {
    if (context.mounted) await showErrorDialog(context, e.message);
  }
}
