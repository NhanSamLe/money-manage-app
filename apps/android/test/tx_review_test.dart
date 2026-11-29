import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/models.dart';
import 'package:moma/core/money/money.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/core/tx_search.dart';
import 'package:moma/features/transactions/transactions_page.dart';
import 'package:moma/features/transactions/tx_detail_page.dart';
import 'package:moma/features/transactions/tx_sheets.dart';

import 'support/fake_api.dart';

// Product review 2026-11-29: TX-01 (server search + totals), TX-02 (one rule for cancelled rows), TX-03 (type
// labels), TX-04 (open any transaction by id), AUTO-04 ("Khoản này sai?" instead of cancelling bank money).

Map<String, dynamic> _row(String id, Map<String, dynamic> over) => {
  'id': id,
  'kind': 'EXPENSE',
  'status': 'POSTED',
  'effective_at': '2026-11-27T05:00:00+00:00',
  'amount': '65000',
  'fee': '0',
  'account_id': 'a1',
  'to_account_id': null,
  'category_id': 'c-food',
  'merchant': 'Cơm tấm',
  'note': null,
  'version': 2,
  'related_tx_id': null,
  'contact_id': null,
  'debt_linked': false,
  'source': 'BANK',
  ...over,
};

class _Api extends FakeApi {
  _Api([Map<String, dynamic> extra = const {}])
    : super(data: {...FakeApi.defaultData(), ...extra});
  final posts = <(String, Object)>[];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((path, body));
    return {'ok': true};
  }
}

Widget _app(FakeApi api, Widget home) => ProviderScope(
  overrides: [apiProvider.overrideWithValue(api)],
  child: MaterialApp.router(
    theme: buildMomaTheme(),
    routerConfig: GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => home)],
    ),
  ),
);

Future<void> _tall(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 4200);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  test('TX-03: every money-in / money-out type has its own label', () {
    expect(txKindLabel('EXPENSE'), 'Chi tiêu');
    expect(txKindLabel('INCOME'), 'Thu nhập');
    expect(txKindLabel('REFUND_EXPENSE'), isNot('Giao dịch'));
  });

  test(
    'TX-01: filters become server query params (local days, end day included)',
    () {
      final p = TxQuery(
        kind: 'EXPENSE',
        from: DateTime(2026, 10, 1),
        to: DateTime(2026, 10, 31),
        categoryId: 'c-food',
        q: '  com tam ',
      ).toParams();
      expect(p['kinds'], 'EXPENSE');
      expect(p['include_void'], '0');
      expect(p['from'], DateTime(2026, 10, 1).toUtc().toIso8601String());
      expect(p['to'], DateTime(2026, 11, 1).toUtc().toIso8601String());
      expect(p['categories'], 'c-food');
      expect(p['q'], 'com tam');
      expect(const TxQuery(showVoid: true).toParams()['include_void'], '1');
      expect(
        const TxQuery(kind: 'ALL').toParams().containsKey('kinds'),
        isFalse,
      );
      expect(const TxQuery(q: 'a'), const TxQuery(q: 'a'));
    },
  );

  testWidgets(
    'TX-01/02: totals and chip counts come from the server for every match; search and type go to the server',
    (tester) async {
      await _tall(tester);
      final api = _Api();
      api.search = (q) => (
        items: [_row('s1', {})],
        meta: {
          'server_filter': true,
          'totals': {'income': '15000000', 'expense': '4100000', 'count': 12},
          'counts': {'all': 12, 'expense': 9, 'income': 3, 'transfer': 0},
        },
      );
      await tester.pumpWidget(
        _app(api, const Scaffold(body: TransactionsPage())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chi tiêu (9)'), findsOneWidget);
      expect(find.text('Thu nhập (3)'), findsOneWidget);
      expect(find.text('12 giao dịch'), findsOneWidget);
      expect(find.text('-${formatVnd(4100000)}'), findsOneWidget);
      expect(find.text('+${formatVnd(15000000)}'), findsOneWidget);
      expect(
        api.searches.last['include_void'],
        '0',
      ); // cancelled hidden by default

      await tester.enterText(
        find.byKey(const ValueKey('tx-search')),
        'com tam',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(api.searches.last['q'], 'com tam');

      await tester.ensureVisible(
        find.text('Thu nhập (3)'),
      ); // chips scroll sideways
      await tester.pumpAndSettle();
      await tester.tap(find.text('Thu nhập (3)'));
      await tester.pumpAndSettle();
      expect(api.searches.last['kinds'], 'INCOME');
      expect(find.text('3 giao dịch'), findsOneWidget);
    },
  );

  testWidgets(
    'TX-02 offline / older server: the loaded list is filtered with the same rule (cancelled hidden, not counted)',
    (tester) async {
      await _tall(tester);
      final api = _Api({
        '/transactions': [
          _row('t1', {'amount': '65000'}),
          _row('t9', {'amount': '999000', 'status': 'VOID'}),
        ],
      });
      await tester.pumpWidget(
        _app(api, const Scaffold(body: TransactionsPage())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chi tiêu (1)'), findsOneWidget);
      expect(find.text('1 giao dịch'), findsOneWidget);
      expect(find.text('-${formatVnd(65000)}'), findsWidgets);
      expect(find.textContaining('999.000'), findsNothing);
    },
  );

  testWidgets(
    'TX-04: a transaction not in the loaded list opens from the server, following an edit to the current one',
    (tester) async {
      await _tall(tester);
      final api = _Api({
        '/transactions/old1': {
          'tx': _row('old1', {'status': 'VOID'}),
          'current': _row('new1', {'amount': '70000', 'version': 1}),
        },
        '/transactions/new1': {
          'tx': _row('new1', {'amount': '70000', 'version': 1}),
          'current': _row('new1', {'amount': '70000', 'version': 1}),
        },
      });
      await tester.pumpWidget(_app(api, const TxDetailPage(txId: 'old1')));
      await tester.pumpAndSettle();
      expect(find.text('Không tìm thấy giao dịch'), findsNothing);
      expect(find.text('-${formatVnd(70000)}'), findsOneWidget);
      expect(find.text('Chi tiêu'), findsOneWidget); // "Loại" row (TX-03)
      expect(find.text('Đã hủy (còn lưu lịch sử)'), findsNothing);
    },
  );

  testWidgets(
    'AUTO-04: bank money offers "Khoản này sai?" instead of cancelling; "Không tính vào thu chi" keeps the balance',
    (tester) async {
      await _tall(tester);
      final api = _Api();
      final tx = MomaTx.fromJson(_row('tb', {}));
      await tester.pumpWidget(_app(api, TxDetailPage(txId: 'tb', initial: tx)));
      await tester.pumpAndSettle();
      expect(find.text('Hủy giao dịch'), findsNothing);
      await tester.tap(find.text('Khoản này sai?'));
      await tester.pumpAndSettle();
      expect(find.text('Trùng với khoản khác'), findsOneWidget);
      expect(find.text('Chuyển giữa tài khoản của tôi'), findsOneWidget);
      expect(find.text('Sửa thông tin'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('fix-exclude')));
      await tester.pumpAndSettle();
      expect(find.text('Không tính vào thu chi?'), findsOneWidget);
      await tester.tap(find.text('Không tính'));
      await tester.pumpAndSettle();
      expect(api.posts.single.$1, '/transactions/tb/exclude');
      expect(api.posts.single.$2, {'expected_version': 2});
      expect(api.commands, isEmpty); // no TX_REVERSE
    },
  );

  testWidgets(
    'AUTO-04: "Chuyển giữa tài khoản của tôi" with no other side recorded books it against the picked own account',
    (tester) async {
      await _tall(tester);
      final api = _Api({'/transactions/tb/transfer-candidates': <Object>[]});
      final tx = MomaTx.fromJson(
        _row('tb', {'kind': 'UNKNOWN_DEBIT', 'category_id': null}),
      );
      await tester.pumpWidget(_app(api, TxDetailPage(txId: 'tb', initial: tx)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Khoản này sai?'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('fix-transfer')));
      await tester.pumpAndSettle();
      expect(find.text('Chuyển sang tài khoản nào?'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pick-account-a1')),
        findsNothing,
      ); // its own account
      await tester.tap(find.byKey(const ValueKey('pick-account-a2')));
      await tester.pumpAndSettle();
      expect(api.posts.single.$1, '/transactions/tb/transfer');
      expect(api.posts.single.$2, {'account_id': 'a2'});
    },
  );

  testWidgets(
    'AUTO-04: a paired transfer has no cancel button (Tách ra above); its edit sheet locks amount, account and date',
    (tester) async {
      await _tall(tester);
      final api = _Api();
      final tx = MomaTx.fromJson(
        _row('tp', {
          'kind': 'TRANSFER',
          'category_id': null,
          'to_account_id': 'a2',
          'pair_id': 'p1',
        }),
      );
      await tester.pumpWidget(_app(api, TxDetailPage(txId: 'tp', initial: tx)));
      await tester.pumpAndSettle();
      expect(find.text('Hủy giao dịch'), findsNothing);
      expect(find.text('Khoản này sai?'), findsNothing);
      expect(
        find.text('Muốn bỏ ghép hoặc bỏ gộp, bấm Tách ra ở trên.'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        _app(
          api,
          Scaffold(
            body: SingleChildScrollView(child: TxEditSheet(tx: tx)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chuyển khoản MoMa đã ghép'), findsOneWidget);
      expect(find.byKey(const ValueKey('edit-time')), findsNothing);
    },
  );

  testWidgets(
    'AUTO-04: money left out of income / spending can be counted again',
    (tester) async {
      await _tall(tester);
      final api = _Api();
      final tx = MomaTx.fromJson(
        _row('ta', {
          'kind': 'ADJUSTMENT',
          'category_id': null,
          'related_tx_id': 'tb',
          'excluded': true,
          'flow': 'out',
          'note': 'Trả hộ bạn',
        }),
      );
      await tester.pumpWidget(_app(api, TxDetailPage(txId: 'ta', initial: tx)));
      await tester.pumpAndSettle();
      expect(find.text('Không tính vào thu chi'), findsWidgets);
      expect(find.text('-${formatVnd(65000)}'), findsOneWidget);
      expect(find.text('Hủy giao dịch'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('include-again')));
      await tester.pumpAndSettle();
      final c = api.commands.single;
      expect(c.type, 'TX_CORRECT');
      final r = c.payload['replacement'] as Map;
      expect(r['kind'], 'UNKNOWN_DEBIT');
      expect(r['amount'], '65000');
      expect(r['note'], 'Trả hộ bạn');
    },
  );

  testWidgets('manual transactions keep "Hủy giao dịch"', (tester) async {
    await _tall(tester);
    final tx = MomaTx.fromJson(_row('tm', {'source': 'MANUAL'}));
    await tester.pumpWidget(
      _app(_Api(), TxDetailPage(txId: 'tm', initial: tx)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hủy giao dịch'), findsOneWidget);
    expect(find.text('Khoản này sai?'), findsNothing);
  });
}
