import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/models.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/core/quick_defaults.dart';
import 'package:moma/features/classify/classify_page.dart';
import 'package:moma/features/planning/planning_page.dart';
import 'package:moma/features/reports/report_data.dart';
import 'package:moma/features/sync/listener_health.dart';

import 'support/fake_api.dart';

// Product review 2026-11-29 (D-034): RPT-01 server month report, QE-01 quick entry defaults, SYNC-01 listener health,
// CLS-01 extra choices on "Chọn loại nhanh", NAV-01 "Kế hoạch" tab.

class _Api extends FakeApi {
  _Api(Map<String, dynamic> extra)
    : super(data: {...FakeApi.defaultData(), ...extra});
  final posts = <({String path, Object body})>[];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((path: path, body: body));
    return <String, dynamic>{};
  }
}

Map<String, dynamic> _unclear() => {
  'id': 'u1',
  'kind': 'UNKNOWN_DEBIT',
  'amount': '400000',
  'effective_at': '2026-11-28T05:30:00Z',
  'note': 'CK 0909',
  'merchant': null,
  'version': 2,
  'account_id': 'a1',
  'account_name': 'Vietcombank',
  'institution': 'VCB',
  'suggestions': const [],
};

Widget _app(_Api api, Widget home) => ProviderScope(
  overrides: [apiProvider.overrideWithValue(api)],
  child: MaterialApp.router(
    theme: buildMomaTheme(),
    routerConfig: GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => home),
        GoRoute(
          path: '/settings',
          builder: (_, _) => const Scaffold(body: Text('SETTINGS')),
        ),
        GoRoute(
          path: '/home',
          builder: (_, _) => const Scaffold(body: Text('HOME')),
        ),
      ],
    ),
  ),
);

MomaTx _tx(String id, String account, String? cat, String at) =>
    MomaTx.fromJson({
      'id': id,
      'kind': 'EXPENSE',
      'status': 'POSTED',
      'effective_at': at,
      'amount': '50000',
      'fee': '0',
      'account_id': account,
      'to_account_id': null,
      'category_id': cat,
      'merchant': null,
      'note': null,
      'version': 1,
      'related_tx_id': null,
      'contact_id': null,
      'debt_linked': false,
    });

Account _acc(String id, String kind) => Account.fromJson({
  'id': id,
  'kind': kind,
  'institution': id,
  'name': id,
  'last4': null,
  'balance': '0',
  'version': 1,
  'archived': false,
  'baseline_known': true,
});

void main() {
  group('RPT-01 month report', () {
    test('daily series and both category lists come from the server', () {
      final r = MonthReport.fromJson(
        FakeApi.defaultData()['/reports/month'] as Map<String, dynamic>,
        '2026-11',
      );
      expect(r.daily.expense.length, 30);
      expect(r.daily.expense[26], 250000);
      expect(r.daily.income[25], 15000000);
      expect(r.expense, 250000);
      expect(r.incomeByCategory.single.name, 'Lương');
      expect(r.expenseByCategory.single.amount, 250000);
    });
  });

  group('QE-01 quick entry defaults', () {
    final accounts = [
      _acc('bank', 'BANK'),
      _acc('cash', 'CASH'),
      _acc('card', 'CREDIT_CARD'),
    ];
    DateTime local(int h) => DateTime(2026, 11, 28, h);
    final recent = [
      // mornings: cash and breakfast; evenings: the bank card and dinner
      for (var d = 20; d < 27; d++) ...[
        _tx(
          'm$d',
          'cash',
          'c-breakfast',
          DateTime(2026, 11, d, 7).toUtc().toIso8601String(),
        ),
        _tx(
          'e$d',
          'bank',
          'c-dinner',
          DateTime(2026, 11, d, 20).toUtc().toIso8601String(),
        ),
      ],
      _tx(
        'x',
        'card',
        'c-x',
        DateTime(2026, 11, 25, 7).toUtc().toIso8601String(),
      ),
    ];

    test('account and category follow the time of day', () {
      final morning = quickDefaults(
        recent: recent,
        accounts: accounts,
        income: false,
        now: local(8),
      );
      expect([morning.accountId, morning.categoryId], ['cash', 'c-breakfast']);
      final evening = quickDefaults(
        recent: recent,
        accounts: accounts,
        income: false,
        now: local(21),
      );
      expect([evening.accountId, evening.categoryId], ['bank', 'c-dinner']);
    });

    test('no history: cash first, never a credit card, no category guess', () {
      final d = quickDefaults(
        recent: const [],
        accounts: accounts,
        income: false,
        now: local(12),
      );
      expect([d.accountId, d.categoryId], ['cash', null]);
      final once = quickDefaults(
        recent: [
          _tx(
            'a',
            'bank',
            'c-lunch',
            DateTime(2026, 11, 27, 12).toUtc().toIso8601String(),
          ),
        ],
        accounts: accounts,
        income: false,
        now: local(12),
      );
      expect(
        [once.accountId, once.categoryId],
        ['bank', null],
      ); // one time is not a habit yet
    });
  });

  group('SYNC-01 listener health', () {
    final now = DateTime(2026, 11, 29, 9);
    test(
      'warns after a silent day or when disconnected, only when reading is on',
      () {
        ListenerHealth h({
          bool enabled = true,
          int apps = 2,
          DateTime? last,
          DateTime? conn,
          DateTime? disc,
        }) => ListenerHealth(
          enabled: enabled,
          apps: apps,
          lastAny: last,
          connectedAt: conn,
          disconnectedAt: disc,
        );
        expect(
          h(last: now.subtract(const Duration(hours: 3))).needsAttention(now),
          isFalse,
        );
        expect(
          h(last: now.subtract(const Duration(hours: 25))).needsAttention(now),
          isTrue,
        );
        expect(
          h(
            enabled: false,
            last: now.subtract(const Duration(days: 3)),
          ).needsAttention(now),
          isFalse,
        );
        expect(
          h(
            apps: 0,
            last: now.subtract(const Duration(days: 3)),
          ).needsAttention(now),
          isFalse,
        );
        expect(
          h(
            last: now,
            conn: now.subtract(const Duration(hours: 2)),
            disc: now.subtract(const Duration(hours: 1)),
          ).needsAttention(now),
          isTrue,
        );
        expect(
          lastReadLabel(DateTime(2026, 11, 28, 7, 30)),
          '28/11/2026, 07:30',
        );
        expect(lastReadLabel(null), 'Chưa đọc được lần nào');
      },
    );

    testWidgets(
      'home card shows the last read time and the MIUI settings; asks for a rebind',
      (tester) async {
        final calls = <String>[];
        final last = now.subtract(const Duration(hours: 30));
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('moma/notify_capture'),
          (c) async {
            calls.add(c.method);
            return switch (c.method) {
              'isPermissionGranted' => true,
              'installedSupportedApps' => ['com.VCB'],
              'health' => {
                'connected_at': last.millisecondsSinceEpoch - 1000,
                'disconnected_at': last.millisecondsSinceEpoch,
                'last_any': last.millisecondsSinceEpoch,
                'miui': true,
                'packages': {'com.VCB': last.millisecondsSinceEpoch},
              },
              _ => true,
            };
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('moma/notify_capture'),
            null,
          ),
        );
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: buildMomaTheme(),
              home: Scaffold(body: ListenerHealthCard(now: now)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('MoMa chưa đọc được thông báo ngân hàng'),
          findsOneWidget,
        );
        expect(
          find.text('Lần đọc gần nhất: ${lastReadLabel(last)}'),
          findsOneWidget,
        );
        expect(calls, contains('requestRebind'));
        await tester.tap(find.text('Tự khởi chạy'));
        await tester.tap(find.text('Pin không hạn chế'));
        await tester.pumpAndSettle();
        expect(calls, containsAll(['openAutostart', 'openBatterySettings']));
      },
    );
  });

  group('CLS-01 extra choices on Chọn loại nhanh', () {
    Future<_Api> open(WidgetTester tester, Map<String, dynamic> extra) async {
      final api = _Api({
        '/ai/classify/pending': {
          'total': 1,
          'items': [_unclear()],
        },
        ...extra,
      });
      await tester.pumpWidget(_app(api, const QuickClassifyPage()));
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets(
      '"Không tính vào thu chi" asks once, then excludes with the version',
      (tester) async {
        final api = await open(tester, {});
        expect(find.text('Hoặc đây không phải thu chi'), findsOneWidget);
        await tester.ensureVisible(find.text('Không tính vào thu chi'));
        await tester.tap(find.text('Không tính vào thu chi'));
        await tester.pumpAndSettle();
        expect(find.text('Không tính vào thu chi?'), findsOneWidget);
        await tester.tap(find.text('Đồng ý'));
        await tester.pumpAndSettle();
        expect(api.posts.single.path, '/transactions/u1/exclude');
        expect(api.posts.single.body, {'expected_version': 2});
      },
    );

    testWidgets(
      '"Chuyển giữa tài khoản của tôi" pairs with the other leg when that account reported it',
      (tester) async {
        final api = await open(tester, {
          '/transactions/u1/transfer-candidates': [
            {'id': 'leg2', 'account_id': 'a2'},
          ],
        });
        await tester.ensureVisible(find.text('Chuyển giữa tài khoản của tôi'));
        await tester.tap(find.text('Chuyển giữa tài khoản của tôi'));
        await tester.pumpAndSettle();
        expect(
          find.text('Vietcombank'),
          findsNothing,
        ); // its own account is not offered
        await tester.tap(find.text('Tiền mặt'));
        await tester.pumpAndSettle();
        expect(api.posts.single.path, '/transactions/u1/transfer');
        expect(api.posts.single.body, {'other_tx_id': 'leg2'});
      },
    );

    testWidgets(
      '"Cho vay hoặc trả nợ" books this money as a new loan (DEBT_CREATE from_tx_id)',
      (tester) async {
        final api = await open(tester, {
          '/debts': const [],
          '/contacts': [
            {'id': 'k1', 'alias': 'Hoa', 'version': 1},
          ],
        });
        await tester.ensureVisible(find.text('Cho vay hoặc trả nợ'));
        await tester.tap(find.text('Cho vay hoặc trả nợ'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Bạn cho vay'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Hoa'));
        await tester.pumpAndSettle();
        final c = api.commands.single;
        expect(c.type, 'DEBT_CREATE');
        expect(c.payload['from_tx_id'], 'u1');
        expect(c.payload['direction'], 'RECEIVABLE');
        expect(c.payload['principal'], '400000');
        expect(c.payload['contact_id'], 'k1');
      },
    );
  });

  testWidgets('NAV-01: "Kế hoạch" tab with the settings behind the gear', (
    tester,
  ) async {
    final api = _Api({'/debts': const [], '/contacts': const []});
    await tester.pumpWidget(_app(api, const PlanningTab()));
    await tester.pump();
    expect(find.text('Kế hoạch'), findsOneWidget);
    await tester.tap(find.byTooltip('Cài đặt'));
    await tester.pumpAndSettle();
    expect(find.text('SETTINGS'), findsOneWidget);
  });
}
