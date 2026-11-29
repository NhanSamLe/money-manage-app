import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import 'insights_logic.dart';

/// Phone usage learning: OFF until the owner turns it on and grants usage access in system settings. Reads the last
/// days live from UsageStatsManager, aggregates on the phone and uploads only daily aggregates.
class UsageSync {
  UsageSync(this.api, this.native);
  final LimaApi api;
  final LifeNative native;

  Future<bool> enabled() async => (await api.store.read('usage_on')) == '1';

  Future<void> enable() => api.store.write('usage_on', '1');

  /// Turning it off deletes the history on the server.
  Future<void> disable() async {
    await api.store.write('usage_on', null);
    await api.delete('/life/usage');
  }

  /// Uploads the aggregates of the last [days] days (including today). Returns the number of days sent.
  Future<int> sync({DateTime? now, int days = 7}) async {
    if (!await enabled() || !await native.usageAccess()) return 0;
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final from = today.subtract(Duration(days: days - 1));
    final raw = await native.usageRead(from, n);
    if (raw == null) return 0;
    final out = [for (var i = 0; i < days; i++) aggregateUsageDay(from.add(Duration(days: i)), raw.sessions, raw.unlocks)]
        .where((d) => (d['total_min'] as int) > 0 || (d['unlocks'] as int) > 0)
        .toList();
    if (out.isEmpty) return 0;
    await api.put('/life/usage', {'days': out});
    return out.length;
  }
}

/// Health Connect sync: day totals, actual sleep / exercise blocks, habit auto-complete (server side).
class HealthSync {
  HealthSync(this.api, this.native);
  final LimaApi api;
  final LifeNative native;

  Future<bool> enabled() async => (await api.store.read('health_on')) == '1';
  Future<void> setEnabled(bool on) => api.store.write('health_on', on ? '1' : null);

  /// Syncs yesterday and today. Returns the habits completed automatically today.
  Future<List<Map<String, Object?>>> sync({DateTime? now}) async {
    if (!await enabled() || await native.healthStatus() != 'ok') return const [];
    if ((await native.healthGranted()).isEmpty) return const [];
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    var done = <Map<String, Object?>>[];
    for (final day in [today.subtract(const Duration(days: 1)), today]) {
      final raw = await native.healthRead(day.subtract(const Duration(hours: 6)), day.add(const Duration(days: 1)));
      if (raw == null) continue;
      final r = await api.post('/life/health', healthBody(day, raw), queueOffline: true);
      if (day == today && r is Map) done = [for (final h in (r['habits_done'] as List? ?? const [])) (h as Map).cast<String, Object?>()];
    }
    return done;
  }
}

final usageSyncProvider = Provider<UsageSync>((ref) => UsageSync(ref.watch(limaApiProvider), ref.watch(lifeNativeProvider)));
final healthSyncProvider = Provider<HealthSync>((ref) => HealthSync(ref.watch(limaApiProvider), ref.watch(lifeNativeProvider)));

/// Weekly usage summary for the review (last 7 days).
final usageWeekProvider = FutureProvider.autoDispose<Map<String, Object?>?>((ref) async {
  final n = DateTime.now();
  final r = await ref.watch(limaApiProvider).get('/life/usage', query: {'from': Fmt.iso(n.subtract(const Duration(days: 6))), 'to': Fmt.iso(n)});
  if (r is! Map) return null;
  final s = (r['summary'] as Map?)?.cast<String, Object?>();
  return s == null || (s['days'] as num? ?? 0) == 0 ? null : s;
});

/// Today's energy curve (inputs from the server, model on the phone).
final energyProvider = FutureProvider.autoDispose<EnergyCurve>((ref) async {
  final r = await ref.watch(limaApiProvider).get('/life/energy', query: {'date': todayIso()});
  return energyModel((r as Map?)?.cast<String, Object?>() ?? const {});
});
