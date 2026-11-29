import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../core/money/money.dart';
import '../../core/money/money_input.dart';
import '../../core/network/api_client.dart';
import '../../core/providers.dart';
import '../../core/ui/actions.dart';
import '../../core/ui/header.dart';
import '../../core/ui/labeled_field.dart';
import '../../core/ui/select_field.dart';
import '../../core/vietqr.dart';
import '../../core/widgets.dart';
import 'bank_connect_page.dart';
import 'qr_share.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/quick_parse.dart' show foldVietnamese;
import '../../core/planning_models.dart';
import '../../core/planning_providers.dart';

/// "Nhận tiền": a VietQR for one of the owner's real, linked bank accounts. Any banking app can scan it and the
/// transfer arrives in MoMa automatically through the bank connection.
class ReceivePage extends ConsumerStatefulWidget {
  const ReceivePage({super.key});
  @override
  ConsumerState<ReceivePage> createState() => _ReceivePageState();
}

class _ReceivePageState extends ConsumerState<ReceivePage> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _externalId;
  String? _payload;
  final _qrKey = GlobalKey();
  Map<String, dynamic>? _info;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _make(String externalId) async {
    setState(() {
      _busy = true;
      _externalId = externalId;
    });
    final amount = parseVndInput(_amount.text);
    final note = _note.text.trim();
    try {
      final api = ref.read(apiProvider);
      Map<String, dynamic> r;
      try {
        r = await api.get(
          '/banks/sepay/qr',
          query: {
            'external_id': externalId,
            if (amount != null && amount > 0) 'amount': '$amount',
            if (note.isNotEmpty) 'note': note,
          },
        ) as Map<String, dynamic>;
      } on ApiException catch (e) {
        if (e.code != 'OFFLINE') rethrow;
        // Offline: rebuild the QR on the phone from the saved plain QR of this account (same VietQR format).
        final base = await api.get(
          '/banks/sepay/qr',
          query: {'external_id': externalId},
        ) as Map<String, dynamic>;
        final payload = vietQrWithAmount(
          '${base['payload']}',
          amount: amount,
          note: note.isEmpty ? null : note,
        );
        if (payload == null) rethrow;
        r = {...base, 'payload': payload};
      }
      if (mounted) {
        setState(() {
          _payload = '${r['payload']}';
          _info = r;
        });
      }
    } on ApiException catch (e) {
      if (mounted) {
        await showErrorDialog(
          context,
          e.code == 'OFFLINE'
              ? 'Đang offline và máy chưa lưu mã QR của tài khoản này. Mở lại khi có mạng một lần, sau đó dùng được cả lúc offline.'
              : e.message,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final banks = ref.watch(bankAccountsProvider);
    return Scaffold(
      body: MomaPage(
        title: 'Nhận tiền',
        showBack: true,
        child: banks.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ErrorView(
            error: e,
            onRetry: () => ref.invalidate(bankAccountsProvider),
          ),
          data: (all) {
            final linked = all.where((a) => a.linked).toList();
            if (linked.isEmpty) {
              return EmptyState(
                icon: Symbols.qr_code_2_rounded,
                title: 'Chưa có tài khoản để nhận tiền',
                hint: 'Kết nối một tài khoản ngân hàng thật để tạo mã QR nhận tiền.',
                actionLabel: 'Kết nối ngân hàng',
                onAction: () => context.push('/banks'),
              );
            }
            final selected = linked.firstWhere(
              (a) => a.id == _externalId,
              orElse: () => linked.first,
            );
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                if (linked.length > 1) ...[
                  PickField<String>(
                    initialValue: selected.id,
                    decoration: const InputDecoration(
                      labelText: 'Tài khoản nhận',
                    ),
                    items: [
                      for (final a in linked)
                        DropdownMenuItem(
                          value: a.id,
                          child: Text('${a.bank} ${a.masked}'),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _externalId = v;
                      _payload = null;
                    }),
                  ),
                  const SizedBox(height: 16),
                ],
                BoSentenceBar(
                  form: BoForm.txIncome,
                  onFill: (r, _, {required fromPhoto}) => setState(() {
                    final amount = r.get<int>('amount');
                    if (amount != null) _amount.text = formatVnd(amount).replaceAll(' ₫', '');
                    final note = r.get<String>('note');
                    if (note != null && note.isNotEmpty) {
                      _note.text = note.length > 50 ? note.substring(0, 50) : note;
                    }
                    _payload = null;
                  }),
                  // ui-guard-allow: example of what the owner may say (ⓘ dialog only)
                  example: 'Nam trả tiền lẩu 350k',
                ),
                const SizedBox(height: 16),
                MoneyField(
                  controller: _amount,
                  hint: 'Số tiền',
                  optional: true,
                ),
                // Layer 3: people who owe the owner, one tap = amount + content.
                BoChips(
                  items: [
                    for (final d in (ref.watch(debtsProvider).value ?? const <Debt>[])
                        .where((d) => d.isReceivable && d.isOpen)
                        .take(5))
                      BoAlt('${d.contactAlias} ${formatVnd(d.remaining)}', d),
                  ],
                  onPick: (v) {
                    final d = v as Debt;
                    setState(() {
                      _amount.text = formatVnd(d.remaining).replaceAll(' ₫', '');
                      // Bank transfer content: no diacritics, the bank strips them anyway.
                      final n = '${foldVietnamese(d.contactAlias)} tra no';
                      _note.text = n.length > 50 ? n.substring(0, 50) : n;
                      _payload = null;
                    });
                  },
                ),
                const SizedBox(height: 16),
                LabeledField(
                  label: 'Nội dung',
                  hint: 'Nhập nội dung chuyển khoản',
                  controller: _note,
                  maxLength: 50,
                ),
                const SizedBox(height: 16),
                ActionButtons(
                  primaryLabel: _payload == null
                      ? 'Tạo mã QR'
                      : 'Cập nhật mã QR',
                  onPrimary: () => _make(selected.id),
                  busy: _busy,
                ),
                if (_payload != null) ...[
                  const SizedBox(height: 20),
                  Builder(
                    builder: (context) {
                      final acc =
                          vietQrAccountNumber(_payload!) ??
                          '${_info?['number_masked']}';
                      final amount = parseVndInput(_amount.text);
                      final share =
                          '${_info?['bank']} - $acc - ${_info?['holder']}';
                      return Column(
                        children: [
                          ReceiveQrCard(
                            boundaryKey: _qrKey,
                            payload: _payload!,
                            bank: '${_info?['bank']}',
                            holder: '${_info?['holder']}',
                            accountNumber: acc,
                            amount: amount,
                            note: _note.text,
                            onTapQr: () => showQrActions(
                              context,
                              boundaryKey: _qrKey,
                              accountNumber: acc,
                              payload: _payload!,
                              shareText: share,
                            ),
                          ),
                          const SizedBox(height: 12),
                          QrActionRow(
                            onCopyImage: () => copyQrImage(context, _qrKey),
                            onCopyAccount: () => copyText(
                              context,
                              acc,
                              'Đã sao chép số tài khoản',
                            ),
                            onSave: () => saveQrImage(context, _qrKey),
                            onShare: () =>
                                shareQrImage(context, _qrKey, text: share),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Người chuyển quét mã bằng ứng dụng ngân hàng hoặc ví bất kỳ. Tiền về tài khoản của bạn và MoMa tự ghi nhận.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: pal.muted,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
