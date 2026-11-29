import 'dart:async';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/art/art.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_inputs.dart';
import '../../core/life_native.dart';
import '../../ui/lima_page.dart';
import '../insights/wellbeing_support.dart';
import '../../core/secure_window.dart';
import '../vault/vault.dart' show BiometricUnlock;
import 'journal_crypto.dart';
import 'journal_session.dart';

/// Labels of mindset entries shown in the journal list.
const entryKindLabels = {'GRATITUDE': '3 điều tốt', 'REFRAME': 'Nhìn lại suy nghĩ', 'DECISION': 'Quyết định', 'DECISION_REVIEW': 'Xem lại quyết định', 'LEARNED': 'Học được gì', 'FOCUS_NOTE': 'Ghi chú tập trung'};

/// A decision is due for review when its review date has come and no review points at it yet.
bool decisionDue(JournalEntry e, Iterable<JournalEntry> all, DateTime now) {
  if (e.kind != 'DECISION') return false;
  final on = DateTime.tryParse('${e.extra['review_on'] ?? ''}');
  if (on == null || now.isBefore(on)) return false;
  return !all.any((x) => x.kind == 'DECISION_REVIEW' && x.extra['decision_at'] == e.at.toIso8601String());
}

const moodLabels = {1: 'Rất buồn', 2: 'Buồn', 3: 'Bình thường', 4: 'Vui', 5: 'Rất vui'};
const moodIcons = {
  1: Symbols.sentiment_very_dissatisfied_rounded,
  2: Symbols.sentiment_dissatisfied_rounded,
  3: Symbols.sentiment_neutral_rounded,
  4: Symbols.sentiment_satisfied_rounded,
  5: Symbols.sentiment_very_satisfied_rounded,
};

/// Private journal: its own lock (Mã nhật ký), auto-lock after 1 minute in the background, entries encrypted on the
/// device; the server and the AI only ever see ciphertext.
class JournalPage extends ConsumerStatefulWidget {
  const JournalPage({super.key, this.crypto});
  final JournalCrypto? crypto;
  @override
  ConsumerState<JournalPage> createState() => _JournalPageState();
}

class _JournalPageState extends ConsumerState<JournalPage> with WidgetsBindingObserver {
  late final JournalCrypto _crypto = widget.crypto ?? JournalCrypto();
  Map<String, Object?>? _env;
  bool _loading = true;
  SecretKey? _key;
  DateTime? _pausedAt;
  final _pass = TextEditingController();
  final _pass2 = TextEditingController();
  String? _err;
  bool _busy = false;
  List<({String id, String day, JournalEntry entry})> _entries = const [];
  late final BiometricUnlock _bio = BiometricUnlock(ref.read(lifeNativeProvider), ref.read(limaApiProvider).store, 'journal');
  bool _bioOn = false;

  /// Sets / clears the in-memory key (shared with the mindset tools).
  void _setKey(SecretKey? k) {
    setState(() {
      _key = k;
      if (k == null) _entries = const [];
    });
    ref.read(journalKeyProvider.notifier).set(k);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SecureWindow.hold('journal');
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SecureWindow.release('journal');
    _pass.dispose();
    _pass2.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) _pausedAt = DateTime.now();
    if (s == AppLifecycleState.resumed && _pausedAt != null && DateTime.now().difference(_pausedAt!) > const Duration(minutes: 1)) {
      _setKey(null);
    }
  }

  Future<void> _load() async {
    try {
      final env = await ref.read(limaApiProvider).get('/life/journal/key');
      final bio = await _bio.enabled();
      final shared = ref.read(journalKeyProvider);
      setState(() {
        _env = env == null ? null : (env as Map).cast<String, Object?>();
        _bioOn = bio;
        _loading = false;
      });
      if (shared != null) {
        _setKey(shared);
        await _list();
      } else if (bio && _env != null) {
        await _unlockBio();
      }
    } on ApiException catch (e) {
      setState(() {
        _err = e.message;
        _loading = false;
      });
    }
  }

  Future<void> _setup() async {
    if (_pass.text.length < 6) return setState(() => _err = 'Mã nhật ký cần ít nhất 6 ký tự');
    if (_pass.text != _pass2.text) return setState(() => _err = 'Hai lần nhập chưa khớp');
    setState(() => _busy = true);
    final r = await _crypto.setup(_pass.text);
    await ref.read(limaApiProvider).put('/life/journal/key', r.envelope);
    if (!mounted) return;
    await LimaDialog.show(context, title: 'Lưu mã khôi phục', message: '${r.recoveryKey}\n\nChỉ hiện một lần. Mất cả mã nhật ký và mã này thì không ai mở lại được nhật ký.', primary: 'Đã lưu', tone: LimaTone.warning);
    setState(() {
      _env = r.envelope;
      _busy = false;
      _pass.clear();
      _pass2.clear();
    });
    _setKey(r.dataKey);
    await _list();
  }

  Future<void> _unlock({bool recovery = false}) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final k = recovery ? await _crypto.recover(_pass.text, _env!) : await _crypto.unlock(_pass.text, _env!);
      _setKey(k);
      _pass.clear();
      await _list();
    } on JournalLockedException {
      setState(() => _err = recovery ? 'Mã khôi phục không đúng' : 'Mã nhật ký không đúng');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Biometric unlock: the data key comes back from the Keystore (invalidated when biometrics change).
  Future<void> _unlockBio() async {
    final r = await _bio.unlock();
    if (r.invalidated && mounted) {
      setState(() => _bioOn = false);
      LimaToast.show(context, 'Sinh trắc trên máy đã thay đổi, hãy nhập mã nhật ký', tone: LimaTone.warning);
    }
    if (r.bytes == null || _env == null) return;
    try {
      _setKey(await _crypto.unlockWithKeyBytes(r.bytes!, _env!));
      await _list();
    } on JournalLockedException {
      await _bio.disable();
      if (mounted) setState(() => _bioOn = false);
    }
  }

  /// Decision journal: write how it turned out (stored as its own encrypted entry pointing at the decision).
  Future<void> _reviewDecision(String id, JournalEntry d) async {
    final out = TextEditingController();
    final learned = TextEditingController();
    final ok = await showLimaSheet<bool>(context,
        title: 'Xem lại quyết định',
        apply: 'Lưu',
        onApply: () => true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(d.text, style: TextStyle(fontSize: LimaType.body, fontWeight: FontWeight.w700, color: context.lima.ink)),
          const SizedBox(height: LimaSpace.m),
          LimaTextField(label: 'Kết quả thực tế', placeholder: LimaTextField.nhap('kết quả'), controller: out, maxLines: 3),
          const SizedBox(height: LimaSpace.m),
          LimaTextField(label: 'Lần sau sẽ làm khác gì', placeholder: LimaTextField.nhap('điều rút ra'), controller: learned, maxLines: 2),
        ]));
    if (ok != true || _key == null || out.text.trim().isEmpty) return;
    final now = DateTime.now();
    final ct = await _crypto.encryptEntry(_key!, JournalEntry(text: out.text.trim(), mood: 3, at: now, kind: 'DECISION_REVIEW', extra: {'decision_at': d.at.toIso8601String(), 'learned': learned.text.trim()}));
    await ref.read(limaApiProvider).post('/life/journal', {'id': LimaApi.newId(), 'day': Fmt.iso(now), 'ciphertext': ct, 'alg': JournalCrypto.alg});
    await _list();
  }

  Future<void> _list() async {
    final now = DateTime.now();
    final rows = await ref.read(limaApiProvider).get('/life/journal', query: {'from': Fmt.iso(now.subtract(const Duration(days: 60))), 'to': Fmt.iso(now)});
    final out = <({String id, String day, JournalEntry entry})>[];
    for (final r in (rows as List? ?? const [])) {
      final m = (r as Map).cast<String, Object?>();
      try {
        out.add((id: '${m['id']}', day: '${m['day']}', entry: await _crypto.decryptEntry(_key!, '${m['ciphertext']}')));
      } catch (_) {}
    }
    if (mounted) setState(() => _entries = out);
  }

  /// Today's last mood (1..5) from the mood log (widget, earlier entries); only the number, never any text.
  Future<int?> _todayMood() async {
    try {
      final now = DateTime.now();
      final rows = await ref.read(limaApiProvider).get('/life/mood', query: {'from': Fmt.iso(now), 'to': Fmt.iso(now)});
      final ms = [for (final r in (rows as List? ?? const [])) if (r is Map && r['mood'] is num) (r['mood'] as num).toInt()];
      return ms.isEmpty ? null : ms.last.clamp(1, 5);
    } catch (_) {
      return null;
    }
  }

  Future<void> _write() async {
    final text = TextEditingController();
    final marks = BoMarks();
    int? mood;
    String? place;
    final tags = <String>{};
    // Tags used before: from the entries already decrypted on this phone (never sent anywhere).
    final usedTags = {for (final e in _entries) ...e.entry.tags}.take(6).toList();
    String? err;
    StateSetter? setSheet;
    _todayMood().then((m) {
      if (m == null || mood != null) return;
      mood = m;
      marks.guess('mood', 'Tâm trạng bạn đã ghi hôm nay');
      setSheet?.call(() {});
    });
    await showLimaSheet<void>(
      context,
      title: 'Hôm nay của bạn thế nào?',
      child: StatefulBuilder(builder: (c, set) {
        setSheet = set;
        final p = c.lima;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Metadata only (mood, tags, place), rules on the phone: the journal text below never goes to Bơ or the AI.
          BoSentenceBar(
            form: BoForm.journalMeta,
            allowAi: false,
            label: 'Bơ điền tâm trạng',
            example: 'vui, đi cà phê #banbe',
            onFill: (r, _) {
              set(() {
                mood = r.get<int>('mood') ?? mood;
                tags.addAll(r.get<List<String>>('tags') ?? const []);
                place = r.get<String>('place') ?? place;
                err = null;
              });
              boMarkFrom(marks, r, 'mood');
            },
          ),
          const SizedBox(height: LimaSpace.l),
          Text('Tâm trạng', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          BoField(
            marks: marks,
            field: 'mood',
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            for (final m in moodLabels.keys)
              Tooltip(
                message: moodLabels[m]!,
                child: InkWell(
                  key: ValueKey('mood-$m'),
                  customBorder: const CircleBorder(),
                  onTap: () {
                    set(() => mood = m);
                    marks.clear('mood');
                  },
                  child: Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: mood == m ? p.primary : p.primarySoft),
                    child: Icon(moodIcons[m], color: mood == m ? Colors.white : p.primaryInk, size: 28, semanticLabel: moodLabels[m]),
                  ),
                ),
              ),
            ]),
          ),
          if (err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(err!, style: TextStyle(color: p.danger, fontSize: LimaType.caption))),
          const SizedBox(height: LimaSpace.l),
          Text('Nhãn', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.ink)),
          const SizedBox(height: LimaSpace.s),
          Wrap(spacing: LimaSpace.s, runSpacing: LimaSpace.s, children: [
            for (final t in {...tags, ...usedTags})
              BoChip(key: ValueKey('tag-$t'), label: '#$t', selected: tags.contains(t), onTap: () => set(() => tags.contains(t) ? tags.remove(t) : tags.add(t))),
            if (tags.isEmpty && usedTags.isEmpty) Text('Thêm nhãn bằng dấu # ở ô Bơ điền tâm trạng', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ]),
          if (place != null) ...[
            const SizedBox(height: LimaSpace.s),
            Text('Ở $place', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
          ],
          const SizedBox(height: LimaSpace.l),
          LimaTextField(label: 'Ghi chép', placeholder: LimaTextField.nhap('điều bạn muốn ghi lại'), controller: text, maxLines: 6),
          const SizedBox(height: LimaSpace.xl),
          LimaButton(
            label: 'Lưu vào nhật ký',
            onPressed: () async {
              if (mood == null) return set(() => err = 'Bạn chưa chọn tâm trạng');
              final now = DateTime.now();
              final ct = await _crypto.encryptEntry(_key!, JournalEntry(text: text.text.trim(), mood: mood!, at: now, tags: tags.toList(), place: place));
              await ref.read(limaApiProvider).post('/life/journal', {'id': LimaApi.newId(), 'day': Fmt.iso(now), 'ciphertext': ct, 'alg': JournalCrypto.alg});
              // Only the 1..5 value feeds the energy model; the text stays encrypted.
              ref.read(limaApiProvider).post('/life/mood', {'id': LimaApi.newId(), 'mood': mood, 'source': 'JOURNAL'}).ignore();
              if (c.mounted) Navigator.pop(c);
              await _list();
              if (mounted) await showWellbeingSupport(context, text.text);
            },
          ),
        ]);
      }),
    );
    // The sheet may still be animating out: [marks] is left to the GC rather than disposed under a live listener.
    setSheet = null;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.lima;
    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_key == null) {
      final first = _env == null;
      body = ListView(padding: const EdgeInsets.all(LimaSpace.screen), children: [
        const Center(child: _VaultTile()),
        const SizedBox(height: LimaSpace.l),
        Text(first ? 'Tạo mã nhật ký' : 'Nhật ký đang khóa', textAlign: TextAlign.center, style: TextStyle(fontSize: LimaType.subTitle, fontWeight: FontWeight.w800, color: p.ink)),
        const SizedBox(height: LimaSpace.xl),
        LimaTextField(
          label: first ? 'Mã nhật ký' : 'Mã nhật ký hoặc mã khôi phục',
          placeholder: LimaTextField.nhap('mã'),
          controller: _pass,
          obscure: true,
          error: _err,
          info: 'Nhật ký được mã hóa ngay trên máy. Máy chủ và Bơ không đọc được.',
        ),
        if (first) ...[
          const SizedBox(height: LimaSpace.l),
          LimaTextField(label: 'Nhập lại mã', placeholder: LimaTextField.nhap('lại mã'), controller: _pass2, obscure: true),
        ],
        const SizedBox(height: LimaSpace.xl),
        LimaButton(label: first ? 'Tạo và mở nhật ký' : 'Mở nhật ký', busy: _busy, onPressed: first ? _setup : () => _unlock()),
        if (!first && _bioOn) ...[
          const SizedBox(height: LimaSpace.m),
          LimaButton(label: 'Mở bằng vân tay hoặc khuôn mặt', kind: LimaButtonKind.soft, icon: Symbols.fingerprint_rounded, height: 48, onPressed: _unlockBio),
        ],
        if (!first) ...[
          const SizedBox(height: LimaSpace.m),
          LimaButton(label: 'Dùng mã khôi phục', kind: LimaButtonKind.outline, height: 48, onPressed: () => _unlock(recovery: true)),
        ],
      ]);
    } else {
      body = ListView(padding: const EdgeInsets.fromLTRB(LimaSpace.screen, LimaSpace.s, LimaSpace.screen, 40), children: [
        LimaButton(label: 'Viết nhật ký hôm nay', kind: LimaButtonKind.sunrise, onPressed: _write),
        const SizedBox(height: LimaSpace.m),
        LimaToggleRow(
          icon: Symbols.fingerprint_rounded,
          title: 'Mở bằng sinh trắc',
          detail: 'Tự tắt khi bạn thêm vân tay hoặc khuôn mặt mới',
          value: _bioOn,
          onChanged: (v) async {
            if (v) {
              final ok = await _bio.enable(_key!);
              if (!mounted || !context.mounted) return;
              if (!ok) LimaToast.show(context, 'Máy chưa bật vân tay hoặc khuôn mặt', tone: LimaTone.warning);
              setState(() => _bioOn = ok);
            } else {
              await _bio.disable();
              if (mounted) setState(() => _bioOn = false);
            }
          },
        ),
        const SizedBox(height: LimaSpace.l),
        if (_entries.isEmpty) const LimaEmpty(art: LimaIllustrationKind.emptyJournal, title: 'Chưa có trang nào'),
        for (final e in _entries) ...[
          LimaCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(moodIcons[e.entry.mood], color: p.primary),
                const SizedBox(width: LimaSpace.s),
                Text(entryKindLabels[e.entry.kind] ?? moodLabels[e.entry.mood] ?? '', style: TextStyle(fontSize: LimaType.cardTitleSmall, fontWeight: FontWeight.w700, color: p.ink)),
              ]),
              Text('${Fmt.dayLabel(e.entry.at)} - ${Fmt.time(e.entry.at)}', style: TextStyle(fontSize: LimaType.caption, color: p.muted)),
              if (e.entry.text.isNotEmpty) ...[const SizedBox(height: LimaSpace.s), Text(e.entry.text, style: TextStyle(fontSize: LimaType.body, height: 1.5, color: p.ink))],
              if (decisionDue(e.entry, _entries.map((x) => x.entry), DateTime.now())) ...[
                const SizedBox(height: LimaSpace.m),
                LimaButton(label: 'Đến lúc xem lại quyết định', kind: LimaButtonKind.soft, height: 44, onPressed: () => _reviewDecision(e.id, e.entry)),
              ],
            ]),
          ),
          const SizedBox(height: LimaSpace.m),
        ],
      ]);
    }
    return Scaffold(
      body: LimaBackground(
        child: SafeArea(
          child: LimaHeaderArea(
            art: LimaHeaderKind.journal,
            show: _key == null,
            child: Column(children: [
              LimaHeader(title: 'Nhật ký', actionIcon: _key == null ? null : Symbols.lock_rounded, actionLabel: 'Khóa nhật ký', action: () => _setKey(null)),
              Expanded(child: body),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Locked-journal mark: LiMa's vault icon on the sunrise tile.
class _VaultTile extends StatelessWidget {
  const _VaultTile();
  @override
  Widget build(BuildContext context) => Container(
        width: 64,
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(gradient: LimaGradients.sunrise, borderRadius: BorderRadius.circular(21)),
        child: const LimaIcon(LimaIcons.vault, size: 34, color: Colors.white, duotone: false),
      );
}
