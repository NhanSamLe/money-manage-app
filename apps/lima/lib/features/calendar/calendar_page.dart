import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/text_expand.dart';
import '../../integrations/timetable_ocr.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_schedule.dart';
import '../../ui/lima_time_field.dart';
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
            padding: EdgeInsets.fromLTRB(LimaSpace.screen, 0, LimaSpace.screen, shellBottom(context)),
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

/// Add a block into a free slot. Start / end come from the slot; "Bơ điền giúp" fills the rest from one sentence.
Future<void> showAddBlockSheet(BuildContext context, WidgetRef ref, DateTime date, String start, String end) async {
  await showLimaSheet<void>(context, title: 'Thêm vào $start - $end', child: EventForm(date: date, start: start, end: end));
}

/// The event / time block form: title, kind, date, start and end, place. Saved only when the owner taps the button.
class EventForm extends ConsumerStatefulWidget {
  const EventForm({super.key, required this.date, required this.start, required this.end, this.readPhoto});
  final DateTime date;
  final String start;
  final String end;

  /// Camera for an invitation / poster (text read on the phone, rules only). Defaults to ML Kit.
  final Future<String?> Function()? readPhoto;

  @override
  ConsumerState<EventForm> createState() => _EventFormState();
}

class _EventFormState extends ConsumerState<EventForm> {
  final _title = TextEditingController();
  final _place = TextEditingController();
  final _marks = BoMarks();
  late DateTime _date = widget.date;
  late String _start = widget.start;
  late String _end = widget.end;
  String? _kind;
  bool _kindByOwner = false;
  String? _err;
  bool _busy = false;
  BoHistory? _h;

  @override
  void initState() {
    super.initState();
    boHistoryOf(ref, now: widget.date).then((h) {
      if (!mounted) return;
      setState(() => _h = h);
      // Layer 1: the kind the owner puts most in this hour.
      final k = h.kindAt(minutesOf(_start)! ~/ 60);
      if (k != null && _kind == null) {
        setState(() => _kind = k.value);
        _marks.guess('kind', k.reason);
      }
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    _marks.dispose();
    super.dispose();
  }

  /// Usual length when Bơ sets a start without an end.
  int get _minutes => (minutesOf(widget.end)! - minutesOf(widget.start)!).clamp(15, 24 * 60);

  void _onTitle(String v) {
    setState(() => _err = null);
    _marks.clear('title');
    if (_kindByOwner) return;
    final k = (_h ?? BoHistory()).kindFor(v);
    if (k != null && k.value != _kind) {
      setState(() => _kind = k.value);
      _marks.guess('kind', k.reason);
    }
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      if (r.get<String>('title') case final t?) _title.text = t;
      if (r.get<String>('kind') case final k? when kindLabels.containsKey(k)) {
        _kind = k;
        _kindByOwner = false;
      }
      if (boDate(r.fields['date']) case final d?) _date = d;
      if (r.get<String>('start_time') case final s?) {
        _start = s;
        _end = r.get<String>('end_time') ?? hhmm(minutesOf(s)! + (_h?.minutesFor(_title.text, fallback: _minutes).value ?? _minutes));
      }
      if (r.get<String>('place') case final p?) _place.text = p;
      _err = null;
    });
    boMarkFrom(_marks, r, 'title');
    boMarkFrom(_marks, r, 'kind', label: (v) => kindLabels['$v'] ?? '$v');
    boMarkFrom(_marks, r, 'date', label: boDateLabel);
    boMarkFrom(_marks, r, 'start_time');
    boMarkFrom(_marks, r, 'place');
  }

  Future<void> _save() async {
    final typed = _title.text.trim();
    if (typed.isEmpty) return setState(() => _err = 'Bạn chưa nhập tên việc');
    final a = minutesOf(_start)!, b = minutesOf(_end)!;
    if (b <= a) return setState(() => _err = 'Giờ kết thúc cần sau giờ bắt đầu');
    setState(() => _busy = true);
    DateTime at(int m) => DateTime(_date.year, _date.month, _date.day, m ~/ 60, m % 60);
    // Expanded on the phone; the typed text stays in the note. The kind is guessed when not chosen.
    final x = expandShort(typed, now: DateTime.now());
    final clean = x.changed && x.title.isNotEmpty ? x.title : typed;
    try {
      await ref.read(limaApiProvider).post('/life/events', {
        'id': LimaApi.newId(),
        'title': clean,
        if (clean != typed) 'note': 'Bạn gõ: $typed',
        'kind': _kind ?? x.kind ?? 'OTHER',
        'start_at': at(a).toUtc().toIso8601String(),
        'end_at': at(b).toUtc().toIso8601String(),
        if (_place.text.trim().isNotEmpty) 'place': _place.text.trim(),
      });
      refreshLife(ref);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final h = _h;
    final hour = minutesOf(_start)! ~/ 60;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BoSentenceBar(
        form: BoForm.event,
        example: 'họp nhóm 9h sáng mai ở văn phòng',
        onFill: _fill,
        readPhoto: widget.readPhoto ?? () => TimetableOcr().pick(camera: true),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'title',
        child: LimaTextField(key: const ValueKey('block-title'), label: 'Việc cần làm', placeholder: LimaTextField.nhap('tên việc'), controller: _title, error: _err, onChanged: _onTitle),
      ),
      if (h != null)
        BoChips(
          items: [for (final t in [...h.titlesAt(hour), ...h.recentTitles()]) BoAlt(t, t)],
          selected: _title.text.trim(),
          onPick: (v) {
            _title.text = '$v';
            _onTitle('$v');
          },
        ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'kind',
        onAlternative: (v) => setState(() {
          _kind = '$v';
          _marks.clear('kind');
        }),
        child: LimaSelect<String>(
          label: 'Loại hoạt động',
          placeholder: LimaSelect.chon('loại hoạt động'),
          options: kindLabels,
          value: _kind,
          onChanged: (v) => setState(() {
            _kind = v;
            _kindByOwner = true;
            _marks.clear('kind');
          }),
        ),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'date',
        onAlternative: (v) => setState(() {
          _date = boDate(v) ?? _date;
          _marks.clear('date');
        }),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Ngày', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          LimaButton(
            key: const ValueKey('block-date'),
            label: Fmt.dayLabel(_date),
            kind: LimaButtonKind.outline,
            height: 48,
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: _date, firstDate: DateTime(2020), lastDate: DateTime(DateTime.now().year + 2), helpText: 'Chọn ngày');
              if (d == null) return;
              setState(() => _date = d);
              _marks.clear('date');
            },
          ),
        ]),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'start_time',
        onAlternative: (v) => setState(() {
          final len = minutesOf(_end)! - minutesOf(_start)!;
          _start = '$v';
          _end = hhmm(minutesOf(_start)! + (len > 0 ? len : _minutes));
          _marks.clear('start_time');
        }),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: LimaTimeField(
              key: const ValueKey('block-start'),
              label: 'Bắt đầu',
              value: _start,
              onChanged: (v) => setState(() {
                _start = v;
                _marks.clear('start_time');
              }),
            ),
          ),
          const SizedBox(width: LimaSpace.m),
          Expanded(child: LimaTimeField(key: const ValueKey('block-end'), label: 'Kết thúc', value: _end, onChanged: (v) => setState(() => _end = v))),
        ]),
      ),
      BoChips(
        items: const [BoAlt('Thêm 30 phút', 30), BoAlt('Thêm 1 giờ', 60)],
        onPick: (v) => setState(() => _end = hhmm(minutesOf(_end)! + (v as int))),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'place',
        child: LimaTextField(label: 'Địa điểm', placeholder: LimaTextField.nhap('địa điểm'), controller: _place, onChanged: (_) => _marks.clear('place')),
      ),
      if (h != null && h.places.isNotEmpty)
        BoChips(
          items: [for (final x in h.places.take(4)) BoAlt(x, x)],
          selected: _place.text.trim(),
          onPick: (v) => setState(() {
            _place.text = '$v';
            _marks.clear('place');
          }),
        ),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Thêm vào lịch', busy: _busy, onPressed: _save),
    ]);
  }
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
        padding: EdgeInsets.fromLTRB(LimaSpace.screen, 0, LimaSpace.screen, shellBottom(context)),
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

/// Compact month grid (6 rows of 44 dp: day number + up to 3 activity dots; today ringed, the selected day filled
/// `primary`), then the selected day's blocks in a card right below, in the Day view's block style.
class MonthView extends ConsumerWidget {
  const MonthView({super.key, required this.date});
  final DateTime date;

  /// Dot colours of the agenda categories that have no activity kind.
  static const dotColors = {
    'EVENT': Color(0xFF6D43F0),
    'PLAN': Color(0xFFFF4FA0),
    'TASK': Color(0xFFE08A00),
    'BILL': Color(0xFF1F9D55),
    'DEBT': Color(0xFF1F9D55),
    'BIRTHDAY': Color(0xFFFF5C7A),
    'WORK': Color(0xFF2F6FE4),
  };

  static const cellHeight = 44.0;

  DateTime? _at(String day, String? hm) {
    if (hm == null || hm.length < 5) return null;
    final d = DateTime.parse(day);
    return DateTime(d.year, d.month, d.day, int.tryParse(hm.substring(0, 2)) ?? 0, int.tryParse(hm.substring(3, 5)) ?? 0);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final b = context.brightness;
    final first = DateTime(date.year, date.month, 1);
    final last = DateTime(date.year, date.month + 1, 0);
    final ag = ref.watch(agendaProvider((from: Fmt.iso(first), to: Fmt.iso(last))));
    final start = _monday(first);
    final cells = List.generate(42, (i) => start.add(Duration(days: i)));
    return ag.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => LimaErrorView(error: e, what: 'lịch tháng', onRetry: () => ref.invalidate(agendaProvider)),
      data: (a) {
        final selIso = Fmt.iso(date);
        final today = todayIso();
        final dayItems = a.items.where((x) => x.date == selIso && x.category != 'ROUTINE').toList();
        final lv = ref.watch(lunarViewProvider).value;
        final lunarOn = lv?.on ?? false;
        List<Color> dots(DateTime d) {
          final iso = Fmt.iso(d);
          final out = <Color>[
            for (final it in a.items.where((x) => x.date == iso && x.category != 'ROUTINE'))
              if (it.kind != 'OTHER') LimaActivity.of(it.kind, b).bar else dotColors[it.category] ?? p.primary,
          ];
          for (final c in (a.density[iso] ?? const {}).keys.where((k) => k != 'WORK')) {
            if (out.length >= 3) break;
            final col = dotColors[c] ?? p.primary;
            if (!out.contains(col)) out.add(col);
          }
          return out.toSet().take(3).toList();
        }

        Widget cell(DateTime d) {
          final iso = Fmt.iso(d);
          final sel = iso == selIso;
          final isToday = iso == today;
          final inMonth = d.month == date.month;
          final lunar = lunarOn ? lunarCellLabel(d) : null;
          return Expanded(
            child: Semantics(
              button: true,
              selected: sel,
              label: Fmt.dayLabel(d),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => ref.read(selectedDateProvider.notifier).set(d),
                child: SizedBox(
                  height: cellHeight + (lunarOn ? 10 : 0),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    AnimatedContainer(
                      duration: LimaMotion.fast,
                      width: 30,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: sel ? p.primary : null,
                        border: isToday && !sel ? Border.all(color: p.primary, width: 1.5) : null,
                      ),
                      child: Text('${d.day}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: sel || isToday ? FontWeight.w800 : FontWeight.w600,
                            color: sel ? Colors.white : (isToday ? p.primary : (inMonth ? p.ink : p.muted.withValues(alpha: .45))),
                          )),
                    ),
                    if (lunar != null) Text(lunar, style: TextStyle(fontSize: 9, height: 1.1, color: p.muted)),
                    const SizedBox(height: 3),
                    SizedBox(
                      height: 5,
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        for (final c in inMonth ? dots(d) : const <Color>[])
                          Container(width: 5, height: 5, margin: const EdgeInsets.symmetric(horizontal: 1.5), decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
          );
        }

        return ListView(padding: EdgeInsets.fromLTRB(LimaSpace.screen, 0, LimaSpace.screen, shellBottom(context)), children: [
          Row(children: [for (final w in Fmt.weekdaysShort) Expanded(child: Center(child: Text(w, style: TextStyle(fontSize: LimaType.label, fontWeight: FontWeight.w700, color: p.muted))))]),
          const SizedBox(height: LimaSpace.xs),
          for (var r = 0; r < 6; r++) Row(children: [for (var c = 0; c < 7; c++) cell(cells[r * 7 + c])]),
          const SizedBox(height: LimaSpace.l),
          LimaCard(
            key: const ValueKey('month-day'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(Fmt.dayLabel(date), style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
              if (lunarOn) ...[const SizedBox(height: LimaSpace.s), LunarChips(date: date, personal: lv!.personal)],
              const SizedBox(height: LimaSpace.m),
              if (dayItems.isEmpty) Text('Không có việc gì đáng chú ý', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              for (final (i, it) in dayItems.indexed) ...[
                if (i > 0) const SizedBox(height: LimaSpace.s),
                TimelineBlock(
                  kind: it.kind,
                  title: it.title,
                  start: _at(it.date, it.start) ?? DateTime.parse(it.date),
                  end: _at(it.date, it.end),
                  allDay: it.start == null,
                ),
              ],
            ]),
          ),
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
