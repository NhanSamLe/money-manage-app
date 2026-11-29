import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/providers.dart';

/// Monday of the week containing [d] (local date).
DateTime weekStartOf(DateTime d) {
  final day = DateTime(d.year, d.month, d.day);
  return day.subtract(Duration(days: day.weekday - 1));
}

/// ISO week number (week 48 = 23/11 to 29/11/2026).
int isoWeek(DateTime d) {
  final day = DateTime(d.year, d.month, d.day);
  final thursday = day.add(Duration(days: 4 - day.weekday));
  final firstThursday = DateTime(thursday.year, 1, 4);
  return 1 + thursday.difference(weekStartOf(firstThursday)).inDays ~/ 7;
}

/// "Tuần 48" and "23/11 đến 29/11".
({String title, String range}) weekLabel(DateTime start) {
  String dm(DateTime d) => '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
  return (title: 'Tuần ${isoWeek(start)}', range: '${dm(start)} đến ${dm(start.add(const Duration(days: 6)))}');
}

/// Order and Vietnamese names of the time-breakdown kinds.
const reviewKinds = {'STUDY': 'Học', 'WORK': 'Làm việc', 'SPORT': 'Vận động', 'SLEEP': 'Ngủ', 'REST': 'Nghỉ', 'MEAL': 'Ăn uống', 'COMMUTE': 'Di chuyển', 'SOCIAL': 'Xã hội'};

/// One metric card: value, optional detail line, change vs last period, 7-day series (null = no data that day).
class Metric {
  const Metric({required this.value, this.detail, this.delta, this.series = const [], this.upIsGood = true});
  final String value;
  final String? detail;

  /// Signed change vs the previous period, already formatted ("+1 giờ 20 phút"); null when unknown.
  final ({String text, bool up})? delta;
  final List<double?> series;
  final bool upIsGood;
}

/// Everything the "Tổng kết" tab shows for one week, computed from the API payloads. Pure (tested).
class WeekSummary {
  WeekSummary({
    required this.start,
    required this.minutes,
    required this.score,
    required this.scoreDelta,
    required this.headline,
    required this.metrics,
    required this.summary,
    required this.suggestions,
    required this.expenseTotal,
    required this.hasReview,
  });

  final DateTime start;
  final Map<String, int> minutes;
  final int? score;
  final int? scoreDelta;
  final String headline;
  final Map<String, Metric> metrics;
  final String? summary;
  final List<String> suggestions;
  final int? expenseTotal;
  final bool hasReview;

  int get totalMinutes => minutes.values.fold(0, (a, b) => a + b);

  /// Nothing at all to show for this week.
  bool get empty => totalMinutes == 0 && metrics.isEmpty && score == null;

  static int _i(Object? v) => (v as num?)?.toInt() ?? 0;

  /// Habits done % and blocks done vs planned, averaged over what exists.
  static int? scoreOf(Map<String, dynamic>? stats) {
    if (stats == null) return null;
    final parts = <double>[];
    final habits = (stats['habits'] as List? ?? const []).whereType<Map>().toList();
    if (habits.isNotEmpty) {
      var want = 0.0, got = 0.0;
      for (final h in habits) {
        final target = _i(h['target']).clamp(1, 100);
        final goal = h['period'] == 'WEEK' ? target : target * 7;
        want += goal;
        got += _i(h['done']).clamp(0, goal);
      }
      if (want > 0) parts.add(got / want);
    }
    final ev = (stats['events'] as Map?) ?? const {};
    final planned = _i(ev['planned']) + _i(ev['done']) + _i(ev['skipped']);
    if (planned > 0) parts.add(_i(ev['done']) / planned);
    if (parts.isEmpty) return null;
    return (parts.reduce((a, b) => a + b) / parts.length * 100).round();
  }

  static ({String text, bool up})? _delta(num? now, num? before, String Function(num) fmt) {
    if (now == null || before == null) return null;
    final d = now - before;
    if (d == 0) return (text: 'Không đổi', up: true);
    return (text: '${d > 0 ? '▲' : '▼'} ${fmt(d.abs())}', up: d > 0);
  }

  static List<double?> _series(DateTime start, Map<String, double> byDay) => [
        for (var i = 0; i < 7; i++) byDay[Fmt.iso(start.add(Duration(days: i)))],
      ];

  static double? _avg(Iterable<double?> xs) {
    final v = xs.whereType<double>().toList();
    return v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;
  }

  static String hours(double h) => Fmt.duration((h * 60).round());

  factory WeekSummary.build({
    required DateTime start,
    Map<String, dynamic>? review,
    Map<String, dynamic>? previous,
    List<Object?> health = const [],
    List<Object?> prevHealth = const [],
    List<Object?> moods = const [],
    List<Object?> focus = const [],
    List<Object?> usage = const [],
  }) {
    final stats = (review?['stats'] as Map?)?.cast<String, dynamic>();
    final prevStats = (previous?['stats'] as Map?)?.cast<String, dynamic>();
    final mins = (stats?['minutes'] as Map?) ?? const {};
    final minutes = {for (final k in reviewKinds.keys) k: _i(mins[k])};
    final metrics = <String, Metric>{};

    // Sleep: Health Connect nights first, otherwise the SLEEP blocks of the review.
    final sleepByDay = <String, double>{};
    final bedtimes = <int>[];
    for (final h in health.whereType<Map>()) {
      final m = _i(h['sleep_min']);
      if (m > 0) sleepByDay['${h['day']}'] = m / 60;
      final st = DateTime.tryParse('${h['sleep_start'] ?? ''}')?.toLocal();
      if (st != null) bedtimes.add(st.hour < 12 ? st.hour * 60 + st.minute + 1440 : st.hour * 60 + st.minute);
    }
    if (sleepByDay.isEmpty) {
      for (final s in (stats?['sleep'] as List? ?? const []).whereType<Map>()) {
        final hrs = (s['hours'] as num?)?.toDouble() ?? 0;
        if (hrs > 0) sleepByDay['${s['day']}'] = hrs;
        final b = RegExp(r'^(\d{2}):(\d{2})$').firstMatch('${s['bed'] ?? ''}');
        if (b != null) {
          final hh = int.parse(b.group(1)!), mm = int.parse(b.group(2)!);
          bedtimes.add(hh < 12 ? hh * 60 + mm + 1440 : hh * 60 + mm);
        }
      }
    }
    final prevSleep = _avg([
      for (final h in prevHealth.whereType<Map>())
        if (_i(h['sleep_min']) > 0) _i(h['sleep_min']) / 60,
      if (prevHealth.isEmpty)
        for (final s in (prevStats?['sleep'] as List? ?? const []).whereType<Map>())
          if (((s['hours'] as num?) ?? 0) > 0) (s['hours'] as num).toDouble(),
    ]);
    final sleepAvg = _avg(sleepByDay.values);
    final goodNights = sleepByDay.values.where((h) => h >= 7).length;
    if (sleepAvg != null) {
      String? bed;
      if (bedtimes.isNotEmpty) {
        final avg = (bedtimes.reduce((a, b) => a + b) / bedtimes.length).round() % 1440;
        bed = 'Đi ngủ lúc ${(avg ~/ 60).toString().padLeft(2, '0')}:${(avg % 60).toString().padLeft(2, '0')}';
      }
      metrics['sleep'] = Metric(value: '${hours(sleepAvg)} mỗi đêm', detail: bed, delta: _delta(sleepAvg, prevSleep, (d) => hours(d.toDouble())), series: _series(start, sleepByDay));
    }

    final steps = <String, double>{for (final h in health.whereType<Map>()) if (_i(h['steps']) > 0) '${h['day']}': _i(h['steps']).toDouble()};
    final prevSteps = _avg([for (final h in prevHealth.whereType<Map>()) if (_i(h['steps']) > 0) _i(h['steps']).toDouble()]);
    final stepsAvg = _avg(steps.values);
    if (stepsAvg != null) {
      metrics['steps'] = Metric(value: '${Fmt.money(stepsAvg.round()).replaceAll(' ₫', '')} bước mỗi ngày', delta: _delta(stepsAvg.round(), prevSteps?.round(), (d) => '${Fmt.money(d).replaceAll(' ₫', '')} bước'), series: _series(start, steps));
    }

    final moodSum = <String, double>{}, moodN = <String, int>{};
    for (final m in moods.whereType<Map>()) {
      final at = DateTime.tryParse('${m['at'] ?? ''}')?.toLocal();
      final v = (m['mood'] as num?)?.toDouble();
      if (at == null || v == null) continue;
      final k = Fmt.iso(at);
      moodSum[k] = (moodSum[k] ?? 0) + v;
      moodN[k] = (moodN[k] ?? 0) + 1;
    }
    final moodByDay = {for (final k in moodSum.keys) k: moodSum[k]! / moodN[k]!};
    final moodAvg = _avg(moodByDay.values);
    if (moodAvg != null) {
      metrics['mood'] = Metric(value: '${moodAvg.toStringAsFixed(1).replaceAll('.', ',')}/5', detail: '${moodN.values.fold(0, (a, b) => a + b)} lần ghi', series: _series(start, moodByDay));
    }

    final focusByDay = <String, double>{};
    for (final f in focus.whereType<Map>()) {
      final at = DateTime.tryParse('${f['started_at'] ?? ''}')?.toLocal();
      if (at == null) continue;
      final k = Fmt.iso(at);
      focusByDay[k] = (focusByDay[k] ?? 0) + _i(f['actual_min'] ?? f['planned_min']);
    }
    final focusTotal = focusByDay.values.fold(0.0, (a, b) => a + b);
    if (focusTotal > 0) metrics['focus'] = Metric(value: Fmt.duration(focusTotal.round()), detail: '${focus.length} phiên', series: _series(start, focusByDay));

    final score = scoreOf(stats);
    final habitsList = (stats?['habits'] as List? ?? const []).whereType<Map>().toList();
    if (habitsList.isNotEmpty) {
      final pct = scoreOf({'habits': habitsList});
      final prevPct = scoreOf({'habits': prevStats?['habits'] ?? const []});
      if (pct != null) metrics['habits'] = Metric(value: Fmt.percent(pct), detail: '${habitsList.length} thói quen', delta: _delta(pct, prevPct, (d) => Fmt.percent(d)));
    }

    final useByDay = <String, double>{}, late = <double>[];
    for (final u in usage.whereType<Map>()) {
      final t = _i(u['total_min']);
      if (t > 0) useByDay['${u['day']}'] = t.toDouble();
      late.add(_i(u['late_night_min']).toDouble());
    }
    final useAvg = _avg(useByDay.values);
    if (useAvg != null) {
      final lateAvg = _avg(late) ?? 0;
      metrics['phone'] = Metric(value: '${Fmt.duration(useAvg.round())} mỗi ngày', detail: lateAvg >= 1 ? 'Đêm khuya ${Fmt.duration(lateAvg.round())}' : null, series: _series(start, useByDay), upIsGood: false);
    }

    final prevScore = scoreOf(prevStats);
    final nights = sleepByDay.length;
    final headline = nights > 0
        ? 'Tuần này bạn ngủ đủ $goodNights/$nights đêm'
        : score != null
            ? 'Tuần này bạn hoàn thành $score% kế hoạch'
            : minutes.values.any((m) => m > 0)
                ? 'Tuần này bạn ghi lại ${Fmt.duration(minutes.values.fold(0, (a, b) => a + b))}'
                : 'Chưa đủ dữ liệu tuần này';
    final money = (stats?['money'] as Map?)?['expense_total'];
    final expense = money == null ? null : int.tryParse('$money'.split('.').first);
    return WeekSummary(
      start: start,
      minutes: minutes,
      score: score,
      scoreDelta: score != null && prevScore != null ? score - prevScore : null,
      headline: headline,
      metrics: metrics,
      summary: (review?['summary'] as String?)?.trim().isNotEmpty == true ? (review!['summary'] as String).trim() : null,
      suggestions: [for (final s in (review?['suggestions'] as List? ?? const [])) '$s'],
      expenseTotal: expense,
      hasReview: review != null,
    );
  }
}

Future<Object?> _quiet(Future<Object?> f) async {
  try {
    return await f;
  } on ApiException {
    return null;
  }
}

/// Loads one week (review, previous week's review, health, moods, focus, phone usage). A week without any of them
/// is an empty week, not an error; only a failure of the review itself with nothing else is an error.
final weekSummaryProvider = FutureProvider.autoDispose.family<WeekSummary, DateTime>((ref, start) async {
  final api = ref.watch(limaApiProvider);
  final end = start.add(const Duration(days: 6));
  final prevStart = start.subtract(const Duration(days: 7));
  final range = {'from': Fmt.iso(start), 'to': Fmt.iso(end)};
  Object? review;
  Object? reviewError;
  try {
    review = await api.get('/life/review', query: {'week_start': Fmt.iso(start)});
  } on ApiException catch (e) {
    reviewError = e;
  }
  final rest = await Future.wait([
    _quiet(api.get('/life/review', query: {'week_start': Fmt.iso(prevStart)})),
    _quiet(api.get('/life/health', query: range)),
    _quiet(api.get('/life/health', query: {'from': Fmt.iso(prevStart), 'to': Fmt.iso(prevStart.add(const Duration(days: 6)))})),
    _quiet(api.get('/life/mood', query: range)),
    _quiet(api.get('/life/focus', query: range)),
    _quiet(api.get('/life/usage', query: range)),
  ]);
  List<Object?> list(Object? v) => v is List ? v : const [];
  final s = WeekSummary.build(
    start: start,
    review: review is Map ? review.cast<String, dynamic>() : null,
    previous: rest[0] is Map ? (rest[0] as Map).cast<String, dynamic>() : null,
    health: list(rest[1]),
    prevHealth: list(rest[2]),
    moods: list(rest[3]),
    focus: list(rest[4]),
    usage: rest[5] is Map ? list((rest[5] as Map)['days']) : const [],
  );
  if (reviewError != null && s.empty) throw reviewError;
  return s;
});
