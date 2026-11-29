import 'dart:math';

import '../../core/format.dart';

// Pure logic for phase 2 (D-033): phone-usage aggregation (on device), Health Connect mapping, the hourly energy
// model and the wellbeing check. No I/O here, so everything is unit-tested with plain data.

// ---------------------------------------------------------------- phone usage

const usageCategories = {
  'social': 'Mạng xã hội',
  'video': 'Giải trí video',
  'game': 'Trò chơi',
  'chat': 'Nhắn tin',
  'study': 'Học tập',
  'work': 'Công việc',
  'music': 'Âm nhạc',
  'shopping': 'Mua sắm',
  'news': 'Tin tức',
  'other': 'Khác',
};

/// Well-known apps. Only these labels may leave the phone (in the daily top list); any other app is counted only in
/// its category, never by name or package.
const knownApps = <String, (String, String)>{
  'com.zhiliaoapp.musically': ('TikTok', 'video'),
  'com.ss.android.ugc.trill': ('TikTok', 'video'),
  'com.google.android.youtube': ('YouTube', 'video'),
  'com.netflix.mediaclient': ('Netflix', 'video'),
  'com.facebook.katana': ('Facebook', 'social'),
  'com.facebook.lite': ('Facebook', 'social'),
  'com.instagram.android': ('Instagram', 'social'),
  'com.instagram.barcelona': ('Threads', 'social'),
  'com.twitter.android': ('X', 'social'),
  'com.facebook.orca': ('Messenger', 'chat'),
  'com.zing.zalo': ('Zalo', 'chat'),
  'org.telegram.messenger': ('Telegram', 'chat'),
  'com.whatsapp': ('WhatsApp', 'chat'),
  'com.spotify.music': ('Spotify', 'music'),
  'com.zing.mp3': ('Zing MP3', 'music'),
  'com.shopee.vn': ('Shopee', 'shopping'),
  'com.lazada.android': ('Lazada', 'shopping'),
  'vn.tiki.app.tikiandroid': ('Tiki', 'shopping'),
  'com.google.android.gm': ('Gmail', 'work'),
  'com.Slack': ('Slack', 'work'),
  'com.microsoft.teams': ('Teams', 'work'),
  'com.google.android.apps.docs.editors.docs': ('Google Docs', 'work'),
  'com.duolingo': ('Duolingo', 'study'),
  'com.google.android.apps.classroom': ('Classroom', 'study'),
  'fr.playsoft.vnexpress': ('VnExpress', 'news'),
  'com.epi': ('Báo Mới', 'news'),
  'com.garena.game.kgvn': ('Liên Quân', 'game'),
  'com.vng.pubgmobile': ('PUBG', 'game'),
};

String categoryOf(String pkg) {
  final k = knownApps[pkg];
  if (k != null) return k.$2;
  final p = pkg.toLowerCase();
  if (p.contains('game') || p.contains('garena') || p.contains('supercell')) return 'game';
  return 'other';
}

/// One day's aggregate (the only usage data that leaves the phone). [day] is a local date.
Map<String, Object?> aggregateUsageDay(DateTime day, List<({String pkg, int start, int end})> sessions, List<int> unlocks) {
  final d0 = DateTime(day.year, day.month, day.day);
  final d1 = d0.add(const Duration(days: 1));
  final lo = d0.millisecondsSinceEpoch, hi = d1.millisecondsSinceEpoch;
  final night = [
    (d0.millisecondsSinceEpoch, d0.add(const Duration(hours: 2)).millisecondsSinceEpoch),
    (d0.add(const Duration(hours: 23)).millisecondsSinceEpoch, hi),
  ];
  final catMs = <String, int>{};
  final appMs = <String, int>{};
  final appHourMs = <String, Map<int, int>>{};
  var lateMs = 0;
  int? first, last;
  var totalMs = 0;
  for (final s in sessions) {
    final a = max(s.start, lo), b = min(s.end, hi);
    if (b <= a) continue;
    final ms = b - a;
    totalMs += ms;
    final cat = categoryOf(s.pkg);
    catMs[cat] = (catMs[cat] ?? 0) + ms;
    final label = knownApps[s.pkg]?.$1;
    if (label != null) {
      appMs[label] = (appMs[label] ?? 0) + ms;
      final hours = appHourMs.putIfAbsent(label, () => {});
      for (var t = a; t < b;) {
        final dt = DateTime.fromMillisecondsSinceEpoch(t);
        final next = min(b, DateTime(dt.year, dt.month, dt.day, dt.hour + 1).millisecondsSinceEpoch);
        hours[dt.hour] = (hours[dt.hour] ?? 0) + (next - t);
        t = next;
      }
    }
    for (final (x, y) in night) {
      final int o = min<int>(b, y) - max<int>(a, x);
      if (o > 0) lateMs += o;
    }
    first = first == null ? a : min(first, a);
    last = last == null ? b : max(last, b);
  }
  int mins(int ms) => (ms / 60000).round();
  final top = appMs.entries.toList()..sort((x, y) => y.value.compareTo(x.value));
  final category = {for (final e in knownApps.values) e.$1: e.$2};
  return {
    'day': Fmt.iso(d0),
    'minutes': {for (final e in catMs.entries) if (mins(e.value) > 0) e.key: min(1440, mins(e.value))},
    'top_apps': [
      for (final e in top.take(8))
        if (mins(e.value) > 0)
          {
            'label': e.key,
            'category': category[e.key],
            'minutes': min(1440, mins(e.value)),
            'peak_hour': (appHourMs[e.key]!.entries.toList()..sort((x, y) => y.value.compareTo(x.value))).first.key,
          },
    ],
    'total_min': min(1440, mins(totalMs)),
    'unlocks': min(2000, unlocks.where((u) => u >= lo && u < hi).length),
    'late_night_min': min(1440, mins(lateMs)),
    'first_use': first == null ? null : Fmt.time(DateTime.fromMillisecondsSinceEpoch(first)),
    'last_use': last == null ? null : Fmt.time(DateTime.fromMillisecondsSinceEpoch(last)),
  };
}

/// Weekly-review lines from GET /life/usage summary (one fact per line).
List<String> usageInsightLines(Map<String, Object?> summary) {
  final out = <String>[];
  final days = (summary['days'] as num?)?.toInt() ?? 0;
  if (days == 0) return out;
  final top = (summary['top_app'] as Map?)?.cast<String, Object?>();
  if (top != null) {
    final peak = (top['peak_hour'] as num?)?.toInt();
    final when = peak == null ? '' : ', nhiều nhất ${_hh(peak)} - ${_hh((peak + 1) % 24)}';
    out.add('${top['label']} ${Fmt.duration((top['minutes'] as num).toInt())}/tuần$when');
  }
  out.add('Trung bình ${Fmt.duration((summary['avg_min_per_day'] as num?)?.toInt() ?? 0)}/ngày');
  final lateNights = (summary['late_nights'] as num?)?.toInt() ?? 0;
  if (lateNights > 0) out.add('Dùng điện thoại sau 23:00: $lateNights đêm');
  final unlocks = (summary['avg_unlocks'] as num?)?.toInt() ?? 0;
  if (unlocks > 0) out.add('Mở khóa trung bình $unlocks lần/ngày');
  return out;
}

/// A gentle sleep suggestion when late-night use is frequent (never medical).
String? usageSleepTip(Map<String, Object?> summary) {
  final lateNights = (summary['late_nights'] as num?)?.toInt() ?? 0;
  if (lateNights < 3) return null;
  return 'Tuần này bạn dùng điện thoại muộn $lateNights đêm. Thử đặt điện thoại xa giường từ 23:00 để dễ ngủ hơn.';
}

String _hh(int h) => '${h.toString().padLeft(2, '0')}:00';

// ---------------------------------------------------------------- Health Connect

const _exerciseNames = {56: 'Chạy bộ', 79: 'Đi bộ', 8: 'Đạp xe', 73: 'Bơi', 74: 'Bơi', 83: 'Yoga', 70: 'Tập tạ', 2: 'Cầu lông', 64: 'Bóng đá'};

/// Body for POST /life/health for local [day] from a Health Connect read of [day-1 18:00, day+1 00:00).
/// Sleep: sessions ending on [day] between 00:00 and 14:00 (last night); the longest is the main sleep.
Map<String, Object?> healthBody(DateTime day, Map<String, Object?> raw) {
  final d0 = DateTime(day.year, day.month, day.day);
  final d1 = d0.add(const Duration(days: 1));
  List<({int start, int end, int? type})> list(String k) => [
        for (final s in (raw[k] as List? ?? const []))
          if (s is Map) (start: (s['start'] as num).toInt(), end: (s['end'] as num).toInt(), type: (s['type'] as num?)?.toInt()),
      ];
  final sleep = list('sleep').where((s) {
    final e = DateTime.fromMillisecondsSinceEpoch(s.end);
    return !e.isBefore(d0) && e.isBefore(d0.add(const Duration(hours: 14))) && s.end > s.start;
  }).toList()
    ..sort((a, b) => (b.end - b.start).compareTo(a.end - a.start));
  final exercise = list('exercise').where((s) => s.start >= d0.millisecondsSinceEpoch && s.start < d1.millisecondsSinceEpoch && s.end > s.start).toList();
  String iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();
  int mins(Iterable<({int start, int end, int? type})> l) => l.fold(0, (a, s) => a + ((s.end - s.start) / 60000).round());
  final main = sleep.isEmpty ? null : sleep.first;
  return {
    'day': Fmt.iso(d0),
    'steps': min(200000, (raw['steps'] as num?)?.toInt() ?? 0),
    'sleep_min': min(1440, mins(sleep)),
    'sleep_start': main == null ? null : iso(main.start),
    'sleep_end': main == null ? null : iso(main.end),
    'exercise_min': min(1440, mins(exercise)),
    'sessions': [
      if (main != null && main.end - main.start <= 16 * 3600000) {'type': 'SLEEP', 'start': iso(main.start), 'end': iso(main.end), 'title': 'Ngủ'},
      for (final e in exercise.take(11))
        if (e.end - e.start <= 16 * 3600000) {'type': 'EXERCISE', 'start': iso(e.start), 'end': iso(e.end), 'title': _exerciseNames[e.type] ?? 'Vận động'},
    ],
  };
}

// ---------------------------------------------------------------- energy model

class EnergyCurve {
  const EnergyCurve({required this.hours, required this.confidence, required this.inputs, required this.peaks});

  /// 24 values 0..100 (local hours).
  final List<int> hours;

  /// 'Thấp' | 'Vừa' | 'Cao' (how much personal data the estimate used)
  final String confidence;

  /// One line per input that moved the curve (shown in the tooltip).
  final List<String> inputs;

  /// Best start hours for deep work (two-hour windows), highest first.
  final List<int> peaks;
}

/// Hourly energy estimate. Base: a typical two-peak daily rhythm (morning peak, post-lunch dip, late-afternoon second
/// peak) shifted by the owner's chronotype (mid-sleep from Health Connect). Personal signals: how often focused blocks
/// were done vs skipped at each hour (28 days), focus sessions, last night's sleep, recent mood, late-night phone use.
/// An estimate for planning only; never a medical statement.
EnergyCurve energyModel(Map<String, Object?> inp, {DateTime? now}) {
  const base = [20, 15, 12, 10, 12, 20, 35, 50, 65, 78, 85, 82, 70, 58, 55, 62, 72, 75, 68, 58, 50, 42, 34, 26];
  final inputs = <String>[];
  var dataPoints = 0;

  final health = [for (final h in (inp['health'] as List? ?? const [])) (h as Map).cast<String, Object?>()];
  // chronotype shift from mid-sleep (typical mid-sleep 03:00)
  var shift = 0;
  final sleeps = health.where((h) => h['sleep_start'] != null && h['sleep_end'] != null).toList();
  if (sleeps.isNotEmpty) {
    final mids = <double>[];
    for (final h in sleeps) {
      final s = DateTime.parse('${h['sleep_start']}').toLocal(), e = DateTime.parse('${h['sleep_end']}').toLocal();
      final mid = s.add(e.difference(s) ~/ 2);
      var hm = mid.hour + mid.minute / 60;
      if (hm > 15) hm -= 24;
      mids.add(hm);
    }
    final avg = mids.reduce((a, b) => a + b) / mids.length;
    shift = (avg - 3).round().clamp(-3, 3);
    if (shift != 0) inputs.add(shift > 0 ? 'Bạn ngủ muộn hơn, đỉnh năng lượng dời $shift giờ' : 'Bạn ngủ sớm hơn, đỉnh năng lượng sớm ${-shift} giờ');
    dataPoints += sleeps.length * 3;
  }
  final v = List<double>.generate(24, (h) => base[(h - shift + 24) % 24].toDouble());

  // personal completion pattern
  final byHour = {for (final x in (inp['by_hour'] as List? ?? const [])) ((x as Map)['hour'] as num).toInt(): x.cast<String, Object?>()};
  var usedPattern = false;
  byHour.forEach((h, x) {
    final done = (x['done'] as num?)?.toInt() ?? 0, skipped = (x['skipped'] as num?)?.toInt() ?? 0;
    final n = done + skipped;
    if (n == 0 || h < 0 || h > 23) return;
    dataPoints += n;
    final rate = (done + 1) / (n + 2); // smoothed
    v[h] += (rate - 0.5) * 30 * min(1, n / 6);
    usedPattern = true;
  });
  if (usedPattern) inputs.add('Giờ bạn thường hoàn thành hoặc bỏ qua việc cần tập trung');

  final focus = [for (final x in (inp['focus_by_hour'] as List? ?? const [])) (x as Map).cast<String, Object?>()];
  for (final f in focus) {
    final h = (f['hour'] as num).toInt(), m = (f['minutes'] as num?)?.toInt() ?? 0, d = (f['distractions'] as num?)?.toInt() ?? 0;
    if (m <= 0 || h < 0 || h > 23) continue;
    dataPoints += (m / 25).ceil();
    v[h] += min(8, m / 25 * 2) - min(6, d.toDouble());
  }
  if (focus.isNotEmpty) inputs.add('Các phiên tập trung trước đây');

  // last night's sleep
  if (health.isNotEmpty) {
    final last = health.last;
    final sm = (last['sleep_min'] as num?)?.toInt() ?? 0;
    if (sm > 0) {
      if (sm < 420) {
        final cut = min(20.0, (420 - sm) / 6);
        for (var h = 0; h < 24; h++) {
          v[h] -= cut;
        }
        inputs.add('Đêm qua ngủ ${Fmt.duration(sm)}, ít hơn 7 giờ');
      } else if (sm >= 480) {
        for (var h = 0; h < 24; h++) {
          v[h] += 4;
        }
        inputs.add('Đêm qua ngủ đủ ${Fmt.duration(sm)}');
      }
    }
  }

  final moods = [for (final m in (inp['moods'] as List? ?? const [])) ((m as Map)['mood'] as num).toInt()];
  if (moods.isNotEmpty) {
    final avg = moods.reduce((a, b) => a + b) / moods.length;
    dataPoints += moods.length;
    for (var h = 0; h < 24; h++) {
      v[h] += (avg - 3) * 4;
    }
    inputs.add('Tâm trạng gần đây');
  }

  final usage = [for (final u in (inp['usage'] as List? ?? const [])) (u as Map).cast<String, Object?>()];
  if (usage.isNotEmpty) {
    final late = (usage.last['late_night_min'] as num?)?.toInt() ?? 0;
    if (late >= 60) {
      for (var h = 6; h < 12; h++) {
        v[h] -= 8;
      }
      inputs.add('Dùng điện thoại muộn đêm qua (${Fmt.duration(late)})');
    }
  }

  final hours = [for (final x in v) x.round().clamp(0, 100)];
  final windows = <(int, int)>[for (var h = 6; h < 22; h++) (h, hours[h] + hours[h + 1])]..sort((a, b) => b.$2.compareTo(a.$2));
  final peaks = <int>[];
  for (final w in windows) {
    if (peaks.every((p) => (p - w.$1).abs() >= 3)) peaks.add(w.$1);
    if (peaks.length == 2) break;
  }
  final confidence = dataPoints < 10 ? 'Thấp' : dataPoints < 40 ? 'Vừa' : 'Cao';
  if (inputs.isEmpty) inputs.add('Chưa đủ dữ liệu của bạn: đang dùng nhịp sinh học phổ biến');
  return EnergyCurve(hours: hours, confidence: confidence, inputs: inputs, peaks: peaks);
}

// ---------------------------------------------------------------- wellbeing safety

enum Distress { none, concern, severe }

String _fold(String s) {
  const from = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
  const to = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
  final b = StringBuffer();
  for (final c in s.toLowerCase().split('')) {
    final i = from.indexOf(c);
    b.write(i >= 0 ? to[i] : c);
  }
  return b.toString();
}

const _severe = ['muon chet', 'tu tu', 'tu sat', 'khong muon song', 'ket thuc cuoc doi', 'tu lam hai', 'cat tay', 'chan song', 'bien mat khoi the gioi'];
const _concern = ['tuyet vong', 'tram cam', 'kiet suc', 'vo dung', 'khong ai can minh', 'qua met moi', 'bat luc', 'hoang loan', 'mat ngu nhieu dem'];

/// On-device check of text the owner wrote (journal, reframing). Never sent anywhere, never a diagnosis.
Distress distressLevel(String text) {
  final t = _fold(text);
  if (_severe.any(t.contains)) return Distress.severe;
  if (_concern.any(t.contains)) return Distress.concern;
  return Distress.none;
}

const supportTitle = 'Bạn không một mình';
const supportSevere = 'Nếu bạn đang nghĩ đến việc làm hại bản thân, hãy gọi ngay. Bạn cũng có thể nhắn cho một người bạn tin tưởng.';
const supportConcern = 'Có vẻ dạo này bạn đang rất mệt. Trò chuyện với người thân hoặc chuyên gia tâm lý có thể giúp.';

/// Help lines (verified 2026-11-29, findahelpline.com/organizations/ngay-mai): 115 first, always open.
const supportEmergency = 'Cấp cứu: 115 (24/7)';
const supportEmergencyTel = '115';
const supportHotline = 'Đường dây Ngày Mai: 096 306 1414';
const supportHotlineHours = 'Thứ Tư - Chủ nhật, 13:00 - 20:30';
const supportHotlineTel = '0963061414';
const notMedical = 'LiMa chỉ gợi ý để bạn tự chăm sóc, không thay thế tư vấn y tế hay tâm lý.';
