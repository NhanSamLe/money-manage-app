import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_schedule.dart';
import '../today/today_page.dart';
import '../insights/insights_pages.dart';
import '../insights/insights_service.dart';

// ---------------------------------------------------------------- Thói quen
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
          Expanded(
            child: habits.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => LimaEmpty(icon: Symbols.cloud_off_rounded, title: 'Chưa tải được thói quen', action: () => ref.invalidate(habitsProvider)),
              data: (list) => list.isEmpty
                  ? LimaEmpty(icon: Symbols.self_improvement_rounded, title: 'Chưa có thói quen', detail: 'Thêm một thói quen nhỏ để bắt đầu', action: () => showHabitSheet(context, ref), actionLabel: 'Thêm thói quen')
                  : ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 120), children: [
                      for (final h in list) ...[
                        LimaCard(
                          child: Row(children: [
                            HabitRing(value: h.today, target: h.target, size: 72),
                            const SizedBox(width: LimaSpace.l),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(h.name, style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w700, color: p.ink)),
                                const SizedBox(height: 2),
                                Text('Chuỗi ${h.streak} ${h.period == 'DAY' ? 'ngày' : 'tuần'}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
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

/// Validated form: name (required), times per day (1..100), usual time (optional HH:mm).
Future<void> showHabitSheet(BuildContext context, WidgetRef ref) async {
  final name = TextEditingController();
  final target = TextEditingController(text: '1');
  final time = TextEditingController();
  String? kind;
  final errs = <String, String?>{};
  await showLimaSheet<void>(
    context,
    title: 'Thói quen mới',
    child: StatefulBuilder(builder: (c, set) {
      String? validate() {
        errs['name'] = name.text.trim().isEmpty ? 'Bạn chưa nhập tên thói quen' : null;
        final t = int.tryParse(target.text);
        errs['target'] = t == null || t < 1 || t > 100 ? 'Số lần từ 1 đến 100' : null;
        errs['time'] = time.text.isNotEmpty && !RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(time.text) ? 'Giờ theo dạng 07:30' : null;
        return errs.values.firstWhere((e) => e != null, orElse: () => null);
      }

      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LimaTextField(label: 'Tên thói quen', placeholder: LimaTextField.nhap('tên thói quen'), controller: name, error: errs['name'], onChanged: (_) => set(() => errs['name'] = null)),
        const SizedBox(height: LimaSpace.l),
        LimaTextField(label: 'Số lần mỗi ngày', placeholder: LimaTextField.nhap('số lần'), controller: target, keyboard: TextInputType.number, formatters: [FilteringTextInputFormatter.digitsOnly], error: errs['target']),
        const SizedBox(height: LimaSpace.l),
        LimaTextField(label: 'Giờ thường làm', placeholder: LimaTextField.nhap('giờ'), controller: time, keyboard: TextInputType.datetime, error: errs['time'], info: 'LiMa tự xếp thói quen vào lịch lúc này nếu còn trống'),
        const SizedBox(height: LimaSpace.l),
        LimaSelect<String>(label: 'Loại hoạt động', placeholder: LimaSelect.chon('loại hoạt động'), options: kindLabels, value: kind, onChanged: (v) => set(() => kind = v)),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(
          label: 'Lưu thói quen',
          onPressed: () async {
            if (validate() != null) return set(() {});
            await ref.read(limaApiProvider).post('/life/habits', {
              'id': LimaApi.newId(),
              'name': name.text.trim(),
              'target': int.parse(target.text),
              'period': 'DAY',
              'kind': kind ?? 'OTHER',
              if (time.text.isNotEmpty) 'usual_time': time.text,
            });
            refreshLife(ref);
            if (c.mounted) Navigator.pop(c);
          },
        ),
      ]);
    }),
  );
}

// ---------------------------------------------------------------- Tổng kết tuần
class ReviewPage extends ConsumerStatefulWidget {
  const ReviewPage({super.key});
  @override
  ConsumerState<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends ConsumerState<ReviewPage> {
  bool _busy = false;
  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final rv = ref.watch(reviewProvider);
    return LimaBackground(
      child: SafeArea(
        bottom: false,
        child: Column(children: [
          const LimaHeader(root: true, title: 'Tổng kết tuần'),
          Expanded(
            child: rv.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => LimaEmpty(icon: Symbols.cloud_off_rounded, title: 'Chưa tải được tổng kết', action: () => ref.invalidate(reviewProvider)),
              data: (r) {
                final stats = (r?['stats'] as Map?)?.cast<String, dynamic>() ?? const {};
                final minutes = (stats['minutes'] as Map?)?.cast<String, dynamic>() ?? const {};
                final sugg = [for (final s in (r?['suggestions'] as List? ?? const [])) '$s'];
                int m(String k) => (minutes[k] as num?)?.toInt() ?? 0;
                return ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 120), children: [
                  GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1.45,
                    children: [
                      StatCard(label: 'Học', value: Fmt.duration(m('STUDY')), colors: LimaActivity.of('STUDY', context.brightness)),
                      StatCard(label: 'Làm việc', value: Fmt.duration(m('WORK')), colors: LimaActivity.of('WORK', context.brightness)),
                      StatCard(label: 'Vận động', value: Fmt.duration(m('SPORT')), colors: LimaActivity.of('SPORT', context.brightness)),
                      StatCard(label: 'Ngủ', value: Fmt.duration(m('SLEEP')), colors: LimaActivity.of('SLEEP', context.brightness)),
                    ],
                  ),
                  const SizedBox(height: LimaSpace.l),
                  if (r?['summary'] != null) LimaCard(child: Text('${r!['summary']}', style: TextStyle(fontSize: LimaType.body, height: 1.5, color: p.ink))),
                  const SizedBox(height: LimaSpace.l),
                  // Phone usage insight (aggregates only; shown when "Học thói quen dùng điện thoại" is on).
                  if (ref.watch(usageWeekProvider).value case final u?) ...[UsageInsightCard(summary: u), const SizedBox(height: LimaSpace.l)],
                  if (sugg.isNotEmpty) const LimaSectionHeader(title: 'Gợi ý tuần sau'),
                  for (final s in sugg) ...[const SizedBox(height: LimaSpace.s), SuggestionCard(icon: Symbols.tips_and_updates_rounded, title: s)],
                  const SizedBox(height: LimaSpace.xl),
                  LimaButton(
                    label: 'Tổng kết tuần vừa qua',
                    kind: LimaButtonKind.sunrise,
                    busy: _busy,
                    onPressed: () async {
                      setState(() => _busy = true);
                      try {
                        await ref.read(limaApiProvider).post('/life/review', {}, queueOffline: false);
                        ref.invalidate(reviewProvider);
                      } on ApiException catch (e) {
                        if (context.mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
                  ),
                ]);
              },
            ),
          ),
        ]),
      ),
    );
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
            Expanded(
              child: tasks.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => LimaEmpty(icon: Symbols.cloud_off_rounded, title: 'Chưa tải được việc', action: () => ref.invalidate(tasksProvider)),
                data: (list) => ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: [
                  if (list.isEmpty) const LimaEmpty(icon: Symbols.task_alt_rounded, title: 'Không có việc nào', detail: 'LiMa tự xếp việc vào chỗ trống trong lịch'),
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
  final title = TextEditingController();
  int? estimate;
  int? priority;
  DateTime? due;
  String? err;
  await showLimaSheet<void>(
    context,
    title: 'Việc mới',
    child: StatefulBuilder(builder: (c, set) {
      final p = c.lima;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LimaTextField(label: 'Tên việc', placeholder: LimaTextField.nhap('tên việc'), controller: title, error: err, onChanged: (_) => set(() => err = null)),
        const SizedBox(height: LimaSpace.l),
        LimaSelect<int>(label: 'Thời gian cần', placeholder: LimaSelect.chon('thời gian'), options: {for (final m in [15, 30, 45, 60, 90, 120]) m: Fmt.duration(m)}, value: estimate, onChanged: (v) => set(() => estimate = v)),
        const SizedBox(height: LimaSpace.l),
        LimaSelect<int>(label: 'Mức ưu tiên', placeholder: LimaSelect.chon('mức ưu tiên'), options: const {1: 'Cao', 2: 'Vừa', 3: 'Thấp'}, value: priority, onChanged: (v) => set(() => priority = v)),
        const SizedBox(height: LimaSpace.l),
        Text('Hạn chót', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
        const SizedBox(height: LimaSpace.s),
        LimaButton(
          label: due == null ? 'Chọn ngày' : Fmt.dayLabel(due!),
          kind: LimaButtonKind.outline,
          height: 48,
          onPressed: () async {
            final d = await showDatePicker(context: c, initialDate: DateTime.now(), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime(DateTime.now().year + 2), helpText: 'Chọn hạn chót');
            if (d != null) set(() => due = DateTime(d.year, d.month, d.day, 23, 59));
          },
        ),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(
          label: 'Lưu việc',
          onPressed: () async {
            if (title.text.trim().isEmpty) return set(() => err = 'Bạn chưa nhập tên việc');
            await ref.read(limaApiProvider).post('/life/tasks', {
              'id': LimaApi.newId(),
              'title': title.text.trim(),
              'estimate_min': estimate ?? 30,
              'priority': priority ?? 2,
              if (due != null) 'due_at': due!.toUtc().toIso8601String(),
            });
            refreshLife(ref);
            if (c.mounted) Navigator.pop(c);
          },
        ),
      ]);
    }),
  );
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
