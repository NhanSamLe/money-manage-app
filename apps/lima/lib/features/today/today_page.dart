import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/reminders.dart';
import '../../core/text_expand.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_schedule.dart';
import '../home_widgets/widget_sync.dart';
import '../insights/insights_pages.dart';
import '../../core/life_native.dart';
import '../notifications/notices.dart';
import '../places/places_pages.dart' show AutoPlaceCards;
import 'integration_cards.dart';

/// Bơ on the Hôm nay greeting: offline when LiMa shows saved data offline, sleepy in the owner's quiet hours, waving
/// in the morning, otherwise idle.
CompanionState greetingMood(DateTime now, {required bool offline, NoticePrefs prefs = const NoticePrefs()}) {
  if (offline) return CompanionState.offline;
  if (prefs.quiet(now)) return CompanionState.sleepy;
  if (now.hour >= 5 && now.hour < 11) return CompanionState.wave;
  return CompanionState.idle;
}

final _noticePrefsProvider = FutureProvider<NoticePrefs>((ref) async {
  try {
    return await ref.read(noticeStoreProvider).prefs();
  } catch (_) {
    return const NoticePrefs();
  }
});

String greeting(DateTime now) => now.hour < 11 ? 'Chào buổi sáng' : now.hour < 14 ? 'Chào buổi trưa' : now.hour < 18 ? 'Chào buổi chiều' : 'Chào buổi tối';

/// Shared actions on a block (used by Hôm nay and Lịch ngày).
Future<void> markBlock(BuildContext context, WidgetRef ref, LifeEvent e, String status) async {
  final api = ref.read(limaApiProvider);
  try {
    await api.post('/life/events', {'id': e.id, 'status': status});
    refreshLife(ref);
    if (context.mounted) {
      LimaToast.show(context, status == 'DONE' ? 'Đã xong: ${e.title}' : 'Đã bỏ qua: ${e.title}', undo: () async {
        await api.post('/life/events', {'id': e.id, 'status': e.status});
        refreshLife(ref);
      });
    }
  } on ApiException catch (x) {
    if (context.mounted) LimaToast.show(context, x.message, tone: LimaTone.danger);
  }
}

/// Quick log from the bar: rules on the server, the day re-flows when needed.
Future<void> sendQuickLog(BuildContext context, WidgetRef ref, String text) async {
  final api = ref.read(limaApiProvider);
  // Short, unaccented notes are expanded on the phone first ("cf vs nam q1 3h" -> "Cà phê với Nam - Quận 1 - 15:00");
  // what was typed is kept in the event's note ("Bạn gõ: ...").
  final x = expandShort(text, now: DateTime.now());
  final line = x.changed && x.clean.isNotEmpty ? x.clean : text;
  try {
    final r = await api.post('/life/log', {'id': LimaApi.newId(), 'text': line}) as Map?;
    refreshLife(ref);
    final ev = r?['event'] as Map?;
    if (ev != null && line != text) {
      try {
        await api.post('/life/events', {'id': ev['id'], 'note': 'Bạn gõ: $text'});
      } catch (_) {}
    }
    if (!context.mounted) return;
    if (r?['queued'] == true) {
      LimaToast.show(context, 'Đã lưu, sẽ gửi khi có mạng');
    } else if (ev != null) {
      final e = LifeEvent.fromJson(ev.cast<String, dynamic>());
      LimaToast.show(context, 'Đã ghi: ${e.title}', undo: () async {
        await api.delete('/life/events/${e.id}');
        refreshLife(ref);
      });
    } else {
      LimaToast.show(context, 'Đã ghi nhật ký');
    }
  } on ApiException catch (x) {
    if (context.mounted) LimaToast.show(context, x.message, tone: LimaTone.danger);
  }
}

/// Block reminders that belong to a meal (same title and start time as a MEAL block): the "Bữa ăn" toggle.
Set<int> mealReminderIds(DayView d) => {
      for (final r in d.reminders)
        if (r.kind == 'BLOCK' && d.events.any((e) => e.kind == 'MEAL' && e.title == r.title && r.body.startsWith(Fmt.time(e.start)))) r.id,
    };

class TodayPage extends ConsumerWidget {
  const TodayPage({super.key, this.now});
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = now ?? DateTime.now();
    final day = ref.watch(dayProvider(Fmt.iso(n)));
    ref.listen(dayProvider(Fmt.iso(n)), (_, next) {
      final v = next.value;
      if (v != null) {
        LimaReminders.extras['nudges'] = localNudges(v, DateTime.now());
        LimaReminders.schedule(v.reminders, mealIds: mealReminderIds(v));
        // Home-screen widgets render offline from this payload (masked when the privacy toggle is on).
        WidgetSync(ref.read(limaApiProvider), ref.read(lifeNativeProvider)).push(v, now: DateTime.now()).catchError((_) {});
      }
    });
    final api = ref.watch(limaApiProvider);
    final prefs = ref.watch(_noticePrefsProvider).value ?? const NoticePrefs();
    return LimaBackdrop(
      time: now,
      animate: LimaAmbient.enabled,
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          LimaHeader(
            root: true,
            overline: Fmt.dayLong(n),
            title: greeting(n),
            leading: ValueListenableBuilder<Freshness>(
              valueListenable: api.freshness,
              builder: (_, f, _) => Companion(
                key: const ValueKey('today-companion'),
                state: greetingMood(n, offline: f.stale && f.reason == 'OFFLINE', prefs: prefs),
                size: 48,
                accent: CompanionAccent.sunrise,
                animate: LimaAmbient.enabled,
                semanticLabel: 'Bơ',
              ),
            ),
            actionIcon: Symbols.settings_rounded,
            actionLabel: 'Cài đặt',
            action: () => context.push('/settings'),
            extra: LimaSquareButton(
              key: const ValueKey('bell'),
              icon: Symbols.notifications_rounded,
              label: 'Thông báo',
              badge: ref.watch(unreadCountProvider),
              onTap: () => context.push('/notifications'),
            ),
          ),
          const LimaOfflineBanner(),
          Expanded(
            child: day.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => LimaErrorView(error: e, what: 'lịch', onRetry: () => ref.invalidate(dayProvider)),
              data: (d) => _TodayBody(day: d, now: n),
            ),
          ),
        ]),
      ),
    );
  }
}

class _TodayBody extends ConsumerWidget {
  const _TodayBody({required this.day, required this.now});
  final DayView day;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final upcoming = day.events.where((e) => !e.done && !e.skipped && (e.end ?? e.start).isAfter(now)).toList();
    final next = upcoming.isEmpty ? null : upcoming.first;
    final visible = day.events.where((e) => (e.end ?? e.start).isAfter(now.subtract(const Duration(hours: 2))) || e.done).toList();
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(dayProvider),
      child: ListView(
        padding: EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, shellBottom(context)),
        children: [
          LimaCard(
            gradient: context.brightness == Brightness.dark ? LimaGradients.heroDark : LimaGradients.sunrise,
            child: Row(children: [
              HabitRing(value: day.doneCount, target: day.countable == 0 ? 1 : day.countable, size: 76, onWhite: true),
              const SizedBox(width: LimaSpace.l),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(next == null ? 'Xong lịch hôm nay' : 'Tiếp theo', style: const TextStyle(color: Colors.white, fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800)),
                  if (next != null) ...[
                    const SizedBox(height: 4),
                    Text(next.title, style: const TextStyle(color: Colors.white, fontSize: LimaType.body, fontWeight: FontWeight.w600)),
                    Text(Fmt.range(next.start, next.end), style: const TextStyle(color: Colors.white, fontSize: LimaType.caption)),
                  ],
                ]),
              ),
            ]),
          ),
          for (final c in day.conflicts.where((c) => c.proposalEventId != null)) ...[
            const SizedBox(height: LimaSpace.m),
            SuggestionCard(
              icon: Symbols.warning_rounded,
              colors: ActivityColors(p.warning, p.warning.withValues(alpha: .14), p.ink, p.muted),
              title: 'Trùng lịch',
              detail: c.message,
              trailing: LimaButton(
                label: 'Dời',
                kind: LimaButtonKind.soft,
                height: 40,
                onPressed: () async {
                  await ref.read(limaApiProvider).post('/life/events', {'id': c.proposalEventId, 'start_at': c.proposalStart, 'end_at': c.proposalEnd});
                  refreshLife(ref);
                  if (context.mounted) LimaToast.show(context, c.proposalLabel ?? 'Đã dời lịch');
                },
              ),
            ),
          ],
          if (day.habits.any((h) => h.today < h.target)) ...[
            const SizedBox(height: LimaSpace.m),
            LimaCard(
              padding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: LimaSpace.s),
              child: Column(children: [
                for (final (i, h) in day.habits.where((h) => h.today < h.target).take(4).indexed) ...[
                  if (i > 0) Divider(height: 1, indent: LimaIconSpec.tileSize + LimaSpace.m, color: p.border),
                  _HabitRow(
                    name: h.name,
                    ratio: Fmt.ratio(h.today, h.target),
                    onCheck: () async {
                      await ref.read(limaApiProvider).post('/life/habits/${h.id}/check', {'delta': 1});
                      refreshLife(ref);
                      if (context.mounted) LimaToast.show(context, 'Đã ghi: ${h.name}');
                    },
                  ),
                ],
              ]),
            ),
          ],
          TodayIntegrationCards(day: day, now: now),
          const AutoPlaceCards(),
          const SizedBox(height: LimaSpace.m),
          EnergyCard(now: now),
          const SizedBox(height: LimaSpace.xl),
          LimaSectionHeader(title: 'Hôm nay', actionLabel: 'Cả ngày', onAction: () => context.go('/calendar')),
          const SizedBox(height: LimaSpace.m),
          if (visible.isEmpty)
            day.events.isEmpty
                ? const LimaEmpty(art: LimaIllustrationKind.emptySchedule, title: 'Chưa có lịch', detail: 'Nhắn cho Bơ để xếp lịch')
                : const LimaEmpty(art: LimaIllustrationKind.allDone, title: 'Xong lịch hôm nay')
          else
            for (final e in visible) ...[
              TimelineBlock(
                kind: e.kind,
                title: e.title,
                start: e.start,
                end: e.end,
                status: e.status,
                now: now,
                detail: e.place,
                onDone: e.done ? null : () => markBlock(context, ref, e, 'DONE'),
                onTap: () => context.push('/event/${e.id}', extra: e),
              ),
              const SizedBox(height: 10),
            ],
          if (day.unplaced.isNotEmpty) ...[
            const SizedBox(height: LimaSpace.m),
            SuggestionCard(icon: Symbols.event_busy_rounded, title: 'Chưa xếp được', detail: day.unplaced.join('\n')),
          ],
        ],
      ),
    );
  }
}

/// One unfinished habit on Hôm nay: habits icon, name, progress, +1.
class _HabitRow extends StatelessWidget {
  const _HabitRow({required this.name, required this.ratio, required this.onCheck});
  final String name;
  final String ratio;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: LimaSpace.s),
      child: Row(children: [
        const LimaListIcon(icon: Symbols.event_repeat_rounded),
        const SizedBox(width: LimaSpace.m),
        Expanded(child: Text(name, style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink))),
        Text(ratio, style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: p.muted)),
        const SizedBox(width: LimaSpace.m),
        LimaSquareButton(icon: Symbols.add_rounded, label: 'Thêm 1 lần: $name', onTap: onCheck),
      ]),
    );
  }
}
