import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/providers.dart';

/// Kinds of reminder LiMa shows on the phone. Each can be turned off in Cài đặt > Thông báo.
enum NoticeType {
  block('Lịch trình', 'Nhắc trước mỗi việc trong lịch', Symbols.event_rounded, '/'),
  meal('Bữa ăn', 'Nhắc trước bữa sáng, trưa, tối', Symbols.restaurant_rounded, '/'),
  brief('Bản tin sáng', 'Kế hoạch hôm nay khi bạn thức dậy', Symbols.wb_sunny_rounded, '/'),
  habits('Thói quen', 'Buổi tối, khi còn thói quen chưa xong', Symbols.repeat_rounded, '/habits'),
  checkin('Nhìn lại buổi tối', 'Đánh dấu việc đã xong trong ngày', Symbols.task_alt_rounded, '/review'),
  review('Tổng kết tuần', 'Tối Chủ nhật', Symbols.insights_rounded, '/review'),
  replies('Tin nhắn chưa trả lời', 'Nhắc trả lời tin nhắn quan trọng', Symbols.chat_rounded, '/integrations'),
  weather('Thời tiết', 'Trời có thể mưa trước khi bạn ra ngoài', Symbols.rainy_rounded, '/'),
  lunar('Ngày âm lịch', 'Rằm, mùng 1, giỗ, sinh nhật âm lịch', Symbols.dark_mode_rounded, '/lunar');

  const NoticeType(this.label, this.detail, this.icon, this.route);
  final String label;
  final String detail;
  final IconData icon;
  final String route;

  /// Optional nudges count against the daily cap; the schedule itself (blocks, meals, morning brief) never does.
  bool get capped => this != block && this != meal && this != brief;

  static NoticeType? byName(String? n) => values.where((t) => t.name == n).firstOrNull;

  /// The reminder's kind from /life/day (BLOCK / BRIEF / CHECKIN) or a local source (WEATHER, LUNAR, HABIT, REVIEW).
  static NoticeType of(Reminder r, {Set<int> mealIds = const {}}) => switch (r.kind) {
        'BLOCK' => mealIds.contains(r.id) ? meal : block,
        'BRIEF' => brief,
        'CHECKIN' => checkin,
        'HABIT' => habits,
        'REVIEW' => review,
        'WEATHER' => weather,
        'LUNAR' => lunar,
        'REPLY' => replies,
        _ => block,
      };
}

/// Owner's notification choices (LiMa only; MoMa has its own). Quiet hours default 23:00 - 06:59 like the server.
class NoticePrefs {
  const NoticePrefs({this.off = const {}, this.quietOn = true, this.quietStart = '23:00', this.quietEnd = '06:59', this.dailyCap = 6});
  final Set<NoticeType> off;
  final bool quietOn;
  final String quietStart;
  final String quietEnd;

  /// Max optional nudges per day (shared with the server's push cap, GET/PUT /v1/push/cap).
  final int dailyCap;

  bool enabled(NoticeType t) => !off.contains(t);

  NoticePrefs copyWith({Set<NoticeType>? off, bool? quietOn, String? quietStart, String? quietEnd, int? dailyCap}) => NoticePrefs(
        off: off ?? this.off,
        quietOn: quietOn ?? this.quietOn,
        quietStart: quietStart ?? this.quietStart,
        quietEnd: quietEnd ?? this.quietEnd,
        dailyCap: dailyCap ?? this.dailyCap,
      );

  String encode() => jsonEncode({'off': [for (final t in off) t.name], 'quiet': quietOn, 'qs': quietStart, 'qe': quietEnd, 'cap': dailyCap});

  static NoticePrefs decode(String? s) {
    if (s == null || s.isEmpty) return const NoticePrefs();
    try {
      final m = jsonDecode(s) as Map<String, dynamic>;
      return NoticePrefs(
        off: {for (final n in (m['off'] as List? ?? const [])) ?NoticeType.byName('$n')},
        quietOn: m['quiet'] != false,
        quietStart: (m['qs'] as String?) ?? '23:00',
        quietEnd: (m['qe'] as String?) ?? '06:59',
        dailyCap: (m['cap'] as num?)?.toInt() ?? 6,
      );
    } catch (_) {
      return const NoticePrefs();
    }
  }

  static int _min(String v) => int.parse(v.substring(0, 2)) * 60 + int.parse(v.substring(3, 5));

  /// Inside the quiet window (inclusive; the window may cross midnight).
  bool quiet(DateTime t) {
    if (!quietOn) return false;
    final m = t.hour * 60 + t.minute, s = _min(quietStart), e = _min(quietEnd);
    return s <= e ? (m >= s && m <= e) : (m >= s || m <= e);
  }
}

/// One reminder after the owner's choices were applied.
class PlannedNotice {
  const PlannedNotice({required this.id, required this.at, required this.type, required this.title, required this.body});
  final int id;
  final DateTime at;
  final NoticeType type;
  final String title;
  final String body;
  String get route => type.route;

  Map<String, Object?> toJson() => {'id': id, 'at': at.millisecondsSinceEpoch, 'type': type.name, 'title': title, 'body': body};
  static PlannedNotice? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = NoticeType.byName('${j['type']}');
    if (t == null) return null;
    return PlannedNotice(id: (j['id'] as num).toInt(), at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()), type: t, title: '${j['title']}', body: '${j['body']}');
  }
}

/// Applies on/off per type, quiet hours and the daily cap of optional nudges. Pure (tested).
List<PlannedNotice> planNotices(Iterable<Reminder> items, NoticePrefs prefs, {required DateTime now, Set<int> mealIds = const {}}) {
  final sorted = items.where((r) => r.at.isAfter(now)).toList()..sort((a, b) => a.at.compareTo(b.at));
  final perDay = <String, int>{};
  final out = <PlannedNotice>[];
  final seen = <int>{};
  for (final r in sorted) {
    final t = NoticeType.of(r, mealIds: mealIds);
    if (!prefs.enabled(t) || prefs.quiet(r.at) || !seen.add(r.id)) continue;
    if (t.capped) {
      final k = '${r.at.year}-${r.at.month}-${r.at.day}';
      final n = perDay[k] ?? 0;
      if (n >= prefs.dailyCap) continue;
      perDay[k] = n + 1;
    }
    out.add(PlannedNotice(id: r.id, at: r.at, type: t, title: r.title, body: r.body));
  }
  return out;
}

/// Local habit nudge (20:00 when habits are left for today) and weekly review (Sunday 20:30).
List<Reminder> localNudges(DayView day, DateTime now) {
  final out = <Reminder>[];
  final d = DateTime(now.year, now.month, now.day);
  final left = day.habits.where((h) => h.today < h.target).length;
  if (left > 0) out.add(Reminder(id: 930000 + d.day, at: d.add(const Duration(hours: 20)), kind: 'HABIT', title: 'Còn $left thói quen hôm nay', body: 'Mở LiMa để đánh dấu'));
  if (d.weekday == DateTime.sunday) {
    out.add(Reminder(id: 940000 + d.day, at: d.add(const Duration(hours: 20, minutes: 30)), kind: 'REVIEW', title: 'Tổng kết tuần', body: 'Xem tuần qua và chuẩn bị tuần mới'));
  }
  return out;
}

/// One item of the on-phone inbox.
class InboxEntry {
  const InboxEntry({required this.key, required this.at, required this.type, required this.title, required this.body, this.read = false});
  final String key;
  final DateTime at;
  final NoticeType type;
  final String title;
  final String body;
  final bool read;
  String get route => type.route;

  InboxEntry copyWith({bool? read}) => InboxEntry(key: key, at: at, type: type, title: title, body: body, read: read ?? this.read);
  Map<String, Object?> toJson() => {'k': key, 'at': at.millisecondsSinceEpoch, 'type': type.name, 'title': title, 'body': body, 'read': read};
  static InboxEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = NoticeType.byName('${j['type']}');
    if (t == null) return null;
    return InboxEntry(key: '${j['k']}', at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()), type: t, title: '${j['title']}', body: '${j['body']}', read: j['read'] == true);
  }
}

/// Everything LiMa showed on the phone, kept on the phone only (Keystore-backed storage), newest first, 30 days /
/// 300 items. Reminders are planned ahead (Android shows them while LiMa is closed); those whose time has passed are
/// moved into the inbox the next time LiMa runs.
class NoticeStore {
  NoticeStore(this._store);
  final LimaStore _store;
  static const _kInbox = 'notice_inbox';
  static const _kPlanned = 'notice_planned';
  static const _kPrefs = 'notice_prefs';
  static const keep = Duration(days: 30);
  static const maxItems = 300;

  Future<NoticePrefs> prefs() async => NoticePrefs.decode(await _store.read(_kPrefs));
  Future<void> savePrefs(NoticePrefs p) => _store.write(_kPrefs, p.encode());

  Future<List<InboxEntry>> items() async {
    try {
      final raw = jsonDecode(await _store.read(_kInbox) ?? '[]') as List;
      return [for (final e in raw) ?InboxEntry.fromJson(e)];
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<InboxEntry> list, DateTime now) async {
    final kept = list.where((e) => now.difference(e.at) < keep).toList()..sort((a, b) => b.at.compareTo(a.at));
    await _store.write(_kInbox, jsonEncode([for (final e in kept.take(maxItems)) e.toJson()]));
  }

  Future<List<PlannedNotice>> planned() async {
    try {
      final raw = jsonDecode(await _store.read(_kPlanned) ?? '[]') as List;
      return [for (final e in raw) ?PlannedNotice.fromJson(e)];
    } catch (_) {
      return [];
    }
  }

  /// Moves planned reminders whose time has come into the inbox. Returns how many were added.
  Future<int> collect(DateTime now) async {
    final plan = await planned();
    final due = plan.where((p) => !p.at.isAfter(now)).toList();
    if (due.isEmpty) return 0;
    final list = await items();
    final keys = {for (final e in list) e.key};
    var n = 0;
    for (final p in due) {
      final key = '${p.id}@${p.at.millisecondsSinceEpoch}';
      if (keys.add(key)) {
        list.add(InboxEntry(key: key, at: p.at, type: p.type, title: p.title, body: p.body));
        n++;
      }
    }
    await _save(list, now);
    await _store.write(_kPlanned, jsonEncode([for (final p in plan.where((p) => p.at.isAfter(now))) p.toJson()]));
    return n;
  }

  /// Replaces the future plan (after collecting what is already due).
  Future<void> setPlanned(List<PlannedNotice> next, DateTime now) async {
    await collect(now);
    await _store.write(_kPlanned, jsonEncode([for (final p in next.where((p) => p.at.isAfter(now))) p.toJson()]));
  }

  /// Adds one item now (a notification LiMa showed outside the plan, e.g. opened from a tap).
  Future<void> add(InboxEntry e, DateTime now) async {
    final list = await items();
    if (list.any((x) => x.key == e.key)) return;
    await _save([...list, e], now);
  }

  Future<void> markRead({String? key}) async {
    final list = await items();
    await _save([for (final e in list) (key == null || e.key == key) ? e.copyWith(read: true) : e], DateTime.now());
  }

  Future<void> remove(String key) async {
    final list = await items();
    await _save(list.where((e) => e.key != key).toList(), DateTime.now());
  }

  Future<void> clear() async {
    await _store.write(_kInbox, null);
    await _store.write(_kPlanned, null);
  }
}

final noticeStoreProvider = Provider<NoticeStore>((ref) => NoticeStore(ref.read(limaApiProvider).store));

/// The inbox (collects due reminders first).
class InboxNotifier extends AsyncNotifier<List<InboxEntry>> {
  @override
  Future<List<InboxEntry>> build() async {
    final s = ref.read(noticeStoreProvider);
    await s.collect(DateTime.now());
    return s.items();
  }

  Future<void> refresh() async => state = AsyncData(await build());

  Future<void> markAllRead() async {
    await ref.read(noticeStoreProvider).markRead();
    await refresh();
  }

  Future<void> open(InboxEntry e) async {
    if (!e.read) await ref.read(noticeStoreProvider).markRead(key: e.key);
    await refresh();
  }

  Future<void> remove(String key) async {
    final cur = state.value ?? const [];
    state = AsyncData([for (final e in cur) if (e.key != key) e]);
    await ref.read(noticeStoreProvider).remove(key);
  }
}

final inboxProvider = AsyncNotifierProvider<InboxNotifier, List<InboxEntry>>(InboxNotifier.new);

final unreadCountProvider = Provider<int>((ref) => (ref.watch(inboxProvider).value ?? const []).where((e) => !e.read).length);

/// The server's daily push cap for the account (migration 031): {daily_cap, sent_today}. Shared with MoMa.
Future<int?> loadServerCap(LimaApi api) async {
  try {
    final r = await api.get('/push/cap');
    return ((r as Map)['daily_cap'] as num?)?.toInt();
  } catch (_) {
    return null;
  }
}

Future<void> saveServerCap(LimaApi api, int cap) async => api.put('/push/cap', {'daily_cap': cap});
