import 'dart:convert';

import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/life_native.dart';
import '../../core/models.dart';
import 'bo_sync.dart';

/// Home-screen widget data (D-033). The app pushes a small JSON payload; native widgets render it offline. With the
/// privacy toggle ("Ẩn chi tiết trên widget") on, titles and habit names are masked BEFORE they leave Dart, so the
/// details are never stored natively.
Map<String, Object?> buildWidgetPayload(DayView day, {int? moodToday, required bool private, required DateTime now}) {
  final events = [...day.events.where((e) => e.kind != 'SLEEP')]..sort((a, b) => a.start.compareTo(b.start));
  LifeEvent? next;
  for (final e in events) {
    final end = e.end ?? e.start.add(const Duration(minutes: 30));
    if (e.status == 'PLANNED' && end.isAfter(now)) {
      next = e;
      break;
    }
  }
  String title(LifeEvent e) => private ? 'Khối thời gian' : e.title;
  String range(LifeEvent e) => e.end == null ? Fmt.time(e.start) : Fmt.range(e.start, e.end!);
  final upcoming = events.where((e) => e.status == 'PLANNED' && !e.start.isBefore(now)).take(3);
  final counted = events.where((e) => e.status != 'SKIPPED');
  return {
    'v': 1,
    'private': private,
    'updated': now.millisecondsSinceEpoch,
    'next': next == null
        ? null
        : {
            'id': next.id,
            'title': title(next),
            'range': range(next),
            'status': next.status,
            'start': next.start.toUtc().toIso8601String(),
            if (next.end != null) 'end': next.end!.toUtc().toIso8601String(),
          },
    'today': {
      'done': counted.where((e) => e.status == 'DONE').length,
      'total': counted.length,
      'blocks': [for (final e in upcoming) {'time': Fmt.time(e.start), 'title': title(e)}],
    },
    'habits': [
      for (final (i, h) in day.habits.where((h) => h.period == 'DAY').take(4).indexed)
        {'id': h.id, 'name': private ? 'Thói quen ${i + 1}' : h.name, 'today': h.today, 'target': h.target},
    ],
    'mood_today': ?moodToday,
    // Bơ's balloon: what is about to start (or just started) and still open.
    'due': [
      for (final e in events.where((e) => e.status == 'PLANNED' && e.start.isAfter(now.subtract(const Duration(minutes: 30)))).take(8))
        {'id': e.id, 'title': title(e), 'time': Fmt.time(e.start), 'start': e.start.millisecondsSinceEpoch},
    ],
  };
}

/// Posts one queued widget action (offline → LiMa's outbox). Event status and moods are idempotent by id; a habit
/// +1 is not, so each action id is applied at most once per flush ([done]) and is only re-queued when it failed.
/// [onBo] receives the answer of a Bơ quick reply (`bo_reply`, ref = domain) so the widget can show Bơ's answer.
Future<bool> applyWidgetAction(LimaApi api, Map<String, Object?> a, {Set<String>? done, Future<void> Function(Map r, String domain)? onBo}) async {
  final id = '${a['id'] ?? ''}';
  final type = '${a['type'] ?? ''}';
  final ref = '${a['ref'] ?? ''}';
  final value = (a['value'] as num?)?.toInt() ?? 0;
  final at = DateTime.fromMillisecondsSinceEpoch((a['at'] as num?)?.toInt() ?? 0);
  if (id.isEmpty || (done?.contains(id) ?? false)) return true;
  final uuid = RegExp(r'^[0-9a-f-]{36}$');
  try {
    switch (type) {
      case 'event_done':
        if (!uuid.hasMatch(ref)) return true;
        await api.post('/life/events', {'id': ref, 'status': 'DONE'});
      case 'event_snooze':
        final s = DateTime.tryParse('${a['start'] ?? ''}'), e = DateTime.tryParse('${a['end'] ?? ''}');
        if (!uuid.hasMatch(ref) || s == null) return true;
        final d = Duration(minutes: value.clamp(5, 120));
        await api.post('/life/events', {'id': ref, 'start_at': s.add(d).toUtc().toIso8601String(), if (e != null) 'end_at': e.add(d).toUtc().toIso8601String()});
      case 'habit_check':
        if (!uuid.hasMatch(ref)) return true;
        await api.post('/life/habits/$ref/check', {'day': Fmt.iso(at), 'delta': 1});
      case 'mood':
        if (value < 1 || value > 5) return true;
        await api.post('/life/mood', {'id': id, 'mood': value, 'at': at.toUtc().toIso8601String(), 'source': 'WIDGET'});
      case 'bo_reply':
        // A Bơ quick reply the server performs; money actions land in MoMa's ledger (shared backend).
        Object? action;
        try {
          action = jsonDecode('${a['action'] ?? ''}');
        } catch (_) {
          return true;
        }
        if (action is! Map || !boPostTypes.contains(action['type'])) return true;
        final r = await api.post('/companion/reply', boReplyBody(action, ref));
        if (r is Map && onBo != null) await onBo(r, ref);
      default:
        return true; // unknown types are dropped
    }
    done?.add(id);
    return true;
  } on ApiException catch (e) {
    return !e.offline && e.code != 'RATE_LIMITED'; // validation errors are dropped, offline / rate limits retried
  }
}

class WidgetSync {
  WidgetSync(this.api, this.native);
  final LimaApi api;
  final LifeNative native;

  Future<bool> private() async => (await api.store.read('widget_private')) == '1';
  Future<void> setPrivate(bool on) async {
    await api.store.write('widget_private', on ? '1' : null);
    await BoSync(api).refresh(); // Bơ hides / shows its lines right away
  }

  Future<void> push(DayView day, {int? moodToday, DateTime? now}) async =>
      native.widgetsUpdate(buildWidgetPayload(day, moodToday: moodToday, private: await private(), now: now ?? DateTime.now()));

  /// Posts actions tapped on widgets while LiMa was closed. Returns how many were applied.
  Future<int> flush() async {
    var n = 0;
    final keep = <Map<String, Object?>>[];
    final done = <String>{};
    final bo = BoSync(api);
    for (final a in await native.widgetsDrainActions()) {
      if (await applyWidgetAction(api, a, done: done, onBo: bo.applyReply)) {
        n++;
      } else {
        keep.add(a);
      }
    }
    if (keep.isNotEmpty) await native.syncLater();
    return n;
  }
}

/// Channel used by the background sync engine (WorkManager → BgSyncWorker).
class BgChannel {
  static const ch = MethodChannel('lima/bg');
  static Future<List<Map<String, Object?>>> drain(String m) async =>
      [for (final x in await ch.invokeMethod<List<Object?>>(m) ?? const []) if (x is Map) x.cast<String, Object?>()];
  static Future<void> requeue(String queue, List<Map<String, Object?>> items) => ch.invokeMethod('requeue', {'queue': queue, 'items': items});
  static Future<void> done(bool ok) => ch.invokeMethod('done', {'ok': ok});
}
