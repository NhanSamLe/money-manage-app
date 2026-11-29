import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../features/notifications/notices.dart';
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
        onDidReceiveNotificationResponse: (r) => _tapped(r.payload),
      );
      _ready = true;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) _tapped(launch!.notificationResponse?.payload);
    } catch (_) {
      _ready = false; // tests / unsupported
    }
  }

  static void _tapped(String? payload) {
    final route = payload != null && payload.startsWith('/') ? payload : '/notifications';
    onTap?.call(route);
  }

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
      for (final r in plan) {
        await _plugin.zonedSchedule(
          id: r.id,
          title: r.title,
          body: r.body,
          scheduledDate: tz.TZDateTime.from(r.at, tz.local),
          notificationDetails: _details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: r.route,
        );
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
