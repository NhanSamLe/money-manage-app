import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api.dart';
import 'format.dart';
import 'models.dart';

/// Overridden in main() with the SQLite cache, and in tests with a fake.
final limaApiProvider = Provider<LimaApi>((ref) => LimaApi(LimaStore()));

/// The date the Lịch tab shows (local).
class SelectedDate extends Notifier<DateTime> {
  @override
  DateTime build() => DateTime.now();
  void set(DateTime d) => state = d;
}

final selectedDateProvider = NotifierProvider<SelectedDate, DateTime>(SelectedDate.new);

String todayIso() => Fmt.iso(DateTime.now());

/// One whole day (generated on the server when missing or stale).
final dayProvider = FutureProvider.autoDispose.family<DayView, String>((ref, date) async {
  final data = await ref.watch(limaApiProvider).get('/life/day', query: {'date': date});
  return DayView.fromJson((data as Map).cast<String, dynamic>());
});

final tasksProvider = FutureProvider.autoDispose<List<LifeTask>>((ref) async {
  final data = await ref.watch(limaApiProvider).get('/life/tasks');
  return [for (final e in (data as List? ?? const [])) LifeTask.fromJson((e as Map).cast<String, dynamic>())];
});

final habitsProvider = FutureProvider.autoDispose<List<LifeHabit>>((ref) async {
  final data = await ref.watch(limaApiProvider).get('/life/habits', query: {'date': todayIso()});
  return [for (final e in (data as List? ?? const [])) LifeHabit.fromJson((e as Map).cast<String, dynamic>())];
});

typedef Range = ({String from, String to});

final agendaProvider = FutureProvider.autoDispose.family<({List<AgendaItem> items, Map<String, Map<String, int>> density}), Range>((ref, r) async {
  final data = (await ref.watch(limaApiProvider).get('/life/agenda', query: {'from': r.from, 'to': r.to}) as Map).cast<String, dynamic>();
  return (
    items: [for (final e in (data['items'] as List? ?? const [])) AgendaItem.fromJson((e as Map).cast<String, dynamic>())],
    density: {
      for (final e in ((data['density'] as Map?) ?? const {}).entries)
        '${e.key}': {for (final x in (e.value as Map).entries) '${x.key}': (x.value as num).toInt()},
    },
  );
});

final reviewProvider = FutureProvider.autoDispose<Map<String, dynamic>?>((ref) async {
  final data = await ref.watch(limaApiProvider).get('/life/review');
  return data == null ? null : (data as Map).cast<String, dynamic>();
});

/// Refresh everything that a write may have changed.
void refreshLife(WidgetRef ref) {
  ref.invalidate(dayProvider);
  ref.invalidate(tasksProvider);
  ref.invalidate(habitsProvider);
  ref.invalidate(agendaProvider);
}
