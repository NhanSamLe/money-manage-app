import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/text_expand.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_schedule.dart';
import '../today/today_page.dart';
import '../today/integration_cards.dart';

enum CalView { day, week, month }

class CalendarPage extends ConsumerStatefulWidget {
  const CalendarPage({super.key});
  @override
  ConsumerState<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends ConsumerState<CalendarPage> {
  CalView _view = CalView.day;

  Future<void> _jump() async {
    final cur = ref.read(selectedDateProvider);
    final d = await showDatePicker(context: context, initialDate: cur, firstDate: DateTime(2020), lastDate: DateTime(DateTime.now().year + 2), helpText: 'Chọn ngày');
    if (d != null) ref.read(selectedDateProvider.notifier).set(d);
  }

  @override
  Widget build(BuildContext context) {
    final sel = ref.watch(selectedDateProvider);
    return LimaBackground(
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          LimaHeader(root: true, title: 'Lịch', actionIcon: Symbols.search_rounded, actionLabel: 'Tìm kiếm', action: () => context.push('/search')),
          const LimaOfflineBanner(),
          Padding(
            padding: const EdgeInsets.fromLTRB(LimaSpace.l, 0, LimaSpace.l, LimaSpace.m),
            child: Row(children: [
              Expanded(
                child: LimaSegmented<CalView>(
                  values: CalView.values,
                  labels: const ['Ngày', 'Tuần', 'Tháng'],
                  selected: _view,
                  onChanged: (v) => setState(() => _view = v),
                ),
              ),
              AnimatedSize(
                duration: LimaMotion.normal,
                child: DateUtils.isSameDay(sel, SelectedDate.now())
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: LimaSpace.s),
                        child: LimaChip(key: const ValueKey('cal-today'), label: 'Hôm nay', icon: Symbols.today_rounded, onTap: () => ref.read(selectedDateProvider.notifier).today()),
                      ),
              ),
              const SizedBox(width: LimaSpace.s),
              LimaSquareButton(icon: Symbols.event_rounded, label: 'Chọn ngày', onTap: _jump),
            ]),
          ),
          _PeriodNav(view: _view, date: sel),
          const SizedBox(height: LimaSpace.m),
          Expanded(
            child: switch (_view) {
              CalView.day => DayFullView(date: sel),
              CalView.week => WeekView(date: sel),
              CalView.month => MonthView(date: sel),
            },
          ),
        ]),
      ),
    );
  }
}

/// ‹ previous / next › for the current view (day, week, month); the label says which one is shown.
class _PeriodNav extends ConsumerWidget {
  const _PeriodNav({required this.view, required this.date});
  final CalView view;
  final DateTime date;

  DateTime _move(int dir) => switch (view) {
        CalView.day => DateTime(date.year, date.month, date.day + dir),
        CalView.week => DateTime(date.year, date.month, date.day + 7 * dir),
        CalView.month => DateTime(date.year, date.month + dir, math.min(date.day, DateUtils.getDaysInMonth(date.year, date.month + dir))),
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final mon = _monday(date);
    final label = switch (view) {
      CalView.day => Fmt.dayLabel(date),
      CalView.week => '${Fmt.date(mon).substring(0, 5)} đến ${Fmt.date(mon.add(const Duration(days: 6))).substring(0, 5)}',
      CalView.month => 'Tháng ${date.month}/${date.year}',
    };
    final what = switch (view) { CalView.day => 'ngày', CalView.week => 'tuần', CalView.month => 'tháng' };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: LimaSpace.xs),
      child: Row(children: [
        IconButton(key: const ValueKey('cal-prev'), tooltip: '${what[0].toUpperCase()}${what.substring(1)} trước', onPressed: () => ref.read(selectedDateProvider.notifier).set(_move(-1)), icon: Icon(Symbols.chevron_left_rounded, color: p.ink)),
        Expanded(child: Text(label, key: const ValueKey('cal-label'), textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink))),
        IconButton(key: const ValueKey('cal-next'), tooltip: '${what[0].toUpperCase()}${what.substring(1)} sau', onPressed: () => ref.read(selectedDateProvider.notifier).set(_move(1)), icon: Icon(Symbols.chevron_right_rounded, color: p.ink)),
      ]),
    );
  }
}

/// 24 h: every block, free slots with "Thêm vào đây", conflicts, carried tasks.
class DayFullView extends ConsumerWidget {
  const DayFullView({super.key, required this.date});
  final DateTime date;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(dayProvider(Fmt.iso(date)));
    return day.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => LimaErrorView(error: e, what: 'lịch', onRetry: () => ref.invalidate(dayProvider)),
      data: (d) {
        final rows = <({DateTime at, Widget w})>[];
        for (final e in d.events) {
          rows.add((
            at: e.start,
            w: TimelineBlock(
              kind: e.kind,
              title: e.title,
              start: e.start,
              end: e.end,
              status: e.status,
              detail: e.note,
              onDone: e.done ? null : () => markBlock(context, ref, e, 'DONE'),
              onTap: () => context.push('/event/${e.id}', extra: e),
            ),
          ));
        }
        for (final f in d.free) {
          final s = DateTime(date.year, date.month, date.day, int.parse(f.start.substring(0, 2)), int.parse(f.start.substring(3, 5)));
          rows.add((at: s, w: FreeSlot(start: f.start, end: f.end, minutes: f.minutes, onAdd: () => showAddBlockSheet(context, ref, date, f.start, f.end))));
        }
        rows.sort((a, b) => a.at.compareTo(b.at));
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(dayProvider),
          child: ListView(
            padding: EdgeInsets.fromLTRB(LimaSpace.l, 0, LimaSpace.l, shellBottom(context)),
            children: [
              if (ref.watch(lunarViewProvider).value case final lv? when lv.on)
                Padding(padding: const EdgeInsets.only(bottom: LimaSpace.m), child: LunarChips(date: date, personal: lv.personal)),
              if (d.template != null) Padding(padding: const EdgeInsets.only(bottom: LimaSpace.m), child: Text('Khuôn: ${d.template}', style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted))),
              if (d.events.isEmpty) const LimaEmpty(art: LimaIllustrationKind.emptySchedule, title: 'Chưa có lịch', detail: 'Nhắn cho Bơ để xếp lịch'),
              for (final r in rows) ...[r.w, const SizedBox(height: LimaSpace.s)],
            ],
          ),
        );
      },
    );
  }
}

/// Add a block into a free slot (title + kind; start/end prefilled from the slot).
Future<void> showAddBlockSheet(BuildContext context, WidgetRef ref, DateTime date, String start, String end) async {
  final title = TextEditingController();
  String? kind;
  String? err;
  await showLimaSheet<void>(
    context,
    title: 'Thêm vào $start - $end',
    child: StatefulBuilder(
      builder: (c, set) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LimaTextField(label: 'Việc cần làm', placeholder: LimaTextField.nhap('tên việc'), controller: title, error: err, onChanged: (_) => set(() => err = null)),
        const SizedBox(height: LimaSpace.l),
        LimaSelect<String>(label: 'Loại hoạt động', placeholder: LimaSelect.chon('loại hoạt động'), options: kindLabels, value: kind, onChanged: (v) => set(() => kind = v)),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(
          label: 'Thêm vào lịch',
          onPressed: () async {
            if (title.text.trim().isEmpty) return set(() => err = 'Bạn chưa nhập tên việc');
            DateTime at(String hm) => DateTime(date.year, date.month, date.day, int.parse(hm.substring(0, 2)), int.parse(hm.substring(3, 5)));
            // Expanded on the phone; the typed text stays in the note. The kind is guessed when not chosen.
            final x = expandShort(title.text.trim(), now: DateTime.now());
            final clean = x.changed && x.title.isNotEmpty ? x.title : title.text.trim();
            await ref.read(limaApiProvider).post('/life/events', {
              'id': LimaApi.newId(),
              'title': clean,
              if (clean != title.text.trim()) 'note': 'Bạn gõ: ${title.text.trim()}',
              'kind': kind ?? x.kind ?? 'OTHER',
              'start_at': at(start).toUtc().toIso8601String(),
              'end_at': at(end).toUtc().toIso8601String(),
            });
            refreshLife(ref);
            if (c.mounted) Navigator.pop(c);
          },
        ),
      ]),
    ),
  );
}

DateTime _monday(DateTime d) => DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1));

class WeekView extends ConsumerWidget {
  const WeekView({super.key, required this.date});
  final DateTime date;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final mon = _monday(date);
    final r = (from: Fmt.iso(mon), to: Fmt.iso(mon.add(const Duration(days: 6))));
    final ag = ref.watch(agendaProvider(r));
    return ag.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => LimaErrorView(error: e, what: 'lịch tuần', onRetry: () => ref.invalidate(agendaProvider)),
      data: (a) => ListView(
        padding: EdgeInsets.fromLTRB(LimaSpace.l, 0, LimaSpace.l, shellBottom(context)),
        children: [
          for (var i = 0; i < 7; i++) ...[
            Builder(builder: (_) {
              final d = mon.add(Duration(days: i));
              final items = a.items.where((x) => x.date == Fmt.iso(d) && x.category != 'ROUTINE').toList();
              return LimaCard(
                onTap: () {
                  ref.read(selectedDateProvider.notifier).set(d);
                },
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(Fmt.dayLabel(d), style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
                  const SizedBox(height: LimaSpace.s),
                  if (items.isEmpty) Text('Không có lịch', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                  for (final it in items.take(6))
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Container(width: 6, height: 32, decoration: BoxDecoration(color: LimaActivity.of(it.kind, context.brightness).bar, borderRadius: BorderRadius.circular(3))),
                        const SizedBox(width: LimaSpace.s),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(it.title, style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w600, color: p.ink)),
                            Text(it.start == null ? 'Cả ngày' : (it.end == null ? it.start! : '${it.start} - ${it.end}'), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                          ]),
                        ),
                      ]),
                    ),
                ]),
              );
            }),
            const SizedBox(height: LimaSpace.s),
          ],
        ],
      ),
    );
  }
}

/// Month grid with density dots per day (by category) and the selected day's list below.
class MonthView extends ConsumerWidget {
  const MonthView({super.key, required this.date});
  final DateTime date;
  static const dotColors = {
    'EVENT': Color(0xFF6D43F0),
    'PLAN': Color(0xFFFF4FA0),
    'TASK': Color(0xFFE08A00),
    'BILL': Color(0xFF1F9D55),
    'DEBT': Color(0xFF1F9D55),
    'BIRTHDAY': Color(0xFFFF5C7A),
    'WORK': Color(0xFF2F6FE4),
  };
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final first = DateTime(date.year, date.month, 1);
    final last = DateTime(date.year, date.month + 1, 0);
    final ag = ref.watch(agendaProvider((from: Fmt.iso(first), to: Fmt.iso(last))));
    final start = _monday(first);
    final cells = List.generate(42, (i) => start.add(Duration(days: i)));
    return ag.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => LimaErrorView(error: e, what: 'lịch tháng', onRetry: () => ref.invalidate(agendaProvider)),
      data: (a) {
        final dayItems = a.items.where((x) => x.date == Fmt.iso(date) && x.category != 'ROUTINE').toList();
        final lv = ref.watch(lunarViewProvider).value;
        final lunarOn = lv?.on ?? false;
        return ListView(padding: EdgeInsets.fromLTRB(LimaSpace.l, 0, LimaSpace.l, shellBottom(context)), children: [
          Row(children: [for (final w in Fmt.weekdaysShort) Expanded(child: Center(child: Text(w, style: TextStyle(fontSize: LimaType.label, fontWeight: FontWeight.w700, color: p.muted))))]),
          const SizedBox(height: LimaSpace.s),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: .9,
            children: [
              for (final d in cells)
                InkWell(
                  borderRadius: BorderRadius.circular(LimaRadius.m),
                  onTap: () => ref.read(selectedDateProvider.notifier).set(d),
                  child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: Fmt.iso(d) == Fmt.iso(date) ? p.primary : (Fmt.iso(d) == todayIso() ? p.primarySoft : null),
                      borderRadius: BorderRadius.circular(LimaRadius.m),
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text('${d.day}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Fmt.iso(d) == Fmt.iso(date) ? Colors.white : (d.month == date.month ? p.ink : p.muted.withValues(alpha: .5)),
                          )),
                      if (lunarOn && lunarCellLabel(d) != null)
                        Text(lunarCellLabel(d)!, style: TextStyle(fontSize: 9, color: Fmt.iso(d) == Fmt.iso(date) ? Colors.white : p.muted)),
                      const SizedBox(height: 3),
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        for (final c in (a.density[Fmt.iso(d)] ?? const {}).keys.where((k) => k != 'WORK').take(3))
                          Container(width: 5, height: 5, margin: const EdgeInsets.symmetric(horizontal: 1), decoration: BoxDecoration(color: dotColors[c] ?? p.primary, shape: BoxShape.circle)),
                      ]),
                    ]),
                  ),
                ),
            ],
          ),
          const SizedBox(height: LimaSpace.xl),
          Text(Fmt.dayLabel(date), style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
          if (lunarOn) ...[const SizedBox(height: LimaSpace.s), LunarChips(date: date, personal: lv!.personal)],
          const SizedBox(height: LimaSpace.s),
          if (dayItems.isEmpty) Text('Không có việc gì đáng chú ý', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          for (final it in dayItems) ...[
            SuggestionCard(
              icon: activityIcon(it.kind),
              colors: LimaActivity.of(it.kind, context.brightness),
              title: it.title,
              detail: it.start == null ? 'Cả ngày' : (it.end == null ? it.start : '${it.start} - ${it.end}'),
            ),
            const SizedBox(height: LimaSpace.s),
          ],
        ]);
      },
    );
  }
}

/// Search across blocks, recurring rules and tasks ("sinh nhật", "họp").
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});
  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final _q = TextEditingController();
  final _deb = Debounce(const Duration(milliseconds: 350));
  List<LifeEvent> _events = const [];
  String? _err;
  @override
  void dispose() {
    _deb.dispose();
    _q.dispose();
    super.dispose();
  }

  void _run(String q) => _deb(() async {
        if (q.trim().length < 2) return setState(() => _events = const []);
        try {
          final r = (await ref.read(limaApiProvider).get('/life/search', query: {'q': q.trim()}) as Map).cast<String, dynamic>();
          setState(() {
            _err = null;
            _events = [for (final e in (r['events'] as List? ?? const [])) LifeEvent.fromJson((e as Map).cast<String, dynamic>())];
          });
        } on ApiException catch (e) {
          setState(() => _err = e.message);
        }
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            const LimaHeader(title: 'Tìm trong lịch'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: LimaSpace.screen),
              child: LimaTextField(label: 'Từ khóa', placeholder: LimaTextField.nhap('từ khóa'), controller: _q, onChanged: _run, error: _err, autofocus: true),
            ),
            Expanded(
              child: ListView(padding: const EdgeInsets.all(LimaSpace.screen), children: [
                for (final e in _events) ...[
                  SuggestionCard(icon: activityIcon(e.kind), colors: LimaActivity.of(e.kind, context.brightness), title: e.title, detail: '${Fmt.dayLabel(e.start)}\n${Fmt.range(e.start, e.end)}'),
                  const SizedBox(height: LimaSpace.s),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
