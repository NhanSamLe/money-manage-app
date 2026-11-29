import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/money/money.dart';
import '../../core/providers.dart';

/// Reports are cut on the Vietnam calendar (UTC+7), the same way the server cuts `/reports/summary`.
const _vnOffset = Duration(hours: 7);

/// `YYYY-MM` helpers.
int monthYear(String month) => int.parse(month.substring(0, 4));
int monthNumber(String month) => int.parse(month.substring(5, 7));
String monthKey(int year, int month) {
  final d = DateTime(year, month);
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
}

String shiftMonth(String month, int by) =>
    monthKey(monthYear(month), monthNumber(month) + by);

String currentMonthKey() {
  final n = DateTime.now().toUtc().add(_vnOffset);
  return monthKey(n.year, n.month);
}

int daysInMonth(String month) =>
    DateTime.utc(monthYear(month), monthNumber(month) + 1, 0).day;

/// UTC instant of 00:00 Vietnam time on the first day of [month].
DateTime vnMonthStartUtc(String month) =>
    DateTime.utc(monthYear(month), monthNumber(month)).subtract(_vnOffset);

/// Vietnam-local calendar date of a transaction (independent of the phone's time zone).
DateTime vnDate(DateTime instant) => instant.toUtc().add(_vnOffset);

/// Server summary of an arbitrary month (used for the "so với tháng trước" comparison).
final monthSummaryProvider = FutureProvider.autoDispose.family<Summary, String>(
  (ref, month) async {
    final data = await ref
        .watch(apiProvider)
        .get('/reports/summary', query: {'month': month});
    return Summary.fromJson(data as Map<String, dynamic>);
  },
);

/// One month from the server ledger (`GET /reports/month`, RPT-01): per-day totals and income / spending by category,
/// computed with the same rules as the dashboard totals (a split bill counts only the owner's share, fees count,
/// unclassified money is its own row, own-account transfers and "Không tính vào thu chi" never count). One request
/// per month instead of paging every transaction.
class MonthReport {
  MonthReport({
    required this.daily,
    required this.income,
    required this.expense,
    required this.incomeByCategory,
    required this.expenseByCategory,
  });

  factory MonthReport.fromJson(Map<String, dynamic> j, String month) {
    final n = daysInMonth(month);
    final exp = List<int>.filled(n, 0);
    final inc = List<int>.filled(n, 0);
    for (final d in (j['daily'] as List<dynamic>? ?? const [])) {
      final m = d as Map<String, dynamic>;
      final day = int.tryParse((m['day'] as String).substring(8, 10)) ?? 0;
      if (day < 1 || day > n) continue;
      exp[day - 1] += parseVnd('${m['expense'] ?? '0'}');
      inc[day - 1] += parseVnd('${m['income'] ?? '0'}');
    }
    List<CategorySpend> cats(String key) => [
      for (final c in (j[key] as List<dynamic>? ?? const []))
        CategorySpend.fromJson(c as Map<String, dynamic>),
    ];
    return MonthReport(
      daily: DailySeries(expense: exp, income: inc),
      income: parseVnd('${j['income'] ?? '0'}'),
      expense: parseVnd('${j['expense'] ?? '0'}'),
      incomeByCategory: cats('income_by_category'),
      expenseByCategory: cats('expense_by_category'),
    );
  }

  final DailySeries daily;
  final int income;
  final int expense;
  final List<CategorySpend> incomeByCategory;
  final List<CategorySpend> expenseByCategory;
}

final monthReportProvider = FutureProvider.autoDispose
    .family<MonthReport, String>((ref, month) async {
      final data = await ref
          .watch(apiProvider)
          .get('/reports/month', query: {'month': month});
      return MonthReport.fromJson(data as Map<String, dynamic>, month);
    });

/// Per-day totals of one month.
class DailySeries {
  DailySeries({required this.expense, required this.income});
  final List<int> expense;
  final List<int> income;
}

/// Weekly buckets of a month: 1–7, 8–14, 15–21, 22–28, 29–end.
List<({String label, int amount, int from, int to})> weeklyBuckets(
  List<int> daily,
) {
  final out = <({String label, int amount, int from, int to})>[];
  for (var s = 0; s < daily.length; s += 7) {
    final e = (s + 7 > daily.length) ? daily.length : s + 7;
    var sum = 0;
    for (var i = s; i < e; i++) {
      sum += daily[i];
    }
    out.add((label: '${s + 1}–$e', amount: sum, from: s + 1, to: e));
  }
  return out;
}
