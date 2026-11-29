import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/models.dart';
import 'package:moma/features/dashboard/unclassified_note.dart';

void main() {
  test(
    'Summary parses the unclassified part (migration 028) and the bucket',
    () {
      final s = Summary.fromJson({
        'income': '300000',
        'expense': '1450000',
        'net_worth': '0',
        'accounts_unknown_baseline': 0,
        'expense_by_category': [
          {
            'category_id': 'c1',
            'name': 'Ăn uống',
            'icon': 'restaurant',
            'amount': '200000',
            'unclassified': false,
          },
          {
            'category_id': null,
            'name': 'Chưa phân loại',
            'icon': 'help',
            'amount': '1250000',
            'unclassified': true,
          },
        ],
        'unclassified_expense': '1250000',
        'unclassified_expense_count': 3,
        'unclassified_income': '0',
        'unclassified_income_count': 0,
      });
      expect(s.expense, 1450000);
      expect(s.unclassifiedExpense, 1250000);
      expect(s.unclassifiedExpenseCount, 3);
      expect(s.byCategory.last.unclassified, isTrue);
      expect(s.byCategory.last.categoryId, isNull);
    },
  );

  test('older servers without the new fields still parse (zeros)', () {
    final s = Summary.fromJson({
      'income': '0',
      'expense': '0',
      'net_worth': '0',
      'accounts_unknown_baseline': 0,
      'expense_by_category': [],
    });
    expect(s.unclassifiedExpense, 0);
    expect(s.unclassifiedExpenseCount, 0);
  });

  testWidgets('note shows amount and count, one tap opens Chọn loại nhanh', (
    tester,
  ) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              const Scaffold(body: UnclassifiedNote(amount: 1250000, count: 3)),
        ),
        GoRoute(
          path: '/classify',
          builder: (_, _) => const Scaffold(body: Text('CLASSIFY')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: buildMomaTheme(), routerConfig: router),
    );
    await tester.pumpAndSettle();
    expect(find.text('Trong đó chưa phân loại'), findsOneWidget);
    expect(find.textContaining('1.250.000'), findsOneWidget);
    expect(find.text('3 khoản'), findsOneWidget);
    expect(find.textContaining('·'), findsNothing);
    await tester.tap(find.text('Chọn loại'));
    await tester.pumpAndSettle();
    expect(find.text('CLASSIFY'), findsOneWidget);
  });

  testWidgets('hidden amounts are masked', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMomaTheme(),
        home: const Scaffold(
          body: UnclassifiedNote(amount: 1250000, count: 3, hidden: true),
        ),
      ),
    );
    expect(find.text('********'), findsOneWidget);
    expect(find.textContaining('1.250.000'), findsNothing);
  });
}
