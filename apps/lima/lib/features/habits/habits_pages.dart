import 'package:flutter/services.dart';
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
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_offline.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_schedule.dart';
import '../../ui/lima_time_field.dart';
import '../today/today_page.dart';

// ---------------------------------------------------------------- Thói quen
/// A streak this long gets Bơ celebrating next to it.
const streakCelebrateFrom = 3;

class HabitsPage extends ConsumerWidget {
  const HabitsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final habits = ref.watch(habitsProvider);
    return LimaBackground(
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          LimaHeader(root: true, title: 'Thói quen', actionIcon: Symbols.add_rounded, actionLabel: 'Thêm thói quen', action: () => showHabitSheet(context, ref)),
          const LimaOfflineBanner(),
          Expanded(
            child: habits.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => LimaErrorView(error: e, what: 'thói quen', onRetry: () => ref.invalidate(habitsProvider)),
              data: (list) => list.isEmpty
                  ? LimaEmpty(art: LimaIllustrationKind.emptyHabits, title: 'Chưa có thói quen', detail: 'Thêm một thói quen nhỏ để bắt đầu', action: () => showHabitSheet(context, ref), actionLabel: 'Thêm thói quen')
                  : ListView(padding: EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, shellBottom(context)), children: [
                      for (final h in list) ...[
                        LimaCard(
                          child: Row(children: [
                            HabitRing(value: h.today, target: h.target, size: 72),
                            const SizedBox(width: LimaSpace.l),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(h.name, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
                                const SizedBox(height: 2),
                                Row(children: [
                                  Text('Chuỗi ${h.streak} ${h.period == 'DAY' ? 'ngày' : 'tuần'}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                                  if (h.streak >= streakCelebrateFrom) ...[
                                    const SizedBox(width: LimaSpace.xs),
                                    Companion(
                                      key: ValueKey('streak-${h.id}'),
                                      state: CompanionState.celebrate,
                                      size: 28,
                                      accent: CompanionAccent.sunrise,
                                      animate: LimaAmbient.enabled,
                                      semanticLabel: 'Bơ chúc mừng chuỗi ${h.streak}',
                                    ),
                                  ],
                                ]),
                                if (h.usualTime != null) Text('Thường lúc ${h.usualTime}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                              ]),
                            ),
                            LimaSquareButton(
                              icon: Symbols.add_rounded,
                              label: 'Thêm 1 lần',
                              onTap: () async {
                                await ref.read(limaApiProvider).post('/life/habits/${h.id}/check', {'delta': 1});
                                ref.invalidate(habitsProvider);
                                ref.invalidate(dayProvider);
                                if (context.mounted) {
                                  LimaToast.show(context, 'Đã ghi: ${h.name}', undo: () async {
                                    await ref.read(limaApiProvider).post('/life/habits/${h.id}/check', {'delta': -1});
                                    ref.invalidate(habitsProvider);
                                  });
                                }
                              },
                            ),
                          ]),
                        ),
                        const SizedBox(height: LimaSpace.m),
                      ],
                    ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Validated form: name (required), times per day or per week (1..100), usual time (optional), kind.
Future<void> showHabitSheet(BuildContext context, WidgetRef ref) async {
  await showLimaSheet<void>(context, title: 'Thói quen mới', child: const HabitForm());
}

/// Common habits as one-tap chips: name, how many times a day, kind.
const _commonHabits = <(String, int, String)>[
  ('Uống nước 8 ly', 8, 'OTHER'),
  ('Đọc sách 30 phút', 1, 'STUDY'),
  ('Chạy bộ', 1, 'SPORT'),
  ('Thiền 10 phút', 1, 'REST'),
];

class HabitForm extends ConsumerStatefulWidget {
  const HabitForm({super.key});
  @override
  ConsumerState<HabitForm> createState() => _HabitFormState();
}

class _HabitFormState extends ConsumerState<HabitForm> {
  final _name = TextEditingController();
  final _target = TextEditingController(text: '1');
  final _marks = BoMarks();
  String _period = 'DAY';
  String? _time;
  String? _kind;
  bool _kindByOwner = false;
  final _errs = <String, String?>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _marks.guess('target', 'Bắt đầu nhỏ: 1 lần mỗi ngày dễ giữ hơn');
    // Layer 1: the next free slot of today, from the day LiMa already has (saved copy when offline).
    ref.read(dayProvider(todayIso()).future).then((d) {
      if (!mounted || _time != null) return;
      final now = DateTime.now();
      final next = d.free.where((f) => (minutesOf(f.start) ?? 0) >= now.hour * 60 + now.minute && f.minutes >= 15).firstOrNull;
      if (next == null) return;
      setState(() => _time = next.start);
      _marks.guess('time', 'Giờ trống tiếp theo trong lịch hôm nay');
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    _marks.dispose();
    super.dispose();
  }

  void _onName(String v) {
    setState(() => _errs['name'] = null);
    _marks.clear('name');
    if (_kindByOwner) return;
    final k = boLifeKind(v);
    if (k != null && k != _kind) {
      setState(() => _kind = k);
      _marks.guess('kind', 'Bơ đoán từ tên thói quen');
    }
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      var name = r.get<String>('name');
      final unit = r.get<String>('unit');
      final target = r.get<int>('target');
      // "đọc sách 30 phút": a length, not a count; it stays in the name.
      final isLength = unit != null && RegExp(r'^(phút|phut|giờ|gio|tiếng|tieng)$').hasMatch(unit);
      if (name != null && target != null && unit != null && isLength) name = '$name $target $unit';
      if (name != null) _name.text = name;
      if (r.get<String>('frequency') == 'WEEKLY') {
        _period = 'WEEK';
        _target.text = '${r.get<int>('times_per_week') ?? 1}';
      } else if (r.fields.containsKey('frequency')) {
        _period = 'DAY';
        if (target != null && !isLength) _target.text = '${target.clamp(1, 100)}';
      }
      if (r.get<String>('remind_time') case final t?) _time = t;
      if (r.get<String>('kind') case final k? when kindLabels.containsKey(k)) {
        _kind = k;
        _kindByOwner = false;
      }
      _errs.clear();
    });
    boMarkFrom(_marks, r, 'name');
    boMarkFrom(_marks, r, 'frequency', label: (v) => v == 'WEEKLY' ? 'Mỗi tuần' : 'Mỗi ngày');
    if (r.fields.containsKey('times_per_week') || r.fields.containsKey('target')) boMarkFrom(_marks, r, r.fields.containsKey('times_per_week') ? 'times_per_week' : 'target', markAs: 'target');
    boMarkFrom(_marks, r, 'remind_time', markAs: 'time');
    boMarkFrom(_marks, r, 'kind', label: (v) => kindLabels['$v'] ?? '$v');
  }

  Future<void> _save() async {
    setState(() {
      _errs['name'] = _name.text.trim().isEmpty ? 'Bạn chưa nhập tên thói quen' : null;
      final t = int.tryParse(_target.text);
      _errs['target'] = t == null || t < 1 || t > 100 ? 'Số lần từ 1 đến 100' : null;
    });
    if (_errs.values.any((e) => e != null)) return;
    setState(() => _busy = true);
    try {
      await ref.read(limaApiProvider).post('/life/habits', {
        'id': LimaApi.newId(),
        'name': _name.text.trim(),
        'target': int.parse(_target.text),
        'period': _period,
        'kind': _kind ?? 'OTHER',
        'usual_time': ?_time,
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
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BoSentenceBar(form: BoForm.habit, example: 'uống 8 ly nước mỗi ngày nhắc 9h', onFill: _fill),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'name',
        child: LimaTextField(key: const ValueKey('habit-name'), label: 'Tên thói quen', placeholder: LimaTextField.nhap('tên thói quen'), controller: _name, error: _errs['name'], onChanged: _onName),
      ),
      BoChips(
        items: [for (final h in _commonHabits) BoAlt(h.$1, h)],
        selected: _commonHabits.where((h) => boFold(h.$1) == boFold(_name.text.trim())).firstOrNull,
        onPick: (v) {
          final h = v as (String, int, String);
          setState(() {
            _name.text = h.$1;
            _target.text = '${h.$2}';
            _period = 'DAY';
            _kind = h.$3;
            _kindByOwner = true;
            _errs['name'] = null;
          });
          for (final f in const ['name', 'target', 'kind', 'frequency']) {
            _marks.clear(f);
          }
        },
      ),
      const SizedBox(height: LimaSpace.l),
      Text('Lặp lại', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
      const SizedBox(height: LimaSpace.s),
      BoField(
        marks: _marks,
        field: 'frequency',
        onAlternative: (v) => setState(() {
          _period = v == 'WEEKLY' ? 'WEEK' : 'DAY';
          _marks.clear('frequency');
        }),
        child: LimaSegmented<String>(
          values: const ['DAY', 'WEEK'],
          labels: const ['Mỗi ngày', 'Mỗi tuần'],
          selected: _period,
          onChanged: (v) => setState(() {
            _period = v;
            _marks.clear('frequency');
          }),
        ),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'target',
        child: LimaTextField(
          key: const ValueKey('habit-target'),
          label: _period == 'DAY' ? 'Số lần mỗi ngày' : 'Số lần mỗi tuần',
          placeholder: LimaTextField.nhap('số lần'),
          controller: _target,
          keyboard: TextInputType.number,
          formatters: [FilteringTextInputFormatter.digitsOnly],
          error: _errs['target'],
          onChanged: (_) => _marks.clear('target'),
        ),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'time',
        onAlternative: (v) => setState(() {
          _time = '$v';
          _marks.clear('time');
        }),
        child: LimaTimeField(
          key: const ValueKey('habit-time'),
          label: 'Giờ thường làm',
          value: _time,
          info: 'LiMa tự xếp thói quen vào lịch lúc này nếu còn trống',
          onChanged: (v) => setState(() {
            _time = v;
            _marks.clear('time');
          }),
        ),
      ),
      BoChips(
        items: boTimeChips(const ['06:00', '07:30', '21:00']),
        selected: _time,
        onPick: (v) => setState(() {
          _time = '$v';
          _marks.clear('time');
        }),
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
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Lưu thói quen', busy: _busy, onPressed: _save),
    ]);
  }
}

// ---------------------------------------------------------------- Việc cần làm
class TasksPage extends ConsumerWidget {
  const TasksPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final tasks = ref.watch(tasksProvider);
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: Column(children: [
            LimaHeader(title: 'Việc cần làm', actionIcon: Symbols.add_rounded, actionLabel: 'Thêm việc', action: () => showTaskSheet(context, ref)),
            const LimaOfflineBanner(),
            Expanded(
              child: tasks.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => LimaErrorView(error: e, what: 'danh sách việc', onRetry: () => ref.invalidate(tasksProvider)),
                data: (list) => ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: [
                  if (list.isEmpty) const LimaEmpty(art: LimaIllustrationKind.allDone, title: 'Không có việc nào', detail: 'LiMa tự xếp việc vào chỗ trống trong lịch'),
                  for (final t in list) ...[
                    SuggestionCard(
                      icon: t.done ? Symbols.task_alt_rounded : Symbols.radio_button_unchecked_rounded,
                      title: t.title,
                      detail: [
                        if (t.due != null) 'Hạn ${Fmt.dayLabel(t.due!)} ${Fmt.time(t.due!)}',
                        'Ước tính ${Fmt.duration(t.estimate)}',
                        if (t.carried > 0) 'Đã chuyển ${t.carried} lần',
                      ].join('\n'),
                      trailing: t.done
                          ? Icon(Symbols.check_circle_rounded, color: p.success)
                          : LimaSquareButton(
                              icon: Symbols.check_rounded,
                              label: 'Xong',
                              onTap: () async {
                                await ref.read(limaApiProvider).post('/life/tasks', {'id': t.id, 'done': true});
                                refreshLife(ref);
                              },
                            ),
                    ),
                    const SizedBox(height: LimaSpace.s),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

Future<void> showTaskSheet(BuildContext context, WidgetRef ref) async {
  await showLimaSheet<void>(context, title: 'Việc mới', child: const TaskForm());
}

class TaskForm extends ConsumerStatefulWidget {
  const TaskForm({super.key});
  @override
  ConsumerState<TaskForm> createState() => _TaskFormState();
}

class _TaskFormState extends ConsumerState<TaskForm> {
  final _title = TextEditingController();
  final _marks = BoMarks();
  int _estimate = 30;
  bool _estimateByOwner = false;
  int _priority = 2;
  DateTime? _due;
  String? _err;
  bool _busy = false;
  BoHistory _h = BoHistory();

  @override
  void initState() {
    super.initState();
    _marks
      ..guess('estimate', 'Thời gian hay dùng cho một việc')
      ..guess('priority', 'Mức mặc định, đổi khi việc gấp hơn');
    boHistoryOf(ref, withTasks: true).then((h) {
      if (mounted) setState(() => _h = h);
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _marks.dispose();
    super.dispose();
  }

  void _onTitle(String v) {
    setState(() => _err = null);
    _marks.clear('title');
    if (_estimateByOwner) return;
    final g = _h.estimateFor(v);
    setState(() => _estimate = g.value);
    _marks.guess('estimate', g.reason);
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      if (r.get<String>('title') case final t?) {
        _title.text = t;
        if (!_estimateByOwner) _estimate = _h.estimateFor(t).value;
      }
      if (r.get<int>('estimate_min') case final m?) {
        _estimate = m;
        _estimateByOwner = false;
      }
      if (boPriority(r.fields['priority']) case final p?) _priority = p;
      if (boDate(r.fields['due_date']) case final d?) {
        final t = minutesOf(r.get<String>('due_time'));
        _due = t == null ? DateTime(d.year, d.month, d.day, 23, 59) : DateTime(d.year, d.month, d.day, t ~/ 60, t % 60);
      }
      _err = null;
    });
    boMarkFrom(_marks, r, 'title');
    boMarkFrom(_marks, r, 'estimate_min', markAs: 'estimate');
    boMarkFrom(_marks, r, 'priority');
    boMarkFrom(_marks, r, 'due_date', markAs: 'due', label: boDateLabel);
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) return setState(() => _err = 'Bạn chưa nhập tên việc');
    setState(() => _busy = true);
    try {
      await ref.read(limaApiProvider).post('/life/tasks', {
        'id': LimaApi.newId(),
        'title': _title.text.trim(),
        'estimate_min': _estimate,
        'priority': _priority,
        if (_due != null) 'due_at': _due!.toUtc().toIso8601String(),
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
    final due = _due;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      BoSentenceBar(form: BoForm.task, example: 'gửi báo cáo gấp trước 17h thứ 6', onFill: _fill),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'title',
        child: LimaTextField(key: const ValueKey('task-title'), label: 'Tên việc', placeholder: LimaTextField.nhap('tên việc'), controller: _title, error: _err, onChanged: _onTitle),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'estimate',
        child: LimaSelect<int>(
          label: 'Thời gian cần',
          placeholder: LimaSelect.chon('thời gian'),
          options: {for (final m in {15, 30, 45, 60, 90, 120, _estimate}.toList()..sort()) m: Fmt.duration(m)},
          value: _estimate,
          onChanged: (v) => setState(() {
            _estimate = v;
            _estimateByOwner = true;
            _marks.clear('estimate');
          }),
        ),
      ),
      BoChips(
        items: boMinuteChips(const [15, 30, 60]),
        selected: _estimate,
        onPick: (v) => setState(() {
          _estimate = v as int;
          _estimateByOwner = true;
          _marks.clear('estimate');
        }),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'priority',
        child: LimaSelect<int>(
          label: 'Mức ưu tiên',
          placeholder: LimaSelect.chon('mức ưu tiên'),
          options: const {1: 'Cao', 2: 'Vừa', 3: 'Thấp'},
          value: _priority,
          onChanged: (v) => setState(() {
            _priority = v;
            _marks.clear('priority');
          }),
        ),
      ),
      const SizedBox(height: LimaSpace.l),
      BoField(
        marks: _marks,
        field: 'due',
        onAlternative: (v) => setState(() {
          final d = boDate(v);
          if (d != null) _due = DateTime(d.year, d.month, d.day, _due?.hour ?? 23, _due?.minute ?? 59);
          _marks.clear('due');
        }),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Hạn chót', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          LimaButton(
            key: const ValueKey('task-due'),
            label: due == null ? 'Chọn ngày' : (due.hour == 23 && due.minute == 59 ? Fmt.dayLabel(due) : '${Fmt.dayLabel(due)} - ${Fmt.time(due)}'),
            kind: LimaButtonKind.outline,
            height: 48,
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: DateTime.now(), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime(DateTime.now().year + 2), helpText: 'Chọn hạn chót');
              if (d == null) return;
              setState(() => _due = DateTime(d.year, d.month, d.day, 23, 59));
              _marks.clear('due');
            },
          ),
        ]),
      ),
      BoChips(
        items: boDueChips(DateTime.now()),
        selected: due,
        onPick: (v) => setState(() {
          _due = v as DateTime;
          _marks.clear('due');
        }),
      ),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Lưu việc', busy: _busy, onPressed: _save),
    ]);
  }
}

// ---------------------------------------------------------------- one block: done / skip / move / delete
class EventPage extends ConsumerWidget {
  const EventPage({super.key, required this.event});
  final LifeEvent event;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final c = LimaActivity.of(event.kind, context.brightness);
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: ListView(padding: const EdgeInsets.only(bottom: 40), children: [
            LimaHeader(title: event.title, subtitle: kindLabels[event.kind]),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: LimaSpace.screen),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                LimaCard(
                  child: Row(children: [
                    LimaIconTile(icon: activityIcon(event.kind), colors: c, size: 44),
                    const SizedBox(width: LimaSpace.m),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(Fmt.dayLabel(event.start), style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: p.ink)),
                        Text(Fmt.range(event.start, event.end), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        Text(Fmt.duration(event.minutes), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        if (event.place != null) Text(event.place!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                        if (event.note != null) Text(event.note!, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: LimaSpace.xl),
                if (!event.done) LimaButton(label: 'Đánh dấu xong', onPressed: () async {
                  await markBlock(context, ref, event, 'DONE');
                  if (context.mounted) context.pop();
                }),
                const SizedBox(height: LimaSpace.m),
                Row(children: [
                  Expanded(
                    child: LimaButton(label: 'Dời 30 phút', kind: LimaButtonKind.soft, height: 48, onPressed: () async {
                      await ref.read(limaApiProvider).post('/life/events', {
                        'id': event.id,
                        'start_at': event.start.add(const Duration(minutes: 30)).toUtc().toIso8601String(),
                        if (event.end != null) 'end_at': event.end!.add(const Duration(minutes: 30)).toUtc().toIso8601String(),
                      });
                      refreshLife(ref);
                      if (context.mounted) context.pop();
                    }),
                  ),
                  const SizedBox(width: LimaSpace.m),
                  Expanded(
                    child: LimaButton(label: 'Bỏ qua', kind: LimaButtonKind.outline, height: 48, onPressed: () async {
                      await markBlock(context, ref, event, 'SKIPPED');
                      if (context.mounted) context.pop();
                    }),
                  ),
                ]),
                const SizedBox(height: LimaSpace.m),
                LimaButton(
                  label: 'Xóa khỏi lịch',
                  kind: LimaButtonKind.outline,
                  height: 48,
                  onPressed: () async {
                    final ok = await LimaDialog.show(context, title: 'Xóa khỏi lịch?', message: event.title, primary: 'Xóa', secondary: 'Giữ lại', tone: LimaTone.danger);
                    if (!ok) return;
                    await ref.read(limaApiProvider).delete('/life/events/${event.id}');
                    refreshLife(ref);
                    if (context.mounted) context.pop();
                  },
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
