import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/reminders.dart';
import '../../integrations/integrations_api.dart';
import '../../integrations/integrations_page.dart';
import '../../integrations/lunar.dart';
import '../../integrations/mail_digest.dart';
import '../../integrations/reply_tracker.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_schedule.dart';

/// What the integrations add to Hôm nay (each part only when its toggle is on).
class TodayIntegrations {
  const TodayIntegrations({this.weather, this.chats = const [], this.mail = const [], this.lunarOn = false});
  final WeatherAdvice? weather;
  final List<PendingChat> chats;
  final List<MailItem> mail;
  final bool lunarOn;
}

final todayIntegrationsProvider = FutureProvider.autoDispose<TodayIntegrations>((ref) async {
  final svc = ref.watch(integrationsServiceProvider);
  final now = DateTime.now();
  try {
    final s = await svc.load();
    WeatherAdvice? w;
    if (s.on(IntKind.weather)) {
      final places = await svc.api.places();
      if (places.isNotEmpty) {
        final home = places.firstWhere((p) => p.kind == 'HOME', orElse: () => places.first);
        w = await svc.api.weather(home.id).catchError((_) => const WeatherAdvice(place: ''));
      }
    }
    final chats = s.on(IntKind.replyReminder) ? await svc.pendingChats(now) : const <PendingChat>[];
    final mail = s.on(IntKind.mailDigest) ? await svc.refreshMail(now) : const <MailItem>[];
    return TodayIntegrations(weather: w, chats: chats, mail: mail, lunarOn: s.on(IntKind.lunar));
  } on ApiException {
    return const TodayIntegrations();
  }
});

/// The first commute today (else the first work / study block) after [now]; rain → a reminder 45 minutes before it.
Reminder? rainReminder(DayView day, WeatherAdvice? w, DateTime now) {
  if (w?.rainMessage == null) return null;
  final events = [...day.events.where((e) => e.status == 'PLANNED' && e.start.isAfter(now))]..sort((a, b) => a.start.compareTo(b.start));
  final target = events.where((e) => e.kind == 'COMMUTE').firstOrNull ?? events.where((e) => e.kind == 'WORK' || e.kind == 'STUDY').firstOrNull;
  if (target == null) return null;
  final at = target.start.subtract(Duration(minutes: 45 + w!.commuteBufferMin.clamp(0, 60)));
  if (!at.isAfter(now)) return null;
  return Reminder(id: 920001, at: at, kind: 'WEATHER', title: 'Trời có thể mưa', body: '${w.rainMessage}\nMang áo mưa trước ${target.title} lúc ${Fmt.time(target.start)}');
}

/// Lunar days ahead (rằm, mùng 1, Tết, ngày lễ, giỗ): a reminder at 07:00 that day; Tết and personal days also at
/// 19:00 the evening before. Computed on the phone.
List<Reminder> lunarReminders(DateTime now, {List<LunarAnniversary> personal = const [], int days = 45}) {
  final today = DateTime(now.year, now.month, now.day);
  final out = <Reminder>[];
  var id = 910000;
  for (final h in VnHolidays.between(today, today.add(Duration(days: days)), personal: personal)) {
    final morning = DateTime(h.date.year, h.date.month, h.date.day, 7);
    final big = h.kind == HolidayKind.personal || h.name.contains('Tết') || h.name.contains('Giao thừa');
    if (big) {
      out.add(Reminder(id: id++, at: morning.subtract(const Duration(hours: 12)), kind: 'LUNAR', title: 'Ngày mai: ${h.name}', body: Fmt.dayLabel(h.date)));
    }
    out.add(Reminder(id: id++, at: morning, kind: 'LUNAR', title: 'Hôm nay: ${h.name}', body: '${Lunar.fromSolar(h.date)} âm lịch'));
  }
  return out;
}

/// Personal lunar anniversaries (giỗ, sinh nhật âm lịch), kept on the phone (secure storage).
class LunarLocal {
  LunarLocal(this.store);
  final LimaStore store;
  Future<List<LunarAnniversary>> load() async {
    final raw = await store.read('lunar_personal');
    if (raw == null) return const [];
    try {
      return [
        for (final x in (jsonDecode(raw) as List))
          LunarAnniversary(name: '${(x as Map)['name']}', day: (x['day'] as num).toInt(), month: (x['month'] as num).toInt()),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(List<LunarAnniversary> l) => store.write('lunar_personal', jsonEncode([for (final a in l) {'name': a.name, 'day': a.day, 'month': a.month}]));
}

/// Lunar date + holiday chips for one day (day / month views).
class LunarChips extends StatelessWidget {
  const LunarChips({super.key, required this.date, this.personal = const []});
  final DateTime date;
  final List<LunarAnniversary> personal;

  @override
  Widget build(BuildContext context) {
    final l = Lunar.fromSolar(DateTime(date.year, date.month, date.day));
    final hs = VnHolidays.between(date, date, personal: personal);
    return Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [
      LimaChip(label: '${l.day}/${l.month}${l.leap ? ' nhuận' : ''} âm lịch', icon: Symbols.dark_mode_rounded),
      for (final h in hs) LimaChip(label: h.name, icon: h.dayOff ? Symbols.celebration_rounded : Symbols.event_rounded, selected: h.dayOff),
    ]);
  }
}

/// Hôm nay: weather, unanswered chats, important mail (hidden when off or empty); schedules the rain reminder.
class TodayIntegrationCards extends ConsumerWidget {
  const TodayIntegrationCards({super.key, required this.day, required this.now});
  final DayView day;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    ref.listen(todayIntegrationsProvider, (_, next) {
      final v = next.value;
      if (v == null) return;
      final r = rainReminder(day, v.weather, now);
      LimaReminders.setExtras('weather', r == null ? const [] : [r]);
    });
    final v = ref.watch(todayIntegrationsProvider).value;
    if (v == null) return const SizedBox.shrink();
    final w = v.weather;
    final weatherLines = [?w?.rainMessage, ?w?.runSuggestion];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (v.lunarOn) ...[const SizedBox(height: LimaSpace.m), LunarChips(date: now)],
      if (weatherLines.isNotEmpty) ...[
        const SizedBox(height: LimaSpace.m),
        SuggestionCard(
          icon: w?.rainMessage != null ? Symbols.rainy_rounded : Symbols.directions_run_rounded,
          colors: w?.rainMessage != null ? ActivityColors(p.warning, p.warning.withValues(alpha: .14), p.ink, p.muted) : null,
          title: w?.rainMessage != null ? 'Trời có thể mưa' : 'Thời tiết đẹp',
          detail: weatherLines.join('\n'),
        ),
      ],
      if (v.chats.isNotEmpty) ...[const SizedBox(height: LimaSpace.m), PendingChatsCard(chats: v.chats)],
      if (v.mail.isNotEmpty) ...[const SizedBox(height: LimaSpace.m), MailDigestCard(items: v.mail, onChanged: () => ref.invalidate(todayIntegrationsProvider))],
    ]);
  }
}

/// MoMa hook for suggested replies: the latest outgoing payment to [name] in the last 3 days (read-only search of
/// MoMa transactions), formatted "1.020.000 ₫". Null when none or on any error.
Future<String?> recentTransferTo(LimaApi api, String name, {DateTime? now}) async {
  final n = name.trim();
  if (n.length < 2 || n.length > 60) return null;
  try {
    final from = (now ?? DateTime.now()).subtract(const Duration(days: 3)).toUtc().toIso8601String();
    final rows = await api.get('/transactions', query: {'q': n, 'from': from, 'kinds': 'EXPENSE,UNKNOWN_DEBIT', 'limit': '5'});
    for (final r in (rows as List? ?? const [])) {
      final m = (r as Map).cast<String, Object?>();
      final amount = num.tryParse('${m['amount']}');
      if (amount != null && amount != 0) return Fmt.money(amount.abs());
    }
  } catch (_) {}
  return null;
}

/// Lunar chips in the calendar only when "Âm lịch và ngày lễ" is on (plus the owner's personal lunar days).
final lunarViewProvider = FutureProvider.autoDispose<({bool on, List<LunarAnniversary> personal})>((ref) async {
  final svc = ref.watch(integrationsServiceProvider);
  try {
    final s = await svc.load();
    if (!s.on(IntKind.lunar)) return (on: false, personal: const <LunarAnniversary>[]);
    return (on: true, personal: await LunarLocal(svc.api.api.store).load());
  } catch (_) {
    return (on: false, personal: const <LunarAnniversary>[]);
  }
});

/// Short lunar label for a month cell: only mùng 1 and rằm ("1/8", "15/8").
String? lunarCellLabel(DateTime d) {
  final l = Lunar.fromSolar(DateTime(d.year, d.month, d.day));
  return l.day == 1 || l.day == 15 ? '${l.day}/${l.month}' : null;
}
