import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/core/bo/bo_assist.dart';
import 'package:moma/core/models.dart';
import 'package:moma/core/network/api_client.dart';
import 'package:moma/core/ui/motion.dart';
import 'package:moma/features/planning/debts_view.dart';
import 'package:moma/features/transactions/quick_entry_page.dart';

import 'support/fake_api.dart';
import 'ui_flows_test.dart' show host, openPage;

/// FakeApi that also answers POST: /ai/fill with [fill] (or "offline"), everything else offline.
class _BoApi extends FakeApi {
  _BoApi({this.fill});
  final Map<String, dynamic>? fill;
  final posts = <({String path, Object body})>[];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((path: path, body: body));
    final f = fill;
    if (path == '/ai/fill' && f != null) return f;
    throw ApiException('OFFLINE', 'Đang offline', retryable: true);
  }
}

// Thursday 26/11/2026: "thứ 6" = 27/11 ahead or 20/11 back, "thứ 6 tuần sau" = 04/12.
final _today = DateTime(2026, 11, 26, 9);
final _ctx = BoContext(
  today: _today,
  accounts: const [
    BoAccountRef('a-cash', 'Tiền mặt', kind: 'CASH'),
    BoAccountRef('a-vcb', 'Vietcombank', kind: 'BANK'),
    BoAccountRef('a-momo', 'MoMo', kind: 'EWALLET'),
  ],
  categories: const [
    BoCategoryRef('c-an', 'Ăn uống', type: 'EXPENSE'),
    BoCategoryRef('c-di', 'Di chuyển', type: 'EXPENSE'),
    BoCategoryRef('c-hd', 'Hóa đơn', type: 'EXPENSE'),
    BoCategoryRef('c-nha', 'Nhà ở', type: 'EXPENSE'),
    BoCategoryRef('c-luong', 'Lương', type: 'INCOME'),
  ],
  contacts: const ['Nam', 'Lan', 'Trần Văn Hùng'],
  merchants: const ['Highlands'],
);

void _rules(BoForm form, String text, Map<String, Object?> want) {
  test('${form.id}: "$text"', () {
    final r = boFillRules(form, text, _ctx);
    for (final e in want.entries) {
      expect(r.fields[e.key], e.value, reason: e.key);
    }
  });
}

void main() {
  setUpAll(() => Motion.continuous = false);

  group('offline rules (mirror of POST /ai/fill)', () {
    _rules(BoForm.txExpense, 'ăn trưa 65k', {'amount': 65000, 'category_id': 'c-an', 'note': 'Ăn trưa'});
    _rules(BoForm.txExpense, 'an sang 30k', {'amount': 30000, 'category_id': 'c-an'});
    _rules(BoForm.txExpense, 'cf highlands 55k', {'amount': 55000, 'merchant': 'Highlands'});
    _rules(BoForm.txExpense, 'grab 42k hôm qua', {'amount': 42000, 'category_id': 'c-di', 'date': '2026-11-25'});
    _rules(BoForm.txExpense, 'đổ xăng 100k bằng tiền mặt', {'account_id': 'a-cash'});
    _rules(BoForm.txExpense, 'tiền nước 150k ck vcb', {'amount': 150000, 'category_id': 'c-hd', 'account_id': 'a-vcb'});
    _rules(BoForm.txExpense, 'tiền điện 1tr2', {'amount': 1200000});
    _rules(BoForm.txExpense, 'ăn tối 2 triệu rưỡi', {'amount': 2500000});
    _rules(BoForm.txExpense, 'taxi 120k lúc 7h30 sáng', {'time': '07:30'});
    _rules(BoForm.txExpense, 'cafe 35k thứ 6', {'date': '2026-11-20'});
    _rules(BoForm.txExpense, 'karaoke 600k 15/11', {'amount': 600000, 'date': '2026-11-15'});
    _rules(BoForm.txExpense, '5 củ tiền nhà', {'amount': 5000000, 'category_id': 'c-nha'});
    _rules(BoForm.txIncome, 'lương tháng 11 25tr', {'amount': 25000000, 'category_id': 'c-luong'});
    _rules(BoForm.debtCreate, 'Nam mượn 500k hẹn cuối tháng', {'person': 'Nam', 'direction': 'LENT', 'amount': 500000, 'due_date': '2026-11-30'});
    _rules(BoForm.debtCreate, 'cho Lan vay 2tr', {'person': 'Lan', 'direction': 'LENT', 'amount': 2000000});
    _rules(BoForm.debtCreate, 'mượn Hùng 1tr5 trả thứ 6 tuần sau', {'person': 'Trần Văn Hùng', 'direction': 'BORROWED', 'amount': 1500000, 'due_date': '2026-12-04'});
    _rules(BoForm.debtCreate, 'nam muon 300k', {'person': 'Nam', 'direction': 'LENT', 'amount': 300000});
    _rules(BoForm.debtCreate, 'vay chị Lan 5tr hẹn 15/12', {'person': 'Lan', 'direction': 'BORROWED', 'due_date': '2026-12-15'});
    _rules(BoForm.debtCreate, 'Nam cho mình mượn 3tr', {'direction': 'BORROWED'});
    _rules(BoForm.debtCreate, 'Mai mượn 200k', {'person': 'Mai', 'due_date': null});
    _rules(BoForm.debtRepay, 'Nam trả 200k', {'person': 'Nam', 'direction': 'IN', 'amount': 200000});
    _rules(BoForm.debtRepay, 'trả Lan 500k', {'person': 'Lan', 'direction': 'OUT'});
    _rules(BoForm.transfer, 'chuyển 2tr từ vcb sang momo', {'amount': 2000000, 'from_account_id': 'a-vcb', 'to_account_id': 'a-momo'});
    _rules(BoForm.goal, 'mua xe 50tr trong 12 tháng mỗi tháng 4tr', {'target_amount': 50000000, 'monthly_amount': 4000000, 'target_date': '2027-11-26', 'name': 'Mua xe'});
    _rules(BoForm.budget, 'ăn uống 5tr mỗi tháng', {'category_id': 'c-an', 'amount': 5000000});
    _rules(BoForm.recurring, 'tiền nhà 5tr ngày 5 hàng tháng', {'amount': 5000000, 'frequency': 'MONTHLY', 'day_of_month': 5, 'name': 'Tiền nhà'});
    _rules(BoForm.split, 'lẩu 900k chia với Nam, Hùng và Lan', {'total': 900000, 'people': ['Nam', 'Trần Văn Hùng', 'Lan']});
    _rules(BoForm.contact, 'Nguyễn Văn Bình 0912345678', {'name': 'Nguyễn Văn Bình', 'phone': '0912345678'});
    _rules(BoForm.account, 'Vietcombank số dư 12tr', {'kind': 'BANK', 'opening_balance': 12000000, 'name': 'Vietcombank'});
    _rules(BoForm.planEvent, 'sinh nhật Lan thứ 7 tuần sau dự chi 2tr', {'date': '2026-12-05', 'budget': 2000000, 'title': 'Sinh nhật Lan'});

    test('a bare small amount is unsure (highlighted), a sure one is not', () {
      expect(boFillRules(BoForm.txExpense, 'trà sữa 45', _ctx).low('amount'), isTrue);
      expect(boFillRules(BoForm.txExpense, 'trà sữa 45k', _ctx).low('amount'), isFalse);
    });

    test('the server is asked only when the rules are unsure', () {
      expect(boNeedsAi(BoForm.txExpense, boFillRules(BoForm.txExpense, 'ăn trưa 65k', _ctx), _ctx), isFalse);
      expect(boNeedsAi(BoForm.txExpense, boFillRules(BoForm.txExpense, 'món gì đó', _ctx), _ctx), isTrue);
    });

    test('a receipt photo gives the total, the date and the shop, nothing else', () {
      final r = boFillFromReceipt(
        'HIGHLANDS COFFEE\nPhin sữa đá 39.000\nBánh mì 25.000\nTổng cộng 64.000\nNgày 25/11/2026',
        _ctx,
      );
      expect(r.fields['amount'], 64000);
      expect(r.fields['date'], '2026-11-25');
      expect(r.fields['merchant'], 'Highlands');
      expect(r.fields.keys, isNot(contains('note')));
    });

    test('never throws on odd input', () {
      for (final s in ['', '???', '🙂 50k', '9' * 400, 'thứ 9 ngày 45/13']) {
        expect(() => boFillRules(BoForm.debtCreate, s, _ctx), returnsNormally);
      }
    });
  });

  group('quick entry with Bơ', () {
    testWidgets('defaults are pre-filled on open and marked "Bơ đoán"', (tester) async {
      await openPage(tester, host(const QuickEntryPage(), _BoApi()));
      // The account used most (the bank card of the seeded history) is chosen and tagged, nothing saved.
      expect(find.text('Vietcombank - Ngân hàng'), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsWidgets);
    });

    testWidgets('one sentence fills the form; nothing is saved until Lưu is tapped', (tester) async {
      final api = _BoApi();
      await openPage(tester, host(const QuickEntryPage(), api));
      await tester.enterText(find.byKey(const ValueKey('bo-sentence')), 'ăn trưa 65k bằng tiền mặt hôm qua');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('65.000'), findsOneWidget);
      expect(find.text('Tiền mặt - Tiền mặt'), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-summary')), findsOneWidget);
      // Sure rules: no AI request, and no command at all before the tap.
      expect(api.posts.where((p) => p.path == '/ai/fill'), isEmpty);
      expect(api.commands, isEmpty);

      await tester.scrollUntilVisible(find.text('Lưu giao dịch'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('Lưu giao dịch'));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_CREATE');
      expect(c.payload['amount'], '65000');
      expect(c.payload['account_id'], 'a2');
      expect(c.payload['category_id'], 'c-food');
      final when = DateTime.parse(c.payload['effective_at'] as String).toLocal();
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      expect((when.year, when.month, when.day), (yesterday.year, yesterday.month, yesterday.day));
    });

    testWidgets('an unsure value is highlighted (offline: rules only)', (tester) async {
      final api = _BoApi();
      await openPage(tester, host(const QuickEntryPage(), api));
      await tester.enterText(find.byKey(const ValueKey('bo-sentence')), 'trà sữa 45');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('45.000'), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-low-amount')), findsOneWidget);
      expect(find.text('Bơ đoán, xem lại'), findsWidgets);
      // The rules were unsure, so the server was asked; offline, the rules answer stands.
      expect(api.posts.where((p) => p.path == '/ai/fill'), hasLength(1));
      expect(api.commands, isEmpty);
    });

    testWidgets('unsure rules + online: the server fill is used, unknown ids dropped', (tester) async {
      final api = _BoApi(
        fill: {
          'form': 'tx_expense',
          'ai': true,
          'fields': {'amount': 450000, 'category_id': 'c-move', 'account_id': 'not-mine'},
          'confidence': {'amount': 0.85, 'category_id': 0.8},
          'alternatives': {},
          'questions': ['Bạn trả bằng tài khoản nào?'],
        },
      );
      await openPage(tester, host(const QuickEntryPage(), api));
      await tester.enterText(find.byKey(const ValueKey('bo-sentence')), 'món gì đó 450');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final req = api.posts.singleWhere((p) => p.path == '/ai/fill').body as Map;
      expect(req['form'], 'tx_expense');
      expect(req['text'], 'món gì đó 450');
      expect((req['context'] as Map).keys, isNot(contains('journal')));
      expect(find.text('450.000'), findsOneWidget);
      expect(find.text('Bạn trả bằng tài khoản nào?'), findsOneWidget);
      expect(
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Di chuyển')).selected,
        isTrue,
      );
      expect(api.commands, isEmpty);
    });
  });

  group('debts with Bơ', () {
    testWidgets('"Nam mượn 500k hẹn cuối tháng" fills the whole debt; saved only on tap', (tester) async {
      final api = _BoApi();
      await openPage(tester, host(const Scaffold(body: DebtsView()), api));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Thêm công nợ'));
      await tester.pumpAndSettle();
      // Layer 1: a due date is already proposed.
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsWidgets);

      await tester.enterText(find.byKey(const ValueKey('bo-sentence')), 'Nam mượn 500k hẹn cuối tháng');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('500.000'), findsOneWidget);
      expect(api.commands, isEmpty);

      await tester.ensureVisible(find.text('Lưu công nợ'));
      await tester.tap(find.text('Lưu công nợ'));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'DEBT_CREATE');
      expect(c.payload['direction'], 'RECEIVABLE');
      expect(c.payload['contact_id'], 'k1');
      expect(c.payload['principal'], '500000');
      final now = DateTime.now();
      final end = DateTime(now.year, now.month + 1, 0);
      expect(c.payload['due_date'], '${end.year}-${end.month.toString().padLeft(2, '0')}-${end.day.toString().padLeft(2, '0')}');
    });
  });

  test('BoHistory: usual amount needs two same payments; people from debts', () {
    MomaTx tx(String id, int amount, String merchant) => MomaTx.fromJson({
      'id': id,
      'kind': 'EXPENSE',
      'status': 'POSTED',
      'effective_at': '2026-11-2${id.length}T05:00:00Z',
      'amount': '$amount',
      'account_id': 'a1',
      'category_id': 'c-food',
      'merchant': merchant,
      'version': 1,
    });
    final h = BoHistory(txs: [tx('1', 39000, 'Highlands'), tx('22', 39000, 'Highlands'), tx('333', 65000, 'Cơm')]);
    expect(h.usualAmount(merchant: 'highlands')?.value, 39000);
    expect(h.usualAmount(merchant: 'Cơm'), isNull);
    expect(h.merchants().first, 'Highlands');
    expect(h.amounts(merchant: 'Highlands'), [39000]);
  });
}
