import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'models.dart';

/// Local notifications for the day's blocks, the morning brief and the evening check-in (schedule from
/// GET /life/day `reminders`). Rescheduled on every day load; ids are stable so nothing doubles.
class LimaReminders {
  LimaReminders._();
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static List<Reminder> _day = const [];

  /// Local reminders from other sources (lunar days, rain before the commute), keyed by source. Ids >= 900000.
  static final Map<String, List<Reminder>> extras = {};

  /// Replaces one source's extra reminders and reschedules everything.
  static Future<void> setExtras(String source, List<Reminder> items) async {
    extras[source] = items;
    await schedule(_day);
  }

  static Future<void> init() async {
    if (_ready) return;
    try {
      tzdata.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation('Asia/Ho_Chi_Minh'));
      await _plugin.initialize(settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')));
      await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      _ready = true;
    } catch (_) {
      _ready = false; // tests / unsupported
    }
  }

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails('lima_schedule', 'Lịch trình', channelDescription: 'Nhắc trước mỗi việc, bản tin sáng, nhìn lại buổi tối', importance: Importance.high, priority: Priority.high),
  );

  /// Replaces the pending reminders with `items` (future ones only).
  static Future<void> schedule(List<Reminder> items) async {
    _day = items;
    await init();
    if (!_ready) return;
    try {
      await _plugin.cancelAll();
      final now = DateTime.now();
      final all = [...items.where((x) => x.at.isAfter(now)).take(40), ...extras.values.expand((l) => l).where((x) => x.at.isAfter(now)).take(20)];
      for (final r in all) {
        await _plugin.zonedSchedule(
          id: r.id,
          title: r.title,
          body: r.body,
          scheduledDate: tz.TZDateTime.from(r.at, tz.local),
          notificationDetails: _details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
    } catch (_) {}
  }
}
