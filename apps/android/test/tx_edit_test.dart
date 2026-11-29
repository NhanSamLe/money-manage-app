import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/models.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/features/transactions/transactions_page.dart';
import 'package:moma/features/transactions/tx_sheets.dart';

import 'support/fake_api.dart';

/// FakeApi + the REST calls the edit sheet makes besides commands.
class _EditApi extends FakeApi {
  _EditApi({Map<String, dynamic>? pair})
    : super(
        data: {
          ...FakeApi.defaultData(),
          '/transfers/by-tx/tr1': pair,
          '/transactions/t1/attachments': <Object>[],
          '/transactions/u1/attachments': <Object>[],
          '/transactions/tr1/attachments': <Object>[],
          '/transactions/d1/attachments': <Object>[],
        },
      );

  final posts = <(String, Object)>[];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((path, body));
    if (path == '/ai/classify/suggest') return null; // offline: local keywords
    return {'state': 'REJECTED', 'kept_tx_id': 'kept'};
  }
}

MomaTx _tx(Map<String, dynamic> over) => MomaTx.fromJson({
  'id': 't1',
  'kind': 'EXPENSE',
  'status': 'POSTED',
  'effective_at': '2026-11-27T05:00:00+00:00',
  'amount': '65000',
  'fee': '0',
  'account_id': 'a1',
  'to_account_id': null,
  'category_id': 'c-food',
  'merchant': 'Cơm trưa',
  'note': null,
  'version': 2,
  'related_tx_id': null,
  'contact_id': null,
  'debt_linked': false,
  'source': 'NOTIFICATION',
  ...over,
});

Map<String, dynamic> _leg(String tx, String acc, String name) => {
  'tx_id': tx,
  'kind': 'EXPENSE',
  'status': 'VOID',
  'amount': '65000',
  'effective_at': '2026-11-27T05:00:00+00:00',
  'account_id': acc,
  'account_name': name,
  'institution': name,
  'account_kind': 'BANK',
  'source': 'NOTIFICATION',
};

Future<void> _open(WidgetTester tester, FakeApi api, MomaTx tx) async {
  tester.view.physicalSize = const Size(1080, 4000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiProvider.overrideWithValue(api)],
      child: MaterialApp(
        theme: buildMomaTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: TxEditSheet(tx: tx),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

FilledButton _saveButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const ValueKey('save-edit')));

void main() {
  testWidgets(
    'expense: category only -> TX_ANNOTATE in place, save disabled until something changes',
    (tester) async {
      final api = _EditApi();
      await _open(tester, api, _tx({}));
      expect(find.text('Chi tiêu'), findsOneWidget);
      expect(
        find.text('Loại giao dịch này chỉ sửa được ghi chú.'),
        findsNothing,
      );
      expect(_saveButton(tester).onPressed, isNull);

      await tester.tap(find.text('Di chuyển'));
      await tester.pumpAndSettle();
      expect(_saveButton(tester).onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_ANNOTATE');
      expect(c.payload['category_id'], 'c-move');
    },
  );

  testWidgets(
    'expense: amount change -> TX_CORRECT with an automatic reason (no typing)',
    (tester) async {
      final api = _EditApi();
      await _open(tester, api, _tx({}));
      await tester.enterText(find.byType(TextField).first, '70000');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_CORRECT');
      expect(c.payload['reason'], isNotEmpty);
      final r = c.payload['replacement'] as Map;
      expect(r['kind'], 'EXPENSE');
      expect(r['amount'], '70000');
      expect(r['category_id'], 'c-food');
    },
  );

  testWidgets('zero amount shows an inline error and blocks saving', (
    tester,
  ) async {
    final api = _EditApi();
    await _open(tester, api, _tx({}));
    await tester.enterText(find.byType(TextField).first, '0');
    await tester.pumpAndSettle();
    expect(find.text('Nhập số tiền lớn hơn 0'), findsOneWidget);
    expect(_saveButton(tester).onPressed, isNull);
  });

  testWidgets('kind switch to transfer needs a different receiving account', (
    tester,
  ) async {
    final api = _EditApi();
    await _open(tester, api, _tx({}));
    await tester.tap(find.text('Chuyển khoản'));
    await tester.pumpAndSettle();
    expect(find.text('Chọn tài khoản nhận'), findsWidgets);
    expect(_saveButton(tester).onPressed, isNull);
    expect(find.text('Danh mục'), findsNothing);
  });

  testWidgets(
    'unclassified money-out: picking a category classifies it in place',
    (tester) async {
      final api = _EditApi();
      await _open(
        tester,
        api,
        _tx({
          'id': 'u1',
          'kind': 'UNKNOWN_DEBIT',
          'category_id': null,
          'merchant': null,
          'note': 'An sang banh mi',
        }),
      );
      await tester.tap(find.text('Ăn uống'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_ANNOTATE');
      expect(c.payload['category_id'], 'c-food');
    },
  );

  testWidgets(
    'automatic VCB -> MoMo transfer that was lunch: split back as an expense in one step',
    (tester) async {
      final api = _EditApi(
        pair: {
          'id': 'p1',
          'state': 'AUTO',
          'score': 80,
          'can_undo': true,
          'out': _leg('o1', 'a1', 'Vietcombank'),
          'in': null,
          'synth_account': {
            'account_name': 'MoMo',
            'institution': 'MoMo',
            'account_kind': 'WALLET',
          },
        },
      );
      await _open(
        tester,
        api,
        _tx({
          'id': 'tr1',
          'kind': 'TRANSFER',
          'category_id': null,
          'to_account_id': 'a2',
          'merchant': null,
          'note': 'Ăn Trưa',
        }),
      );
      expect(find.text('Chuyển khoản'), findsOneWidget);
      await tester.tap(find.text('Chi tiêu'));
      await tester.pumpAndSettle();
      expect(find.text('Đây không phải chuyển khoản'), findsOneWidget);
      expect(find.textContaining('Giữ: Vietcombank'), findsOneWidget);
      await tester.tap(find.text('Ăn uống'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      expect(api.commands, isEmpty); // one server step, no TX_CORRECT
      final undo = api.posts.where((p) => p.$1 == '/transfers/p1/undo').single;
      final as = (undo.$2 as Map)['as'] as Map;
      expect(as['keep'], 'out');
      expect(as['category_id'], 'c-food');
      expect(as['note'], 'Ăn Trưa');
      expect(
        as.containsKey('drop_other'),
        isFalse,
      ); // one-leg transfer: nothing to drop
    },
  );

  testWidgets(
    'paired transfer with a wallet copy: "Bỏ, là bản trùng" drops the other leg',
    (tester) async {
      final api = _EditApi(
        pair: {
          'id': 'p2',
          'state': 'AUTO',
          'score': 90,
          'can_undo': true,
          'out': _leg('o2', 'a1', 'Vietcombank'),
          'in': _leg('i2', 'a2', 'MoMo'),
        },
      );
      await _open(
        tester,
        api,
        _tx({
          'id': 'tr1',
          'kind': 'TRANSFER',
          'category_id': null,
          'to_account_id': 'a2',
        }),
      );
      await tester.tap(find.text('Chi tiêu'));
      await tester.pumpAndSettle();
      expect(find.text('Khoản tiền vào MoMo'), findsOneWidget);
      await tester.tap(find.text('Bỏ, là bản trùng'));
      await tester.tap(find.text('Ăn uống'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      final as =
          ((api.posts.where((p) => p.$1 == '/transfers/p2/undo').single.$2
                  as Map)['as'])
              as Map;
      expect(as['drop_other'], isTrue);
      expect(as['keep'], 'out');
    },
  );

  testWidgets(
    'debt-linked: explains and links to the debt, only text fields are saved',
    (tester) async {
      final api = _EditApi();
      await _open(
        tester,
        api,
        _tx({
          'id': 'd1',
          'kind': 'LOAN_GIVEN',
          'debt_linked': true,
          'debt_id': 'debt1',
          'category_id': null,
        }),
      );
      expect(find.text('Khoản thuộc công nợ'), findsOneWidget);
      expect(find.text('Mở khoản nợ'), findsOneWidget);
      expect(find.text('Chi tiêu'), findsNothing);
      await tester.enterText(find.byType(TextField).last, 'Cho Nam mượn');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('save-edit')));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_ANNOTATE');
      expect(c.payload.containsKey('category_id'), isFalse);
      expect(c.payload['note'], 'Cho Nam mượn');
    },
  );

  group('cancelled transactions', () {
    final voidTx = _tx({'id': 'v1', 'status': 'VOID'});
    final liveTx = _tx({'id': 'l1'});

    test('hidden by default, shown with the filter, counted on the badge', () {
      const f = TxFilter();
      expect(f.matches(voidTx), isFalse);
      expect(f.matches(liveTx), isTrue);
      final on = f.copyWith(showVoid: true);
      expect(on.matches(voidTx), isTrue);
      expect(on.count, f.count + 1);
      // other filters keep the choice
      expect(on.copyWith(period: 'MONTH').showVoid, isTrue);
    });
  });
}
