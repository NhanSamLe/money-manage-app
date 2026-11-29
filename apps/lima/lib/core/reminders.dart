import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../features/notifications/notices.dart';
import 'api.dart';
import 'models.dart';

/// Local notifications for the day's blocks, the morning brief, the evening check-in (schedule from GET /life/day
/// `reminders`) and local sources (habits, weekly review, weather, lunar days). Every reminder passes the owner's
/// choices first (on/off per type, quiet hours, daily cap of optional nudges) and is recorded in the on-phone inbox
/// ("Thông báo") once its time has come. Ids are stable so nothing doubles.
class LimaReminders {
  LimaReminders._();
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static List<Reminder> _day = const [];
  static Set<int> _mealIds = const {};

  /// Set in main: the inbox store and what a tap opens.
  static NoticeStore? store;

  /// Set in main: where postponed reminders are kept, and the entry point for a button tapped while LiMa is closed.
  static LimaStore? kv;
  static DidReceiveBackgroundNotificationResponseCallback? onBackgroundAction;

  static const actionDone = 'lima_done';
  static const actionLater = 'lima_later';
  static const laterBy = Duration(minutes: 10);
  static const _kLater = 'reminders_later';
  static void Function(String route)? onTap;

  /// Local reminders from other sources (lunar days, rain, habits, weekly review), keyed by source. Ids >= 900000.
  static final Map<String, List<Reminder>> extras = {};

  /// Replaces one source's extra reminders and reschedules everything.
  static Future<void> setExtras(String source, List<Reminder> items) async {
    extras[source] = items;
    await schedule(_day, mealIds: _mealIds);
  }

  static Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation('Asia/Ho_Chi_Minh'));
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@drawable/ic_stat_lima')),
        onDidReceiveNotificationResponse: (r) {
          if (r.actionId == null || r.actionId!.isEmpty) {
            _tapped(r.payload);
          } else {
            onBackgroundAction?.call(r);
          }
        },
        onDidReceiveBackgroundNotificationResponse: onBackgroundAction,
      );
      _ready = true;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) _tapped(launch!.notificationResponse?.payload);
    } catch (_) {
      _ready = false; // tests / unsupported
    }
  }

  static void _tapped(String? payload) {
    final data = decodeAction(payload);
    final route = data != null ? data.route : (payload != null && payload.startsWith('/') ? payload : '/notifications');
    onTap?.call(route);
  }

  static String actionPayload({required String route, required String event, required String title, required String body}) =>
      jsonEncode({'route': route, 'event': event, 'title': title, 'body': body});

  static ({String route, String event, String title, String body})? decodeAction(String? payload) {
    if (payload == null || !payload.startsWith('{')) return null;
    try {
      final j = jsonDecode(payload) as Map;
      final route = '${j['route'] ?? ''}', event = '${j['event'] ?? ''}';
      if (!route.startsWith('/') || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(event)) return null;
      return (route: route, event: event, title: '${j['title'] ?? ''}', body: '${j['body'] ?? ''}');
    } catch (_) {
      return null;
    }
  }

  /// "Xong" marks the block done (queued when offline). "Nhắc lại sau" rings again in 10 minutes.
  static Future<void> handleAction(LimaApi api, String? actionId, String? payload, int id, {DateTime? now}) async {
    final a = decodeAction(payload);
    if (a == null) return;
    final at = now ?? DateTime.now();
    if (actionId == actionDone) {
      await _saveLater(api.store, [for (final l in await _later(api.store, at)) if (l['id'] != id) l]);
      await api.post('/life/events', {'id': a.event, 'status': 'DONE'});
    } else if (actionId == actionLater) {
      final due = at.add(laterBy);
      await _saveLater(api.store, [
        for (final l in await _later(api.store, at))
          if (l['id'] != id) l,
        {'id': id, 'at': due.millisecondsSinceEpoch, 'payload': payload},
      ]);
      await init();
      if (_ready) await _show(id, a.title, a.body, due, payload!, actions: true);
    }
  }

  /// Postponed reminders still ahead (a reschedule cancels everything, so they are put back from here).
  static Future<List<Map<String, Object?>>> _later(LimaStore s, DateTime now) async {
    try {
      final raw = jsonDecode(await s.read(_kLater) ?? '[]') as List;
      return [
        for (final e in raw)
          if (e is Map && (e['at'] as num).toInt() > now.millisecondsSinceEpoch) e.cast<String, Object?>(),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _saveLater(LimaStore s, List<Map<String, Object?>> list) => s.write(_kLater, list.isEmpty ? null : jsonEncode(list));

  /// Asks for the Android 13+ notification permission (first-run setup, with the reason shown first).
  static Future<bool> requestPermission() async {
    await init();
    try {
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission() ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> permitted() async {
    try {
      await init();
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails('lima_schedule', 'Lịch trình', channelDescription: 'Nhắc trước mỗi việc, bản tin sáng, nhìn lại buổi tối', importance: Importance.high, priority: Priority.high),
  );

  static const _actionDetails = NotificationDetails(
    android: AndroidNotificationDetails(
      'lima_schedule',
      'Lịch trình',
      channelDescription: 'Nhắc trước mỗi việc, bản tin sáng, nhìn lại buổi tối',
      importance: Importance.high,
      priority: Priority.high,
      actions: [AndroidNotificationAction(actionDone, 'Xong'), AndroidNotificationAction(actionLater, 'Nhắc lại sau')],
    ),
  );

  static Future<void> _show(int id, String title, String body, DateTime at, String payload, {bool actions = false}) => _plugin.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tz.TZDateTime.from(at, tz.local),
        notificationDetails: actions ? _actionDetails : _details,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: payload,
      );

  /// Replaces the pending reminders with `items` (future ones only) after the owner's choices.
  static Future<void> schedule(List<Reminder> items, {Set<int>? mealIds}) async {
    _day = items;
    if (mealIds != null) _mealIds = mealIds;
    final now = DateTime.now();
    final s = store;
    final prefs = s == null ? const NoticePrefs() : await s.prefs();
    final plan = planNotices([...items.take(40), ...extras.values.expand((l) => l).take(30)], prefs, now: now, mealIds: _mealIds);
    try {
      await s?.setPlanned(plan, now);
    } catch (_) {}
    await init();
    if (!_ready) return;
    try {
      await _plugin.cancelAll();
      final events = {
        for (final i in items)
          if (i.eventId != null) i.id: i.eventId!,
      };
      for (final r in plan) {
        final event = events[r.id];
        await _show(r.id, r.title, r.body, r.at,
            event == null ? r.route : actionPayload(route: r.route, event: event, title: r.title, body: r.body), actions: event != null);
      }
      final saved = kv;
      if (saved != null) {
        for (final l in await _later(saved, now)) {
          final a = decodeAction(l['payload'] as String?);
          if (a == null) continue;
          await _show((l['id'] as num).toInt(), a.title, a.body, DateTime.fromMillisecondsSinceEpoch((l['at'] as num).toInt()), l['payload'] as String, actions: true);
        }
      }
    } catch (_) {}
  }

  /// Re-applies changed notification settings to what is already planned.
  static Future<void> reapply() => schedule(_day);

  /// Sign-out: nothing of this account may pop up any more.
  static Future<void> clear() async {
    _day = const [];
    extras.clear();
    try {
      await store?.clear();
    } catch (_) {}
    try {
      if (_ready) await _plugin.cancelAll();
    } catch (_) {}
  }
}
