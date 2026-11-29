import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme/lima_tokens.dart';
import '../../core/api.dart';
import '../../core/bo/bo_assist.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../ui/lima_basics.dart';
import '../../ui/lima_feedback.dart';
import '../../ui/lima_page.dart';
import '../../ui/lima_time_field.dart';

/// Daily rhythm: wake / sleep, and work or study hours on weekdays.
enum RhythmMode {
  work('WORK', 'Đi làm', 'Làm việc'),
  study('STUDY', 'Đi học', 'Học tập'),
  free('NONE', 'Không cố định', '');

  const RhythmMode(this.kind, this.label, this.blockTitle);
  final String kind;
  final String label;
  final String blockTitle;
  static RhythmMode parse(Object? v) => values.firstWhere((m) => m.kind == v, orElse: () => RhythmMode.work);
}

class Rhythm {
  const Rhythm({this.wake, this.sleep, this.mode = RhythmMode.work, this.start, this.end});
  final String? wake;
  final String? sleep;
  final RhythmMode mode;
  final String? start;
  final String? end;

  Rhythm copyWith({String? wake, String? sleep, RhythmMode? mode, String? start, String? end}) =>
      Rhythm(wake: wake ?? this.wake, sleep: sleep ?? this.sleep, mode: mode ?? this.mode, start: start ?? this.start, end: end ?? this.end);

  bool get needsHours => mode != RhythmMode.free;

  /// Inline errors per field (null = fine). Fields not chosen yet have no error; [valid] covers them.
  Map<String, String> errors() {
    final out = <String, String>{};
    final w = minutesOf(wake), s = minutesOf(sleep), a = minutesOf(start), b = minutesOf(end);
    if (w != null && s != null && w == s) out['sleep'] = 'Giờ ngủ cần khác giờ thức dậy';
    if (needsHours && a != null && b != null && b <= a) out['end'] = 'Giờ kết thúc cần sau giờ bắt đầu';
    if (needsHours && a != null && w != null && a < w) out['start'] = 'Giờ bắt đầu cần sau giờ thức dậy';
    return out;
  }

  bool get valid => wake != null && sleep != null && (!needsHours || (start != null && end != null)) && errors().isEmpty;

  Map<String, Object?> toPrefs() => {'rhythm_wake': wake, 'rhythm_sleep': sleep, 'rhythm_mode': mode.kind, 'rhythm_start': needsHours ? start : null, 'rhythm_end': needsHours ? end : null};

  static Rhythm fromPrefs(Map<dynamic, dynamic>? m) => m == null
      ? const Rhythm()
      : Rhythm(wake: m['rhythm_wake'] as String?, sleep: m['rhythm_sleep'] as String?, mode: RhythmMode.parse(m['rhythm_mode']), start: m['rhythm_start'] as String?, end: m['rhythm_end'] as String?);
}

/// Applies the rhythm to the weekday template(s) (days 1-5): the SLEEP block becomes sleep → wake, the WORK / STUDY
/// blocks become the chosen hours (split around a lunch block when they cross it). Weekend templates are left as they
/// are. Returns only the templates that changed, ready for POST /life/templates. Pure (tested).
List<Map<String, Object?>> applyRhythm(List<Map<String, Object?>> templates, Rhythm r) {
  final out = <Map<String, Object?>>[];
  for (final t in templates) {
    final days = [for (final d in (t['days'] as List? ?? const [])) (d as num).toInt()];
    if (t['active'] == false || !days.any((d) => d >= 1 && d <= 5)) continue;
    final blocks = [for (final b in (t['blocks'] as List? ?? const [])) Map<String, Object?>.from(b as Map)];
    final next = <Map<String, Object?>>[];
    for (final b in blocks) {
      final kind = b['kind'];
      if (kind == 'SLEEP') {
        next.add({...b, 'start': r.sleep, 'end': r.wake});
      } else if (kind == 'WORK' || kind == 'STUDY') {
        continue; // replaced below
      } else {
        next.add(b);
      }
    }
    if (!next.any((b) => b['kind'] == 'SLEEP') && r.sleep != null && r.wake != null) next.add({'title': 'Ngủ', 'kind': 'SLEEP', 'start': r.sleep, 'end': r.wake});
    if (r.needsHours && r.start != null && r.end != null) {
      final a = minutesOf(r.start)!, z = minutesOf(r.end)!;
      final lunch = next.where((b) {
        if (b['kind'] != 'MEAL') return false;
        final s = minutesOf('${b['start']}'), e = minutesOf('${b['end']}');
        return s != null && e != null && s > a && e < z && s >= 11 * 60 && s <= 14 * 60;
      }).firstOrNull;
      final title = r.mode.blockTitle;
      if (lunch == null) {
        next.add({'title': title, 'kind': r.mode.kind, 'start': r.start, 'end': r.end});
      } else {
        next.add({'title': title, 'kind': r.mode.kind, 'start': r.start, 'end': lunch['start']});
        next.add({'title': title, 'kind': r.mode.kind, 'start': lunch['end'], 'end': r.end});
      }
    }
    next.sort((x, y) => (minutesOf('${x['start']}') ?? 0).compareTo(minutesOf('${y['start']}') ?? 0));
    out.add({
      'id': t['id'],
      'blocks': [
        for (final b in next)
          {
            if (b['id'] != null) 'id': b['id'],
            'title': b['title'],
            'kind': b['kind'],
            'start': b['start'],
            'end': b['end'],
            if (b['flexible'] != null) 'flexible': b['flexible'],
          },
      ],
    });
  }
  return out;
}

/// Saves the rhythm: LiMa prefs (/life/prefs) and the weekday template the schedule is generated from.
Future<void> saveRhythm(LimaApi api, Rhythm r) async {
  await api.post('/life/prefs', r.toPrefs(), queueOffline: false);
  List<Map<String, Object?>> tpls() => const [];
  var list = tpls();
  try {
    list = [for (final e in (await api.get('/life/templates') as List? ?? const [])) (e as Map).cast<String, Object?>()];
    if (list.isEmpty) {
      await api.get('/life/day', query: {'date': Fmt.iso(DateTime.now())}); // seeds the default templates
      list = [for (final e in (await api.get('/life/templates') as List? ?? const [])) (e as Map).cast<String, Object?>()];
    }
  } on ApiException {
    return; // prefs are saved; the template follows next time
  }
  for (final t in applyRhythm(list, r)) {
    await api.post('/life/templates', t, queueOffline: false);
  }
}

/// Median of clock times (minutes); evening times count after midnight so 23:30 and 00:30 average to 00:00.
String? _medianClock(List<int> mins, {bool night = false}) {
  if (mins.isEmpty) return null;
  final xs = [for (final m in mins) night && m < 12 * 60 ? m + 1440 : m]..sort();
  final m = xs[xs.length ~/ 2];
  final r = ((m % 1440) / 5).round() * 5; // nearest 5 minutes
  return hhmm(r);
}

/// Best guess of the rhythm so the owner only confirms: saved prefs first, then Health Connect sleep (median of the
/// last 14 nights), then phone first / last use, then the weekday template LiMa already uses. Pure (tested).
Rhythm suggestRhythm({Map<dynamic, dynamic>? prefs, List<Object?> health = const [], List<Object?> usage = const [], List<Object?> templates = const []}) {
  final saved = Rhythm.fromPrefs(prefs);
  if (saved.wake != null && saved.sleep != null) return saved;
  int? clock(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    return t == null ? null : t.hour * 60 + t.minute;
  }

  final beds = <int>[], wakes = <int>[];
  for (final h in health.whereType<Map>()) {
    final b = clock(h['sleep_start']), w = clock(h['sleep_end']);
    if (b != null && w != null) {
      beds.add(b);
      wakes.add(w);
    }
  }
  if (beds.length < 3) {
    beds.clear();
    wakes.clear();
    for (final u in usage.whereType<Map>()) {
      final f = minutesOf('${u['first_use'] ?? ''}'), l = minutesOf('${u['last_use'] ?? ''}');
      if (f != null && l != null) {
        wakes.add(f);
        beds.add(l);
      }
    }
  }
  String? wake = _medianClock(wakes), sleep = _medianClock(beds, night: true);
  String? start, end;
  var mode = RhythmMode.work;
  for (final t in templates.whereType<Map>()) {
    final days = [for (final d in (t['days'] as List? ?? const [])) (d as num).toInt()];
    if (t['active'] == false || !days.contains(1)) continue;
    for (final b in (t['blocks'] as List? ?? const []).whereType<Map>()) {
      final k = b['kind'];
      if (k == 'SLEEP') {
        sleep ??= '${b['start']}';
        wake ??= '${b['end']}';
      } else if (k == 'WORK' || k == 'STUDY') {
        mode = k == 'STUDY' ? RhythmMode.study : RhythmMode.work;
        final s = '${b['start']}', e = '${b['end']}';
        if (start == null || (minutesOf(s) ?? 0) < (minutesOf(start) ?? 0)) start = s;
        if (end == null || (minutesOf(e) ?? 0) > (minutesOf(end) ?? 0)) end = e;
      }
    }
  }
  return Rhythm(wake: saved.wake ?? wake, sleep: saved.sleep ?? sleep, mode: prefs?['rhythm_mode'] != null ? saved.mode : mode, start: saved.start ?? start, end: saved.end ?? end);
}

Future<Rhythm> loadRhythm(LimaApi api) async {
  Future<Object?> q(String path, [Map<String, String>? query]) async {
    try {
      return await api.get(path, query: query);
    } catch (_) {
      return null;
    }
  }

  final now = DateTime.now();
  final range = {'from': Fmt.iso(now.subtract(const Duration(days: 14))), 'to': Fmt.iso(now)};
  final r = await Future.wait([q('/life/prefs'), q('/life/health', range), q('/life/usage', range), q('/life/templates')]);
  return suggestRhythm(
    prefs: r[0] is Map ? r[0] as Map : null,
    health: r[1] is List ? r[1] as List : const [],
    usage: r[2] is Map ? ((r[2] as Map)['days'] as List? ?? const []) : const [],
    templates: r[3] is List ? r[3] as List : const [],
  );
}

/// The rhythm form (setup step 3 and Cài đặt > Nhịp sinh hoạt).
class RhythmForm extends StatelessWidget {
  const RhythmForm({super.key, required this.value, required this.onChanged});
  final Rhythm value;
  final ValueChanged<Rhythm> onChanged;

  @override
  Widget build(BuildContext context) {
    final r = value;
    final err = r.errors();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            LimaTimeField(key: const ValueKey('rhythm-wake'), label: 'Thức dậy', value: r.wake, onChanged: (v) => onChanged(r.copyWith(wake: v))),
            // Bơ: one-tap usual times (layer 3).
            BoChips(items: boTimeChips(const ['06:00', '06:30', '07:00']), selected: r.wake, onPick: (v) => onChanged(r.copyWith(wake: '$v'))),
          ]),
        ),
        const SizedBox(width: LimaSpace.m),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            LimaTimeField(key: const ValueKey('rhythm-sleep'), label: 'Đi ngủ', value: r.sleep, error: err['sleep'], onChanged: (v) => onChanged(r.copyWith(sleep: v))),
            BoChips(items: boTimeChips(const ['22:30', '23:00', '23:30']), selected: r.sleep, onPick: (v) => onChanged(r.copyWith(sleep: '$v'))),
          ]),
        ),
      ]),
      const SizedBox(height: LimaSpace.l),
      Text('Ngày thường bạn', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.lima.ink)),
      const SizedBox(height: LimaSpace.s),
      LimaSegmented<RhythmMode>(values: RhythmMode.values, labels: [for (final m in RhythmMode.values) m.label], selected: r.mode, onChanged: (m) => onChanged(r.copyWith(mode: m))),
      AnimatedSize(
        duration: LimaMotion.normal,
        curve: LimaMotion.curve,
        child: !r.needsHours
            ? const SizedBox(width: double.infinity)
            : Padding(
                padding: const EdgeInsets.only(top: LimaSpace.l),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: LimaTimeField(key: const ValueKey('rhythm-start'), label: 'Bắt đầu', value: r.start, error: err['start'], onChanged: (v) => onChanged(r.copyWith(start: v)))),
                  const SizedBox(width: LimaSpace.m),
                  Expanded(child: LimaTimeField(key: const ValueKey('rhythm-end'), label: 'Kết thúc', value: r.end, error: err['end'], onChanged: (v) => onChanged(r.copyWith(end: v)))),
                ]),
              ),
      ),
    ]);
  }
}

/// Cài đặt > Nhịp sinh hoạt.
class RhythmPage extends ConsumerStatefulWidget {
  const RhythmPage({super.key});
  @override
  ConsumerState<RhythmPage> createState() => _RhythmPageState();
}

class _RhythmPageState extends ConsumerState<RhythmPage> {
  Rhythm? _r;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    loadRhythm(ref.read(limaApiProvider)).then((r) {
      if (mounted) setState(() => _r = r);
    });
  }

  Future<void> _save() async {
    final r = _r;
    if (r == null || !r.valid) return;
    setState(() => _busy = true);
    try {
      await saveRhythm(ref.read(limaApiProvider), r);
      ref.invalidate(dayProvider);
      if (mounted) LimaToast.show(context, 'Đã lưu nhịp sinh hoạt');
    } on ApiException catch (e) {
      if (mounted) {
        await LimaDialog.show(context, title: 'Chưa lưu được', message: e.offline ? 'Không có kết nối mạng.\nThử lại khi có mạng.' : e.message, primary: 'Đóng', tone: LimaTone.warning);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    return LimaSubPage(title: 'Nhịp sinh hoạt', subtitle: 'LiMa xếp lịch ngày thường theo đây', children: [
      if (r == null)
        const Padding(padding: EdgeInsets.all(LimaSpace.xl), child: Center(child: CircularProgressIndicator()))
      else ...[
        const SizedBox(height: LimaSpace.s),
        RhythmForm(value: r, onChanged: (v) => setState(() => _r = v)),
        const SizedBox(height: LimaSpace.xl),
        LimaButton(label: 'Lưu', icon: Symbols.check_rounded, busy: _busy, onPressed: r.valid ? _save : null),
      ],
    ]);
  }
}
