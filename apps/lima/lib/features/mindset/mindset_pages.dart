import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_schedule.dart';
import '../insights/insights_logic.dart';
import '../journal/journal_crypto.dart';
import '../insights/wellbeing_support.dart';
import '../journal/journal_session.dart';

/// Thinking distortions offered as chips in "Nhìn lại suy nghĩ" (CBT-inspired self-help, not therapy).
const distortions = {
  'all_or_nothing': 'Nghĩ trắng đen',
  'catastrophizing': 'Nghĩ tới điều tệ nhất',
  'mind_reading': 'Đoán ý người khác',
  'overgeneralizing': 'Một lần thành mãi mãi',
  'should': 'Phải thế này phải thế kia',
  'self_blame': 'Tự trách hết mình',
};

/// Questions that help look at a thought again (shown on the device; nothing goes to the AI).
const reframeQuestions = [
  'Bằng chứng nào cho thấy suy nghĩ này đúng?',
  'Bằng chứng nào cho thấy nó chưa chắc đúng?',
  'Nếu bạn thân gặp chuyện này, bạn sẽ nói gì với họ?',
  'Một năm nữa chuyện này còn quan trọng không?',
];

/// Saves a mindset entry end-to-end encrypted with the journal key. Returns false (and opens the journal) when locked.
Future<bool> saveMindsetEntry(BuildContext context, WidgetRef ref, JournalEntry e) async {
  final key = ref.read(journalKeyProvider);
  if (key == null) {
    LimaToast.show(context, 'Mở nhật ký trước để lưu (được mã hóa)', tone: LimaTone.warning);
    context.push('/journal');
    return false;
  }
  final crypto = JournalCrypto();
  final ct = await crypto.encryptEntry(key, e);
  await ref.read(limaApiProvider).post('/life/journal', {'id': LimaApi.newId(), 'day': Fmt.iso(e.at), 'ciphertext': ct, 'alg': JournalCrypto.alg});
  if (context.mounted) await showWellbeingSupport(context, '${e.text} ${e.extra.values.join(' ')}');
  return true;
}

/// "Rèn luyện tư duy": short self-help tools. AI only suggests elsewhere; entries here never leave the phone unencrypted.
class MindsetPage extends ConsumerWidget {
  const MindsetPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.lima;
    final unlocked = ref.watch(journalKeyProvider) != null;
    Widget tool(IconData i, String title, String detail, String route) => Padding(
          padding: const EdgeInsets.only(bottom: LimaSpace.s),
          child: SuggestionCard(icon: i, title: title, detail: detail, onTap: () => context.push(route)),
        );
    return LimaSubPage(title: 'Rèn luyện tư duy', children: [
      if (!unlocked) ...[
        SuggestionCard(icon: Symbols.lock_rounded, title: 'Nhật ký đang khóa', detail: 'Mở nhật ký để lưu các ghi chép bên dưới', onTap: () => context.push('/journal')),
        const SizedBox(height: LimaSpace.l),
      ],
      tool(Symbols.favorite_rounded, '3 điều tốt hôm nay', 'Ghi 3 điều tốt nhỏ trước khi ngủ', '/mindset/gratitude'),
      tool(Symbols.psychology_rounded, 'Nhìn lại suy nghĩ', 'Khi một suy nghĩ làm bạn nặng lòng', '/mindset/reframe'),
      tool(Symbols.balance_rounded, 'Nhật ký quyết định', 'Ghi lý do hôm nay, xem lại kết quả sau', '/mindset/decision'),
      tool(Symbols.school_rounded, 'Tuần này học được gì', 'Một điều bạn rút ra', '/mindset/learned'),
      tool(Symbols.timer_rounded, 'Phiên tập trung', 'Hẹn giờ, ghi số lần bị xao nhãng', '/focus'),
      tool(Symbols.flag_rounded, 'Mục tiêu rõ ràng', 'Vì sao quan trọng, bước nhỏ tiếp theo', '/goals'),
      const SizedBox(height: LimaSpace.m),
      Text(notMedical, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
    ]);
  }
}

const _reviewOptions = {7: '7 ngày', 30: '30 ngày', 90: '90 ngày'};

/// One form per tool (all stored as encrypted journal entries with their own kind).
class MindsetToolPage extends ConsumerStatefulWidget {
  const MindsetToolPage({super.key, required this.tool, this.now});
  final String tool; // gratitude | reframe | decision | learned
  final DateTime? now;
  @override
  ConsumerState<MindsetToolPage> createState() => _MindsetToolPageState();
}

class _MindsetToolPageState extends ConsumerState<MindsetToolPage> {
  final _a = TextEditingController();
  final _b = TextEditingController();
  final _c = TextEditingController();
  final _d = TextEditingController();
  final Set<String> _chips = {};
  int? _reviewDays = 30;
  String? _err;
  bool _busy = false;

  /// Private screen (end-to-end encrypted): no sentence bar, no AI. Only a default and fixed chips (layers 1 and 3).
  final _marks = BoMarks()..guess('review', 'Sau 1 tháng thường đủ để thấy kết quả của một quyết định');

  @override
  void dispose() {
    for (final c in [_a, _b, _c, _d]) {
      c.dispose();
    }
    _marks.dispose();
    super.dispose();
  }

  String get _title => switch (widget.tool) {
        'gratitude' => '3 điều tốt hôm nay',
        'reframe' => 'Nhìn lại suy nghĩ',
        'decision' => 'Nhật ký quyết định',
        _ => 'Tuần này học được gì',
      };

  Future<void> _save() async {
    final now = widget.now ?? DateTime.now();
    late JournalEntry e;
    switch (widget.tool) {
      case 'gratitude':
        final items = [_a.text, _b.text, _c.text].map((x) => x.trim()).where((x) => x.isNotEmpty).toList();
        if (items.isEmpty) return setState(() => _err = 'Bạn chưa nhập điều tốt nào');
        e = JournalEntry(text: items.join('\n'), mood: 4, at: now, kind: 'GRATITUDE', extra: {'items': items});
      case 'reframe':
        if (_a.text.trim().isEmpty) return setState(() => _err = 'Bạn chưa nhập suy nghĩ');
        e = JournalEntry(text: _a.text.trim(), mood: 3, at: now, kind: 'REFRAME', extra: {
          'distortions': _chips.toList(),
          'evidence_for': _b.text.trim(),
          'evidence_against': _c.text.trim(),
          'kinder': _d.text.trim(),
        });
      case 'decision':
        if (_a.text.trim().isEmpty) return setState(() => _err = 'Bạn chưa nhập quyết định');
        e = JournalEntry(text: _a.text.trim(), mood: 3, at: now, kind: 'DECISION', extra: {
          'options': _b.text.trim(),
          'why': _c.text.trim(),
          'expect': _d.text.trim(),
          if (_reviewDays != null) 'review_on': Fmt.iso(now.add(Duration(days: _reviewDays!))),
        });
      default:
        if (_a.text.trim().isEmpty) return setState(() => _err = 'Bạn chưa nhập điều học được');
        e = JournalEntry(text: _a.text.trim(), mood: 4, at: now, kind: 'LEARNED', extra: {'apply': _b.text.trim()});
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final ok = await saveMindsetEntry(context, ref, e);
      if (ok && mounted) {
        LimaToast.show(context, 'Đã lưu vào nhật ký');
        Navigator.of(context).maybePop();
      }
    } on ApiException catch (x) {
      if (mounted) LimaToast.show(context, x.message, tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    const gap = SizedBox(height: LimaSpace.m);
    final fields = switch (widget.tool) {
      'gratitude' => [
          LimaTextField(label: 'Điều tốt thứ nhất', placeholder: LimaTextField.nhap('điều tốt'), controller: _a, error: _err),
          gap,
          LimaTextField(label: 'Điều tốt thứ hai', placeholder: LimaTextField.nhap('điều tốt'), controller: _b),
          gap,
          LimaTextField(label: 'Điều tốt thứ ba', placeholder: LimaTextField.nhap('điều tốt'), controller: _c),
        ],
      'reframe' => [
          LimaTextField(label: 'Suy nghĩ đang có', placeholder: LimaTextField.nhap('suy nghĩ'), controller: _a, error: _err, maxLines: 3),
          gap,
          Text('Có thể là kiểu nghĩ', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [
            for (final d in distortions.entries)
              LimaChip(label: d.value, selected: _chips.contains(d.key), onTap: () => setState(() => _chips.contains(d.key) ? _chips.remove(d.key) : _chips.add(d.key))),
          ]),
          gap,
          LimaTextField(label: 'Bằng chứng ủng hộ', placeholder: LimaTextField.nhap('bằng chứng'), controller: _b, maxLines: 2, info: reframeQuestions[0]),
          gap,
          LimaTextField(label: 'Bằng chứng chưa chắc', placeholder: LimaTextField.nhap('bằng chứng'), controller: _c, maxLines: 2, info: reframeQuestions[1]),
          gap,
          LimaTextField(label: 'Cách nhìn tử tế hơn', placeholder: LimaTextField.nhap('cách nhìn khác'), controller: _d, maxLines: 3, info: reframeQuestions[2]),
        ],
      'decision' => [
          LimaTextField(label: 'Quyết định', placeholder: LimaTextField.nhap('quyết định'), controller: _a, error: _err),
          gap,
          LimaTextField(label: 'Các lựa chọn đã cân nhắc', placeholder: LimaTextField.nhap('các lựa chọn'), controller: _b, maxLines: 2),
          gap,
          LimaTextField(label: 'Vì sao chọn', placeholder: LimaTextField.nhap('lý do'), controller: _c, maxLines: 3),
          gap,
          LimaTextField(label: 'Bạn mong điều gì sẽ xảy ra', placeholder: LimaTextField.nhap('kết quả mong đợi'), controller: _d, maxLines: 2),
          gap,
          BoField(
            marks: _marks,
            field: 'review',
            child: LimaSelect<int>(
              label: 'Xem lại sau',
              placeholder: LimaSelect.chon('thời gian'),
              options: _reviewOptions,
              value: _reviewDays,
              onChanged: (v) => setState(() {
                _reviewDays = v;
                _marks.clear('review');
              }),
            ),
          ),
          BoChips(
            items: [for (final e in _reviewOptions.entries) BoAlt(e.value, e.key)],
            selected: _reviewDays,
            onPick: (v) => setState(() {
              _reviewDays = v as int;
              _marks.clear('review');
            }),
          ),
        ],
      _ => [
          LimaTextField(label: 'Điều học được', placeholder: LimaTextField.nhap('điều học được'), controller: _a, error: _err, maxLines: 3),
          gap,
          LimaTextField(label: 'Tuần tới áp dụng thế nào', placeholder: LimaTextField.nhap('cách áp dụng'), controller: _b, maxLines: 2),
        ],
    };
    return LimaSubPage(title: _title, children: [
      ...fields,
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Lưu vào nhật ký', busy: _busy, onPressed: _save),
      const SizedBox(height: LimaSpace.s),
      Text('Mã hóa ngay trên máy\n$notMedical', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
    ]);
  }
}

/// Focus session state (testable: no timers inside).
class FocusSession {
  FocusSession({required this.id, required this.started, required this.plannedMin, this.label});
  final String id;
  final DateTime started;
  final int plannedMin;
  final String? label;
  int distractions = 0;
  DateTime? ended;

  Duration remaining(DateTime now) {
    final r = started.add(Duration(minutes: plannedMin)).difference(now);
    return r.isNegative ? Duration.zero : r;
  }

  int actualMin(DateTime now) => ((ended ?? now).difference(started).inSeconds / 60).round().clamp(0, 600);

  Map<String, Object?> startBody() => {'id': id, 'label': label, 'started_at': started.toUtc().toIso8601String(), 'planned_min': plannedMin};
  Map<String, Object?> endBody(DateTime now) => {
        ...startBody(),
        'ended_at': (ended ?? now).toUtc().toIso8601String(),
        'actual_min': actualMin(now),
        'distractions': distractions.clamp(0, 200),
      };
}

/// "Phiên tập trung": Pomodoro-style timer, distraction counter, saved to lf_focus (feeds the energy model).
class FocusPage extends ConsumerStatefulWidget {
  const FocusPage({super.key});
  @override
  ConsumerState<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends ConsumerState<FocusPage> {
  int? _minutes = 25;
  final _label = TextEditingController();
  final _marks = BoMarks();
  List<String> _open = const [];
  FocusSession? _s;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _marks.guess('minutes', '25 phút là một phiên tập trung quen thuộc');
    // Layer 1: the next open task (saved copy when offline).
    ref.read(tasksProvider.future).then((list) {
      if (!mounted) return;
      final open = [for (final t in list) if (!t.done && t.title.trim().isNotEmpty) t.title.trim()];
      setState(() => _open = open);
      if (open.isNotEmpty && _label.text.isEmpty) {
        _label.text = open.first;
        _marks.guess('label', 'Việc tiếp theo trong danh sách của bạn');
      }
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _t?.cancel();
    _label.dispose();
    _marks.dispose();
    super.dispose();
  }

  void _fill(BoFill r, BoForm _) {
    setState(() {
      if (r.get<String>('title') case final t?) _label.text = t;
      if (r.get<int>('estimate_min') case final m?) _minutes = m.clamp(5, 180);
    });
    boMarkFrom(_marks, r, 'title', markAs: 'label');
    boMarkFrom(_marks, r, 'estimate_min', markAs: 'minutes');
  }

  Future<void> _start() async {
    final s = FocusSession(id: LimaApi.newId(), started: DateTime.now(), plannedMin: _minutes ?? 25, label: _label.text.trim().isEmpty ? null : _label.text.trim());
    setState(() => _s = s);
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (s.remaining(DateTime.now()) == Duration.zero) _finish();
    });
    await ref.read(limaApiProvider).post('/life/focus', s.startBody()).catchError((_) => null);
  }

  Future<void> _finish() async {
    final s = _s;
    if (s == null) return;
    _t?.cancel();
    s.ended = DateTime.now();
    await ref.read(limaApiProvider).post('/life/focus', s.endBody(DateTime.now())).catchError((_) => null);
    if (!mounted) return;
    setState(() => _s = null);
    await LimaDialog.show(context,
        title: 'Xong phiên tập trung',
        message: 'Thời gian: ${Fmt.duration(s.actualMin(DateTime.now()))}\nBị xao nhãng: ${s.distractions} lần',
        primary: 'Nghỉ 5 phút',
        tone: LimaTone.success,
        icon: Symbols.check_circle_rounded);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final s = _s;
    if (s == null) {
      return LimaSubPage(title: 'Phiên tập trung', children: [
        BoSentenceBar(form: BoForm.task, example: 'viết báo cáo 50 phút', onFill: _fill),
        const SizedBox(height: LimaSpace.l),
        BoField(
          marks: _marks,
          field: 'label',
          child: LimaTextField(
            key: const ValueKey('focus-label'),
            label: 'Bạn sẽ làm gì',
            placeholder: LimaTextField.nhap('việc cần tập trung'),
            controller: _label,
            onChanged: (_) => _marks.clear('label'),
          ),
        ),
        BoChips(
          items: [for (final t in _open.take(3)) BoAlt(t, t)],
          selected: _label.text.trim(),
          onPick: (v) => setState(() {
            _label.text = '$v';
            _marks.clear('label');
          }),
        ),
        const SizedBox(height: LimaSpace.m),
        BoField(
          marks: _marks,
          field: 'minutes',
          child: LimaSelect<int>(
            label: 'Thời lượng',
            placeholder: LimaSelect.chon('thời lượng'),
            options: {for (final m in {25, 50, 90, ?_minutes}.toList()..sort()) m: Fmt.duration(m)},
            value: _minutes,
            onChanged: (v) => setState(() {
              _minutes = v;
              _marks.clear('minutes');
            }),
          ),
        ),
        BoChips(
          items: boMinuteChips(const [25, 50, 90]),
          selected: _minutes,
          onPick: (v) => setState(() {
            _minutes = v as int;
            _marks.clear('minutes');
          }),
        ),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(label: 'Bắt đầu', kind: LimaButtonKind.sunrise, icon: Symbols.play_arrow_rounded, onPressed: _start),
        const SizedBox(height: LimaSpace.m),
        Text('Mẹo: để điện thoại úp xuống, tắt thông báo không cần thiết.', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
      ]);
    }
    final r = s.remaining(DateTime.now());
    final mm = r.inMinutes.toString().padLeft(2, '0'), ss = (r.inSeconds % 60).toString().padLeft(2, '0');
    return LimaSubPage(title: 'Phiên tập trung', subtitle: s.label, children: [
      const SizedBox(height: LimaSpace.xl),
      Center(child: HabitRing(value: s.plannedMin * 60 - r.inSeconds, target: s.plannedMin * 60, size: 200)),
      const SizedBox(height: LimaSpace.l),
      Text('$mm:$ss', textAlign: TextAlign.center, style: TextStyle(fontSize: 40, fontWeight: FontWeight.w800, color: p.ink)),
      Text('Bị xao nhãng: ${s.distractions} lần', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.body, color: p.muted)),
      const SizedBox(height: LimaSpace.xl),
      LimaButton(label: 'Tôi vừa bị xao nhãng', kind: LimaButtonKind.soft, onPressed: () => setState(() => s.distractions++)),
      const SizedBox(height: LimaSpace.m),
      LimaButton(label: 'Kết thúc', kind: LimaButtonKind.outline, onPressed: _finish),
    ]);
  }
}

/// "Mục tiêu rõ ràng": why it matters + the next small step (implementation intention).
class GoalClarityPage extends ConsumerStatefulWidget {
  const GoalClarityPage({super.key});
  @override
  ConsumerState<GoalClarityPage> createState() => _GoalClarityPageState();
}

class _GoalClarityPageState extends ConsumerState<GoalClarityPage> {
  List<Map<String, Object?>>? _goals;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await ref.read(limaApiProvider).get('/life/goals/clarity').catchError((_) => null);
    if (mounted) setState(() => _goals = [for (final g in (r as List? ?? const [])) (g as Map).cast<String, Object?>()]);
  }

  Future<void> _edit(Map<String, Object?> g) async {
    final why = TextEditingController(text: '${g['why'] ?? ''}');
    final next = TextEditingController(text: '${g['next_step'] ?? ''}');
    final ok = await showLimaSheet<bool>(context,
        title: '${g['title']}',
        apply: 'Lưu',
        onApply: () => true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          LimaTextField(label: 'Vì sao mục tiêu này quan trọng', placeholder: LimaTextField.nhap('lý do'), controller: why, maxLines: 3),
          const SizedBox(height: LimaSpace.m),
          LimaTextField(label: 'Bước nhỏ tiếp theo', placeholder: LimaTextField.nhap('bước nhỏ'), controller: next, info: 'Cụ thể: làm gì, khi nào, ở đâu. Ví dụ dạng Khi... thì tôi sẽ...'),
        ]));
    if (ok != true) return;
    try {
      await ref.read(limaApiProvider).post('/life/goals/${g['id']}/clarity', {'why': why.text.trim().isEmpty ? null : why.text.trim(), 'next_step': next.text.trim().isEmpty ? null : next.text.trim()}, queueOffline: false);
      await _load();
    } on ApiException catch (e) {
      if (mounted) LimaToast.show(context, e.message, tone: LimaTone.danger);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final goals = _goals;
    return LimaSubPage(title: 'Mục tiêu rõ ràng', children: [
      if (goals == null)
        const Center(child: CircularProgressIndicator())
      else if (goals.isEmpty)
        const LimaEmpty(icon: Symbols.flag_rounded, title: 'Chưa có mục tiêu', detail: 'Nhắn cho Bơ để đặt mục tiêu')
      else
        for (final g in goals) ...[
          LimaCard(
            onTap: () => _edit(g),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${g['title']}', style: TextStyle(fontSize: LimaType.cardTitle, fontWeight: FontWeight.w800, color: p.ink)),
              const SizedBox(height: LimaSpace.xs),
              Text(g['why'] == null ? 'Chưa ghi vì sao quan trọng' : 'Vì sao: ${g['why']}', style: TextStyle(fontSize: LimaType.body, color: g['why'] == null ? p.muted : p.ink)),
              Text(g['next_step'] == null ? 'Chưa có bước tiếp theo' : 'Bước tiếp theo: ${g['next_step']}', style: TextStyle(fontSize: LimaType.body, color: g['next_step'] == null ? p.muted : p.ink)),
            ]),
          ),
          const SizedBox(height: LimaSpace.s),
        ],
    ]);
  }
}
