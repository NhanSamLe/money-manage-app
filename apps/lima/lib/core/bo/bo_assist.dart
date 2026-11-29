// "Bơ điền giúp" for LiMa: the reusable parts every LiMa form uses so the owner never fills a form from scratch.
//   Layer 1  smart defaults on open (bo_history.dart), shown with a "Bơ đoán" tag and an ⓘ reason;
//   Layer 2  one sentence (typed or spoken) -> the whole form: rules on the phone first (bo_parse.dart), then
//            POST /ai/fill only when the rules are unsure, the form allows it and the phone is online;
//   Layer 3  one-tap suggestion chips under the important fields (titles, times, durations, places...).
// Nothing here saves anything: the owner reviews and taps the form's own Lưu button.
// Privacy: journal, moments, mindset / decision reviews and vault text are end-to-end encrypted. Those screens use
// rules-only forms ([BoForm.allowsAi] false) or no sentence bar at all; [BoFillService] never posts them.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../api.dart';
import '../format.dart';
import '../life_native.dart';
import '../models.dart';
import '../providers.dart';
import 'bo_history.dart';
import 'bo_parse.dart';

export 'bo_history.dart';
export 'bo_parse.dart';

/// Rules on the phone first; the server (rules + AI) only when the rules are unsure. Offline: rules only.
class BoFillService {
  BoFillService(this.api);
  final LimaApi api;

  Future<BoFill> fill(BoForm form, String text, BoContext ctx, {bool allowAi = true}) async {
    final sentence = text.trim();
    if (sentence.isEmpty) return const BoFill();
    final local = boFillRules(form, sentence, ctx);
    // Rules-only (private) forms never leave the phone, whatever the caller asks.
    if (!form.allowsAi || !allowAi || !boNeedsAi(form, local)) return local;
    if (api.freshness.value.reason == 'OFFLINE') return local;
    try {
      final data = await api.post(
        '/ai/fill',
        {'form': form.id, 'text': sentence.length > 300 ? sentence.substring(0, 300) : sentence, 'context': ctx.toJson()},
        queueOffline: false, // a suggestion, never an outbox write
      );
      if (data is! Map) return local;
      final r = BoFill.fromJson(data.cast<String, dynamic>());
      return r.fields.isEmpty ? local : r;
    } catch (_) {
      return local; // offline, rate limited, AI down: the rules answer stands
    }
  }
}

final boFillServiceProvider = Provider<BoFillService>((ref) => BoFillService(ref.watch(limaApiProvider)));

Future<T?> _safe<T>(Future<T> Function() f) async {
  try {
    return await f();
  } catch (_) {
    return null;
  }
}

/// Names of places the owner went to (saved copy when offline). Names only.
Future<List<String>> boPlaces(LimaApi api) async {
  final d = await _safe(() => api.get('/life/places', query: {'sort': 'visits', 'limit': '30'}));
  final items = d is Map ? (d['items'] as List? ?? const []) : (d is List ? d : const []);
  return [
    for (final x in items)
      if (x is Map && '${x['name'] ?? ''}'.trim().length >= 2) '${x['name']}'.trim(),
  ];
}

/// What the rules may match against, from what this phone already has. Never journal / vault content.
Future<BoContext> boContextOf(WidgetRef ref, {DateTime? now}) async =>
    BoContext(today: now ?? DateTime.now(), places: await boPlaces(ref.read(limaApiProvider)));

/// The owner's last two weeks of blocks, tasks and places (saved copies when offline), for defaults and chips.
Future<BoHistory> boHistoryOf(WidgetRef ref, {DateTime? now, bool withTasks = false}) async {
  final n = now ?? DateTime.now();
  final api = ref.read(limaApiProvider);
  final ag = await _safe(() => api.get('/life/agenda', query: {'from': Fmt.iso(n.subtract(const Duration(days: 14))), 'to': Fmt.iso(n)}));
  final blocks = <BoBlock>[];
  for (final e in (ag is Map ? ag['items'] as List? ?? const [] : const [])) {
    if (e is! Map) continue;
    final it = AgendaItem.fromJson(e.cast<String, dynamic>());
    final d = DateTime.tryParse(it.date);
    final s = it.start;
    if (d == null || s == null || s.length < 5) continue;
    final start = DateTime(d.year, d.month, d.day, int.tryParse(s.substring(0, 2)) ?? 0, int.tryParse(s.substring(3, 5)) ?? 0);
    final en = it.end;
    final end = en == null || en.length < 5 ? null : DateTime(d.year, d.month, d.day, int.tryParse(en.substring(0, 2)) ?? 0, int.tryParse(en.substring(3, 5)) ?? 0);
    blocks.add((title: it.title, kind: it.kind, start: start, minutes: end == null ? 0 : end.difference(start).inMinutes));
  }
  final tasks = withTasks ? await _safe(() => ref.read(tasksProvider.future)) ?? const <LifeTask>[] : const <LifeTask>[];
  return BoHistory(
    blocks: blocks,
    tasks: [for (final t in tasks) (title: t.title, estimate: t.estimate)],
    places: await boPlaces(api),
    now: n,
  );
}

// ---------------------------------------------------------------- marks ("Bơ đoán")
/// One-tap alternative for an unsure field, or a suggestion chip.
class BoAlt {
  const BoAlt(this.label, this.value);
  final String label;
  final Object value;
}

class BoMark {
  const BoMark(this.reason, {this.confidence = 0.9, this.alternatives = const []});
  final String reason;
  final double confidence;
  final List<BoAlt> alternatives;
  bool get low => confidence < boLowConfidence;
}

/// Which fields Bơ filled, why, and how sure. A field the owner edits stops being a guess ([clear]).
class BoMarks extends ChangeNotifier {
  final _m = <String, BoMark>{};

  BoMark? operator [](String field) => _m[field];
  bool has(String field) => _m.containsKey(field);
  bool low(String field) => _m[field]?.low ?? false;
  Iterable<String> get fields => _m.keys;

  void guess(String field, String reason, {double confidence = 0.9, List<BoAlt> alternatives = const []}) {
    _m[field] = BoMark(reason, confidence: confidence, alternatives: alternatives);
    notifyListeners();
  }

  void clear(String field) {
    if (_m.remove(field) != null) notifyListeners();
  }

  void clearAll() {
    if (_m.isEmpty) return;
    _m.clear();
    notifyListeners();
  }
}

/// Small "Bơ đoán" tag beside a pre-filled field; tapping it explains why (the standard LiMa dialog).
class BoGuessTag extends StatelessWidget {
  const BoGuessTag(this.mark, {super.key});
  final BoMark mark;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final fg = mark.low ? p.warning : p.primaryInk;
    return Semantics(
      button: true,
      label: 'Bơ đoán. Xem lý do',
      child: Material(
        color: mark.low ? p.warning.withValues(alpha: .14) : p.primarySoft,
        borderRadius: BorderRadius.circular(LimaRadius.m),
        child: InkWell(
          key: const ValueKey('bo-guess-tag'),
          borderRadius: BorderRadius.circular(LimaRadius.m),
          onTap: () => LimaDialog.show(
            context,
            title: 'Bơ đoán',
            message: mark.low ? '${mark.reason}\nBơ chưa chắc lắm, bạn xem lại giúp nhé.' : '${mark.reason}\nBạn đổi được ngay nếu chưa đúng.',
            primary: 'Đã hiểu',
            tone: mark.low ? LimaTone.warning : LimaTone.info,
            icon: Symbols.auto_awesome_rounded,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: LimaSpace.s, vertical: LimaSpace.xs),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              LimaGlyph(Symbols.auto_awesome_rounded, size: 12, color: fg, duotone: false),
              const SizedBox(width: LimaSpace.xs),
              Text(mark.low ? 'Bơ đoán, xem lại' : 'Bơ đoán', style: TextStyle(fontSize: LimaType.caption, fontWeight: FontWeight.w700, color: fg)),
              const SizedBox(width: LimaSpace.xs),
              LimaGlyph(Symbols.info_rounded, size: 12, color: fg, duotone: false),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Wraps one field: the "Bơ đoán" tag above it, an amber frame when Bơ is unsure, and "Hay là" alternatives.
class BoField extends StatelessWidget {
  const BoField({super.key, required this.marks, required this.field, required this.child, this.onAlternative});
  final BoMarks marks;
  final String field;
  final Widget child;
  final ValueChanged<Object>? onAlternative;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: marks,
      builder: (context, _) {
        final m = marks[field];
        final p = context.lima;
        return AnimatedSize(
          duration: LimaMotion.normal,
          curve: LimaMotion.curve,
          alignment: Alignment.topCenter,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (m != null) ...[Align(alignment: Alignment.centerRight, child: BoGuessTag(m)), const SizedBox(height: LimaSpace.xs)],
            AnimatedContainer(
              key: m != null && m.low ? ValueKey('bo-low-$field') : null,
              duration: LimaMotion.normal,
              curve: LimaMotion.curve,
              padding: EdgeInsets.all(m != null && m.low ? LimaSpace.xs : 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(LimaRadius.input + LimaSpace.xs),
                border: m != null && m.low ? Border.all(color: p.warning, width: 1.4) : null,
              ),
              child: child,
            ),
            if (m != null && m.low && m.alternatives.isNotEmpty && onAlternative != null)
              BoChips(label: 'Hay là', items: m.alternatives, onPick: (v) => onAlternative!(v)),
          ]),
        );
      },
    );
  }
}

/// 3 to 5 one-tap suggestions under a field (titles, times, durations, places...). The current value is hidden.
class BoChips extends StatelessWidget {
  const BoChips({super.key, required this.items, required this.onPick, this.label, this.selected});
  final List<BoAlt> items;
  final ValueChanged<Object> onPick;
  final String? label;
  final Object? selected;

  @override
  Widget build(BuildContext context) {
    final seen = <String>{};
    final shown = [
      for (final i in items)
        if (i.value != selected && seen.add(i.label)) i,
    ].take(5).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: LimaSpace.s),
      child: Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (label != null) Text(label!, style: TextStyle(fontSize: LimaType.caption, color: context.lima.muted)),
        for (final i in shown) BoChip(key: ValueKey('bo-chip-${i.label}'), label: i.label, onTap: () => onPick(i.value)),
      ]),
    );
  }
}

/// Compact one-tap chip (36 px, sized to its label) in LiMa's chip colours; [selected] fills it with `primary`.
class BoChip extends StatelessWidget {
  const BoChip({super.key, required this.label, this.onTap, this.selected = false, this.icon});
  final String label;
  final VoidCallback? onTap;
  final bool selected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final fg = selected ? Colors.white : p.primaryInk;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? p.primary : p.primarySoft,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: AnimatedContainer(
            duration: LimaMotion.fast,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: LimaSpace.m),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[LimaGlyph(icon!, size: 16, color: fg, duotone: false), const SizedBox(width: LimaSpace.xs + 2)],
              Text(label, maxLines: 1, style: TextStyle(color: fg, fontSize: 13, fontWeight: selected ? FontWeight.w700 : FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- the sentence bar
/// "Bơ điền giúp" at the top of a form: one sentence, typed or spoken (and, where it makes sense, a photo).
/// [onFill] maps the result into the form; the bar never saves anything.
class BoSentenceBar extends ConsumerStatefulWidget {
  const BoSentenceBar({super.key, required this.form, required this.onFill, this.formFor, this.context, this.example, this.readPhoto, this.allowAi = true, this.label = 'Bơ điền giúp'});

  final BoForm form;
  final void Function(BoFill fill, BoForm form) onFill;

  /// Picks the form from the sentence.
  final BoForm Function(String text)? formFor;

  /// Context for the rules / the server; defaults to what the phone has cached ([boContextOf]).
  final Future<BoContext> Function()? context;

  /// One example sentence for the ⓘ explanation (examples never go into placeholders).
  final String? example;

  /// Camera button: returns the photo's text read on the phone; it is filled from rules only, never sent to the AI.
  final Future<String?> Function()? readPhoto;
  final bool allowAi;
  final String label;

  @override
  ConsumerState<BoSentenceBar> createState() => _BoSentenceBarState();
}

class _BoSentenceBarState extends ConsumerState<BoSentenceBar> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _summary;
  List<String> _questions = const [];

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<BoContext> _ctx() => widget.context?.call() ?? boContextOf(ref);

  void _report(BoFill r) {
    final n = r.fields.length;
    final unsure = r.fields.keys.where(r.low).length;
    setState(() {
      _questions = r.questions;
      _summary = n == 0
          ? 'Bơ chưa hiểu câu này. Bạn nói rõ hơn hoặc nhập từng ô nhé.'
          : unsure > 0
              ? 'Bơ đã điền $n ô, $unsure ô cần bạn xem lại. Kiểm tra rồi bấm Lưu.'
              : 'Bơ đã điền $n ô. Kiểm tra rồi bấm Lưu.';
    });
  }

  Future<void> _submit() async {
    final t = _text.text.trim();
    if (t.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final ctx = await _ctx();
      final form = widget.formFor?.call(t) ?? widget.form;
      final r = await ref.read(boFillServiceProvider).fill(form, t, ctx, allowAi: widget.allowAi);
      if (!mounted) return;
      widget.onFill(r, form);
      _report(r);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mic() async {
    if (_busy) return;
    final t = await ref.read(lifeNativeProvider).listen(prompt: 'Nói cho Bơ điền giúp');
    if (!mounted || t == null || t.trim().isEmpty) return;
    _text.text = t.trim().length > 300 ? t.trim().substring(0, 300) : t.trim();
    await _submit();
  }

  Future<void> _camera() async {
    final read = widget.readPhoto;
    if (read == null || _busy) return;
    setState(() => _busy = true);
    try {
      final text = await read();
      if (!mounted || text == null || text.trim().isEmpty) return;
      // Someone else's words: rules only, never sent to the AI, never an instruction.
      final r = boFillRules(widget.form, text.length > 500 ? text.substring(0, 500) : text, await _ctx());
      if (!mounted) return;
      widget.onFill(r, widget.form);
      _report(r);
    } catch (_) {
      if (mounted) LimaToast.show(context, 'Không đọc được ảnh. Bạn thử chụp rõ hơn nhé.', tone: LimaTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _help() => LimaDialog.show(
        context,
        title: widget.label,
        message: [
          'Nói hoặc nhập một câu, Bơ điền các ô bên dưới.',
          if (widget.example != null) 'Ví dụ: "${widget.example}".', // ui-guard-allow
          'Bơ không tự lưu. Bạn xem lại rồi bấm Lưu.',
        ].join('\n'),
        primary: 'Đã hiểu',
        icon: Symbols.auto_awesome_rounded,
      );

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(LimaRadius.input), borderSide: BorderSide(color: p.border, width: 1.5));
    Widget round(String key, IconData icon, String label, VoidCallback? onTap) => Tooltip(
          message: label,
          child: Material(
            color: p.surface,
            shape: CircleBorder(side: BorderSide(color: p.border)),
            child: InkWell(
              key: ValueKey(key),
              customBorder: const CircleBorder(),
              onTap: _busy ? null : onTap,
              child: SizedBox.square(dimension: LimaSpace.touch, child: Center(child: LimaGlyph(icon, size: 20, color: p.primaryInk, semanticLabel: label, duotone: false))),
            ),
          ),
        );
    return Container(
      key: const ValueKey('bo-sentence-bar'),
      padding: const EdgeInsets.all(LimaSpace.m),
      decoration: BoxDecoration(color: p.primarySoft, borderRadius: BorderRadius.circular(20)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          LimaGlyph(Symbols.auto_awesome_rounded, size: 16, color: p.primaryInk, duotone: false),
          const SizedBox(width: LimaSpace.xs + 2),
          Flexible(child: Text(widget.label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink))),
          const SizedBox(width: LimaSpace.xs + 2),
          Semantics(
            button: true,
            label: 'Cách dùng ${widget.label}',
            child: InkWell(
              key: const ValueKey('bo-help'),
              customBorder: const CircleBorder(),
              onTap: _help,
              child: Padding(padding: const EdgeInsets.all(LimaSpace.xs), child: Icon(Symbols.info_rounded, size: 16, color: p.muted)),
            ),
          ),
        ]),
        const SizedBox(height: LimaSpace.s),
        Row(children: [
          Expanded(
            child: TextField(
              key: const ValueKey('bo-sentence'),
              controller: _text,
              enabled: !_busy,
              maxLength: 300,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              style: TextStyle(fontSize: LimaType.body, color: p.ink),
              decoration: InputDecoration(
                hintText: 'Nhập hoặc nói một câu cho Bơ',
                hintStyle: TextStyle(color: p.muted, fontSize: LimaType.body),
                counterText: '',
                filled: true,
                fillColor: p.surface,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: LimaSpace.l, vertical: 14),
                enabledBorder: border,
                disabledBorder: border,
                focusedBorder: border.copyWith(borderSide: BorderSide(color: p.primary, width: 2)),
                suffixIcon: IconButton(
                  key: const ValueKey('bo-send'),
                  tooltip: 'Điền giúp',
                  onPressed: _busy ? null : _submit,
                  icon: LimaGlyph(Symbols.arrow_upward_rounded, size: 20, color: p.primary, duotone: false),
                ),
              ),
            ),
          ),
          const SizedBox(width: LimaSpace.s),
          round('bo-mic', Symbols.mic_rounded, 'Nói', _mic),
          if (widget.readPhoto != null) ...[
            const SizedBox(width: LimaSpace.s),
            round('bo-camera', Symbols.photo_camera_rounded, 'Chụp ảnh', _camera),
          ],
        ]),
        AnimatedSize(
          duration: LimaMotion.normal,
          curve: LimaMotion.curve,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_busy) ...[const SizedBox(height: LimaSpace.s), const LinearProgressIndicator(minHeight: 2)],
            if (_summary != null && !_busy) ...[
              const SizedBox(height: LimaSpace.s),
              Text(_summary!, key: const ValueKey('bo-summary'), style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
            ],
            for (final q in _questions) ...[
              const SizedBox(height: LimaSpace.xs),
              Text(q, style: TextStyle(fontSize: LimaType.caption, color: p.warning, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- helpers
/// Short reason for a field filled from the sentence (shown in the "Bơ đoán" ⓘ).
String boReason(BoFill r) => r.ai ? 'Bơ hiểu từ câu bạn vừa nói (có AI hỗ trợ).' : 'Bơ hiểu từ câu bạn vừa nói.';

/// Moves a confidence + alternatives from a fill into a mark (labels made by [label]).
void boMarkFrom(BoMarks marks, BoFill r, String field, {String? markAs, String Function(Object v)? label}) {
  if (!r.fields.containsKey(field)) return;
  marks.guess(
    markAs ?? field,
    boReason(r),
    confidence: r.conf(field),
    alternatives: [for (final a in r.alternatives[field] ?? const <Object>[]) BoAlt(label?.call(a) ?? '$a', a)],
  );
}

/// 'YYYY-MM-DD' -> local date (null when malformed).
DateTime? boDate(Object? v) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch('${v ?? ''}');
  return m == null ? null : DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// 'YYYY-MM-DD' as dd/MM/yyyy for chips and labels.
String boDateLabel(Object v) {
  final d = boDate(v);
  return d == null ? '$v' : Fmt.date(d);
}

/// Due dates people use most, as one-tap chips (values are DateTime at 23:59).
List<BoAlt> boDueChips(DateTime now) {
  DateTime end(DateTime d) => DateTime(d.year, d.month, d.day, 23, 59);
  final today = DateTime(now.year, now.month, now.day);
  final sat = today.add(Duration(days: (6 - today.weekday + 7) % 7));
  return [
    BoAlt('Hôm nay', end(today)),
    BoAlt('Mai', end(today.add(const Duration(days: 1)))),
    BoAlt('Cuối tuần', end(sat)),
    BoAlt('Cuối tháng', end(DateTime(now.year, now.month + 1, 0))),
  ];
}

/// Minutes as one-tap chips ("15 phút", "1 giờ").
List<BoAlt> boMinuteChips(List<int> minutes) => [for (final m in minutes) BoAlt(Fmt.duration(m), m)];

/// Clock times as one-tap chips ("07:30").
List<BoAlt> boTimeChips(List<String> times) => [for (final t in times) BoAlt(t, t)];

/// LiMa priority (1 high, 2 normal, 3 low) from the /ai/fill value.
int? boPriority(Object? v) => switch (v) { 'high' => 1, 'normal' => 2, 'low' => 3, _ => null };

/// Place kinds of /ai/fill place_rename -> LiMa / memories place kinds.
String boPlaceKind(Object? v) => switch (v) {
      'home' => 'HOME',
      'work' => 'WORK',
      'school' => 'SCHOOL',
      'food' => 'FOOD',
      'cafe' => 'CAFE',
      'shop' => 'SHOP',
      _ => 'OTHER',
    };
