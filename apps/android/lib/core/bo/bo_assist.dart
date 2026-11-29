// "Bơ điền giúp": the reusable scaffold every MoMa form uses so the owner never fills a form from scratch.
//   Layer 1  smart defaults on open (bo_history.dart), shown with a "Bơ đoán" tag and an ⓘ reason;
//   Layer 2  one sentence (typed or spoken) -> the whole form: rules on the phone first (bo_parse.dart), then
//            POST /ai/fill when the rules are unsure and there is a connection;
//   Layer 3  one-tap suggestion chips under the important fields (people, merchants, amounts, times...).
// Nothing here saves anything: the owner reviews and taps the form's own Lưu button. Spoken / typed / photo text only
// ever fills fields of the open form.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/palette.dart';
import '../../features/splits/split_api.dart' show billTextReaderProvider;
import '../../features/voice/speech_service.dart';
import '../../features/voice/voice_controller.dart';
import '../../features/voice/voice_prefs.dart';
import '../../features/voice/voice_widgets.dart';
import '../models.dart';
import '../network/api_client.dart';
import '../planning_models.dart';
import '../planning_providers.dart';
import '../providers.dart';
import '../widgets.dart';
import 'bo_history.dart';
import 'bo_parse.dart';

export 'bo_history.dart';
export 'bo_parse.dart';

/// Rules on the phone first; the server (rules + AI) only when the rules are unsure. Offline: rules only.
class BoFillService {
  BoFillService(this.api);
  final ApiClient api;

  Future<BoFill> fill(
    BoForm form,
    String text,
    BoContext ctx, {
    bool allowAi = true,
  }) async {
    final sentence = text.trim();
    if (sentence.isEmpty) return const BoFill();
    final local = boFillRules(form, sentence, ctx);
    if (!allowAi || !boNeedsAi(form, local, ctx)) return local;
    try {
      final data = await api.post('/ai/fill', {
        'form': form.id,
        'text': sentence.length > 300 ? sentence.substring(0, 300) : sentence,
        'context': ctx.toJson(),
      });
      if (data is! Map) return local;
      final r = BoFill.fromJson(data.cast<String, dynamic>());
      return _knownRefs(r, ctx).fields.isEmpty ? local : _knownRefs(r, ctx);
    } catch (_) {
      return local; // offline, rate limited, AI down: the rules answer stands
    }
  }

  /// Ids from the server must be ones this phone knows (defence in depth; the server checks too).
  static BoFill _knownRefs(BoFill r, BoContext ctx) {
    final accounts = {for (final a in ctx.accounts) a.id};
    final cats = {for (final c in ctx.categories) c.id};
    final fields = <String, Object>{};
    for (final e in r.fields.entries) {
      final v = e.value;
      if (e.key.endsWith('account_id') && !accounts.contains(v)) continue;
      if (e.key == 'category_id' && !cats.contains(v)) continue;
      fields[e.key] = v;
    }
    return BoFill(
      fields: fields,
      confidence: r.confidence,
      alternatives: r.alternatives,
      questions: r.questions,
      ai: r.ai,
    );
  }
}

final boFillServiceProvider = Provider<BoFillService>(
  (ref) => BoFillService(ref.watch(apiProvider)),
);

/// What the rules may match against, from what this phone already has (no extra request when cached).
Future<BoContext> boContextOf(WidgetRef ref, {DateTime? now}) async {
  Future<T?> safe<T>(Future<T> Function() f) async {
    try {
      return await f();
    } catch (_) {
      return null;
    }
  }

  final accounts = await safe(() => ref.read(accountsProvider.future)) ?? const <Account>[];
  final cats = await safe(() => ref.read(categoriesProvider.future)) ?? const <Category>[];
  final contacts = await safe(() => ref.read(contactsProvider.future)) ?? const <Contact>[];
  final txs = (await safe(() => ref.read(transactionsProvider.future)))?.items ?? const <MomaTx>[];
  final h = BoHistory(txs: txs);
  return BoContext(
    today: now ?? DateTime.now(),
    accounts: [
      for (final a in accounts)
        if (!a.isCard) BoAccountRef(a.id, a.name, kind: a.kind),
    ],
    categories: [for (final c in cats) BoCategoryRef(c.id, c.name, type: c.type)],
    contacts: [for (final c in contacts) c.alias],
    merchants: h.merchants(n: 20),
  );
}

/// History for defaults and chips, from what this phone already has.
Future<BoHistory> boHistoryOf(WidgetRef ref, {DateTime? now}) async {
  Future<T?> safe<T>(Future<T> Function() f) async {
    try {
      return await f();
    } catch (_) {
      return null;
    }
  }

  return BoHistory(
    txs: (await safe(() => ref.read(transactionsProvider.future)))?.items ?? const [],
    debts: await safe(() => ref.read(debtsProvider.future)) ?? const [],
    contacts: await safe(() => ref.read(contactsProvider.future)) ?? const [],
    now: now,
  );
}

// ---------------------------------------------------------------- marks ("Bơ đoán")
/// One-tap alternative for an unsure field.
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

/// Small "Bơ đoán" tag beside a pre-filled field; tapping it explains why (standard info dialog).
class BoGuessTag extends StatelessWidget {
  const BoGuessTag(this.mark, {super.key});
  final BoMark mark;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final color = mark.low ? pal.warnInk : pal.accentInk;
    return Semantics(
      button: true,
      label: 'Bơ đoán. Xem lý do',
      child: InkWell(
        key: const ValueKey('bo-guess-tag'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => showInfoDialog(
          context,
          title: 'Bơ đoán',
          message: mark.low
              ? '${mark.reason}\nBơ chưa chắc lắm, bạn xem lại giúp nhé.'
              : '${mark.reason}\nBạn đổi được ngay nếu chưa đúng.',
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: mark.low ? pal.warnBg : pal.tintSoft,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Symbols.auto_awesome_rounded, size: 12, color: color),
              const SizedBox(width: 4),
              Text(
                mark.low ? 'Bơ đoán, xem lại' : 'Bơ đoán',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
              ),
              const SizedBox(width: 4),
              Icon(Symbols.info_rounded, size: 12, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wraps one field: the "Bơ đoán" tag above it, an amber frame when Bơ is unsure, and one-tap alternatives.
class BoField extends StatelessWidget {
  const BoField({
    super.key,
    required this.marks,
    required this.field,
    required this.child,
    this.onAlternative,
  });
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
        if (m == null) return child;
        final pal = context.pal;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(alignment: Alignment.centerRight, child: BoGuessTag(m)),
            const SizedBox(height: 4),
            if (m.low)
              Container(
                key: ValueKey('bo-low-$field'),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: pal.warnInk, width: 1.4),
                ),
                child: child,
              )
            else
              child,
            if (m.low && m.alternatives.isNotEmpty && onAlternative != null)
              BoChips(
                label: 'Hay là',
                items: m.alternatives,
                onPick: (v) => onAlternative!(v),
              ),
          ],
        );
      },
    );
  }
}

/// 3-5 one-tap suggestions under a field (recent people, merchants, amounts, times...).
class BoChips extends StatelessWidget {
  const BoChips({super.key, required this.items, required this.onPick, this.label, this.selected});
  final List<BoAlt> items;
  final ValueChanged<Object> onPick;
  final String? label;
  final Object? selected;

  @override
  Widget build(BuildContext context) {
    final shown = [
      for (final i in items)
        if (i.value != selected) i,
    ].take(5).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    final pal = context.pal;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (label != null)
            Text(label!, style: TextStyle(fontSize: 12, color: pal.muted)),
          for (final i in shown)
            ActionChip(
              key: ValueKey('bo-chip-${i.label}'),
              visualDensity: VisualDensity.compact,
              label: Text(i.label),
              onPressed: () => onPick(i.value),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- the sentence bar
/// "Bơ điền giúp" at the top of a form: one sentence, typed or spoken (and, where it makes sense, a photo).
/// [onFill] receives the result and maps it into the form; the bar never saves anything.
class BoSentenceBar extends ConsumerStatefulWidget {
  const BoSentenceBar({
    super.key,
    required this.form,
    required this.onFill,
    this.formFor,
    this.onSentence,
    this.context,
    this.example,
    this.photo = false,
    this.extraHelp,
    this.allowAi = true,
  });

  final BoForm form;
  final void Function(BoFill fill, BoForm form, {required bool fromPhoto}) onFill;

  /// Picks the form from the sentence (e.g. "lương 20tr" on the expense tab fills an income).
  final BoForm Function(String text)? formFor;

  /// The sentence itself with its context, for a form that reads a second form's rules too (people of a split).
  final void Function(String text, BoContext context)? onSentence;

  /// Context for the rules / the server; defaults to what the phone has cached ([boContextOf]).
  final Future<BoContext> Function()? context;

  /// One example sentence for the ⓘ explanation (examples never go into placeholders).
  final String? example;

  /// Show the camera button (receipts, bills): the picture's text is read on the phone, rules only.
  final bool photo;

  /// One more line for the ⓘ explanation (what else Bơ does on this form).
  final String? extraHelp;
  final bool allowAi;

  @override
  ConsumerState<BoSentenceBar> createState() => _BoSentenceBarState();
}

class _BoSentenceBarState extends ConsumerState<BoSentenceBar> {
  final _text = TextEditingController();
  bool _busy = false;
  String? _summary;
  List<String> _questions = const [];
  VoiceController? _voice;
  final _idle = ValueNotifier<double>(0);

  @override
  void dispose() {
    _idle.dispose();
    _voice?.cancel();
    _voice?.dispose();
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
      widget.onFill(r, form, fromPhoto: false);
      widget.onSentence?.call(t, ctx);
      _report(r);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mic() async {
    final speech = ref.read(speechServiceProvider);
    final v = _voice ??= VoiceController(speech)
      ..onPartial = (w) {
        if (mounted) setState(() => _text.text = w);
      }
      ..onFinal = (w) {
        if (!mounted) return;
        setState(() => _text.text = w);
        _submit();
      }
      ..onIssue = (i) {
        if (mounted) showSnack(context, voiceIssueMessage(i));
      };
    if (v.listening) {
      await v.stop();
      return;
    }
    final ok = await ensureVoiceReady(
      context,
      speech: speech,
      prepare: v.prepare,
      prefs: ref.read(voicePrefsProvider.notifier),
    );
    if (ok && mounted) {
      await v.start();
      if (mounted) setState(() {});
    }
  }

  Future<void> _camera() async {
    final file = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, imageQuality: 80);
    if (file == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await file.readAsBytes();
      final text = await ref.read(billTextReaderProvider)(bytes);
      final ctx = await _ctx();
      if (!mounted) return;
      // Someone else's words: rules only, never sent to the AI, never an instruction.
      final r = boFillFromReceipt(text, ctx);
      widget.onFill(r, widget.form, fromPhoto: true);
      _report(r);
    } catch (_) {
      if (mounted) showSnack(context, 'Không đọc được ảnh. Bạn thử chụp rõ hơn nhé.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final v = _voice;
    return Container(
      key: const ValueKey('bo-sentence-bar'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: pal.tintSoft,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HelpLabel(
            'Bơ điền giúp',
            help: [
              'Nói hoặc nhập một câu, Bơ điền các ô bên dưới.',
              'Nút micro bên phải: nói thay vì gõ.',
              if (widget.photo) 'Nút máy ảnh: Bơ đọc chữ trên ảnh hóa đơn, ảnh không rời khỏi máy.',
              if (widget.extraHelp != null) widget.extraHelp!,
              if (widget.example != null) 'Ví dụ: "${widget.example}".',
              'Ô nào Bơ đoán có nhãn "Bơ đoán". Bạn xem lại rồi bấm Lưu, Bơ không tự lưu.',
            ].join('\n'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('bo-sentence'),
                  controller: _text,
                  enabled: !_busy,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  maxLength: 300,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    hintText: 'Nhập hoặc nói',
                    prefixIcon: Icon(Symbols.auto_awesome_rounded, color: pal.accentInk),
                    suffixIcon: IconButton(
                      key: const ValueKey('bo-send'),
                      tooltip: 'Điền giúp',
                      onPressed: _busy ? null : _submit,
                      icon: const Icon(Symbols.arrow_upward_rounded),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              VoiceMicButton(
                listening: v?.listening ?? false,
                enabled: !_busy,
                level: v?.level ?? _idle,
                onTap: _mic,
                onHoldStart: _mic,
                onHoldEnd: () => _voice?.stop(),
              ),
              if (widget.photo) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('bo-camera'),
                  tooltip: 'Chụp hóa đơn',
                  onPressed: _busy ? null : _camera,
                  icon: const Icon(Symbols.photo_camera_rounded),
                ),
              ],
            ],
          ),
          if (v != null && v.listening) ListeningBar(level: v.level),
          if (_busy) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 2),
          ],
          if (_summary != null) ...[
            const SizedBox(height: 8),
            Text(
              _summary!,
              key: const ValueKey('bo-summary'),
              style: TextStyle(fontSize: 12, color: pal.muted),
            ),
          ],
          for (final q in _questions) ...[
            const SizedBox(height: 4),
            Text(q, style: TextStyle(fontSize: 12, color: pal.warnInk, fontWeight: FontWeight.w600)),
          ],
        ],
      ),
    );
  }
}

/// Usual reasons for cancelling a transaction (one tap; the default stays "Nhập nhầm").
const boCancelReasons = [
  BoAlt('Nhập nhầm', 'Nhập nhầm'),
  BoAlt('Bị trùng', 'Bị trùng'),
  BoAlt('Đơn bị hủy', 'Đơn bị hủy'),
  BoAlt('Đã hoàn tiền', 'Đã hoàn tiền'),
];

/// Due dates people use most, as one-tap chips (values are DateTime).
List<BoAlt> boDueChips(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final endThis = DateTime(now.year, now.month + 1, 0);
  return [
    if (endThis.difference(today).inDays >= 2) BoAlt('Cuối tháng này', endThis),
    BoAlt('Cuối tháng sau', DateTime(now.year, now.month + 2, 0)),
    BoAlt('1 tuần nữa', today.add(const Duration(days: 7))),
    BoAlt('1 tháng nữa', DateTime(now.year, now.month + 1, now.day)),
  ];
}

/// Short reason for a field filled from the sentence (shown in the "Bơ đoán" ⓘ).
String boReason(BoFill r, String field) => r.ai
    ? 'Bơ hiểu từ câu bạn vừa nói (có AI hỗ trợ).'
    : 'Bơ hiểu từ câu bạn vừa nói.';

/// Moves a confidence + alternatives from a fill into a mark (labels made by [label]).
void boMarkFrom(
  BoMarks marks,
  BoFill r,
  String field, {
  String? markAs,
  String Function(Object v)? label,
  String reason = '',
}) {
  if (!r.fields.containsKey(field)) return;
  marks.guess(
    markAs ?? field,
    reason.isEmpty ? boReason(r, field) : reason,
    confidence: r.conf(field),
    alternatives: [
      for (final a in r.alternatives[field] ?? const <Object>[]) BoAlt(label?.call(a) ?? '$a', a),
    ],
  );
}
