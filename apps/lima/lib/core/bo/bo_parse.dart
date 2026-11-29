// "Bơ điền giúp", layer 2 offline: one Vietnamese sentence -> the fields of one LiMa form, with rules only.
// The LiMa side of apps/api/src/modules/ai/fill.ts (same form ids, field names and confidence scale), ported from
// MoMa's apps/android/lib/core/bo/bo_parse.dart: dates, times, durations, reminders, places, activity kinds, plus
// LiMa's own on-device short-note expansion (core/text_expand.dart) and lunar dates. Pure functions, no I/O, so they
// are also safe for end-to-end encrypted screens. The result is always a PROPOSAL: the owner reviews and taps Lưu.

import '../text_expand.dart';

/// Field values below this confidence are highlighted with one-tap alternatives.
const boLowConfidence = 0.75;

/// LiMa forms. [allowsAi]: may be sent to POST /ai/fill when the rules are unsure. Rules-only forms are private
/// (journal metadata, lunar days kept on the phone) and never leave the phone.
enum BoForm {
  event('event', tense: BoTense.future),
  task('task', tense: BoTense.future),
  habit('habit', tense: BoTense.future),
  placeRename('place_rename', tense: BoTense.past),
  journalMeta('journal_meta', tense: BoTense.past, allowsAi: false),
  lunar('lunar', tense: BoTense.future, allowsAi: false);

  const BoForm(this.id, {required this.tense, this.allowsAi = true});
  final String id;
  final BoTense tense;
  final bool allowsAi;

  /// Fields that must be present and sure before the rules answer alone (else the server may ask the AI).
  List<String> get required => switch (this) {
        BoForm.event || BoForm.task => const ['title'],
        BoForm.habit || BoForm.placeRename || BoForm.lunar => const ['name'],
        BoForm.journalMeta => const [],
      };
}

/// How bare relative dates are read: plans look ahead ("thứ 6" = next Friday), a journal looks back.
enum BoTense { past, future }

/// What the rules may match against (also sent to POST /ai/fill as fenced data). Names only: never journal text,
/// moments, vault items or any end-to-end encrypted content.
class BoContext {
  const BoContext({required this.today, this.contacts = const [], this.places = const []});
  final DateTime today;
  final List<String> contacts;
  final List<String> places;

  Map<String, Object> toJson() => {
        'today': boIso(today),
        if (contacts.isNotEmpty) 'contacts': [for (final c in contacts.take(50)) _cut(c, 60)],
        if (places.isNotEmpty) 'places': [for (final p in places.take(30)) _cut(p, 60)],
      };
}

String _cut(String s, int n) => s.length <= n ? s : s.substring(0, n);

/// Result of one fill: values by field name (int numbers, 'YYYY-MM-DD' dates, 'HH:MM' times, text, lists).
class BoFill {
  const BoFill({this.fields = const {}, this.confidence = const {}, this.alternatives = const {}, this.questions = const [], this.ai = false});
  final Map<String, Object> fields;
  final Map<String, double> confidence;
  final Map<String, List<Object>> alternatives;
  final List<String> questions;

  /// The server's AI pass took part.
  final bool ai;

  bool get isEmpty => fields.isEmpty;
  double conf(String f) => confidence[f] ?? 0;
  bool low(String f) => fields.containsKey(f) && conf(f) < boLowConfidence;

  T? get<T>(String f) {
    final v = fields[f];
    return v is T ? v : null;
  }

  static BoFill fromJson(Map<String, dynamic> j) {
    final fields = <String, Object>{};
    final f = j['fields'];
    if (f is Map) {
      for (final e in f.entries) {
        final v = e.value;
        if (v is int || v is String) {
          fields['${e.key}'] = v as Object;
        } else if (v is num) {
          fields['${e.key}'] = v.round();
        } else if (v is List) {
          fields['${e.key}'] = v.whereType<String>().toList();
        }
      }
    }
    final confidence = <String, double>{};
    final c = j['confidence'];
    if (c is Map) {
      for (final e in c.entries) {
        if (e.value is num) confidence['${e.key}'] = (e.value as num).toDouble().clamp(0, 1);
      }
    }
    final alternatives = <String, List<Object>>{};
    final a = j['alternatives'];
    if (a is Map) {
      for (final e in a.entries) {
        if (e.value is List) {
          alternatives['${e.key}'] = [
            for (final x in e.value as List)
              if (x is int || x is String) x as Object else if (x is num) x.round(),
          ];
        }
      }
    }
    final q = j['questions'];
    return BoFill(
      fields: fields,
      confidence: confidence,
      alternatives: alternatives,
      questions: q is List ? q.whereType<String>().take(2).toList() : const [],
      ai: j['ai'] == true,
    );
  }
}

/// Whether the rules left something the server's AI pass could fix (same logic as needsAi in fill.ts). Always false
/// for rules-only forms.
bool boNeedsAi(BoForm form, BoFill r) {
  if (!form.allowsAi) return false;
  for (final f in form.required) {
    if (!r.fields.containsKey(f) || r.conf(f) < boLowConfidence) return true;
  }
  return false;
}

// ---------------------------------------------------------------- text helpers
const _fromChars = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
const _toChars = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

/// Lower case without Vietnamese diacritics ("Họp nhóm" -> "hop nhom"); same length as the input for BMP text.
String boFold(String input) {
  final lower = input.toLowerCase();
  final b = StringBuffer();
  for (final r in lower.runes) {
    final ch = String.fromCharCode(r);
    final i = _fromChars.indexOf(ch);
    b.write(i >= 0 ? _toChars[i] : ch);
  }
  return b.toString();
}

String _escape(String s) => s.replaceAllMapped(RegExp(r'[.*+?^${}()|[\]\\]'), (m) => '\\${m[0]}');

final _shortForms = <(RegExp, String)>[
  (RegExp(r'\bcf\b', caseSensitive: false), 'cà phê'),
  (RegExp(r'(?<![\p{L}\d])(dt|đt)(?![\p{L}\d])', caseSensitive: false, unicode: true), 'điện thoại'),
  (RegExp(r'\bsn\b', caseSensitive: false), 'sinh nhật'),
  (RegExp(r'\bhnay\b', caseSensitive: false), 'hôm nay'),
  (RegExp(r'\bhqua\b', caseSensitive: false), 'hôm qua'),
  (RegExp(r'\bcty\b', caseSensitive: false), 'công ty'),
  (RegExp(r'\btt\b', caseSensitive: false), 'thanh toán'),
  (RegExp(r'\bvs\b', caseSensitive: false), 'với'),
  (RegExp(r'\bcn\b', caseSensitive: false), 'chủ nhật'),
];

/// One line, built-in short forms expanded ("tt" -> "thanh toán", "t6" -> "thứ 6"), "a Nam" -> "anh Nam".
String boExpand(String input) {
  var s = input.replaceAll(RegExp(r'[\u0000-\u001f\u007f]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  for (final (re, to) in _shortForms) {
    s = s.replaceAll(re, to);
  }
  s = s.replaceAllMapped(RegExp(r'\b[tT]([2-7])\b'), (m) => 'thứ ${m[1]}');
  s = s.replaceAllMapped(
    RegExp(r'(^|\s)([aAcCeE])\s+(?=\p{Lu})', unicode: true),
    (m) => '${m[1]}${const {'a': 'anh', 'c': 'chị', 'e': 'em'}[m[2]!.toLowerCase()]} ',
  );
  return s;
}

// ---------------------------------------------------------------- dates
String _two(int n) => n.toString().padLeft(2, '0');

/// 'YYYY-MM-DD' (local date).
String boIso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';
DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
int _lastDay(int y, int m) => DateTime(y, m + 1, 0).day;
DateTime _addMonths(DateTime d, int n, {int? day}) {
  final first = DateTime(d.year, d.month + n, 1);
  return DateTime(first.year, first.month, (day ?? d.day).clamp(1, _lastDay(first.year, first.month)));
}

DateTime _endOfMonth(DateTime d, [int plus = 0]) => _addMonths(DateTime(d.year, d.month, 1), plus, day: 31);

DateTime? _ymd(int y, int m, int d) {
  if (m < 1 || m > 12 || y < 1990 || y > 2100 || d < 1) return null;
  if (d > _lastDay(y, m)) return null;
  return DateTime(y, m, d);
}

DateTime _weekday(DateTime today, int wd, String? week, BoTense tense) {
  final t = today.weekday; // 1 = Monday ... 7 = Sunday
  if (week == 'next') return _addDays(today, 7 - t + wd);
  if (week == 'last') return _addDays(today, -t - 7 + wd);
  if (week == 'this') return _addDays(today, wd - t);
  if (tense == BoTense.future) return _addDays(today, (wd - t + 7) % 7);
  return _addDays(today, -((t - wd + 7) % 7));
}

// ---------------------------------------------------------------- spans
class _Span {
  const _Span(this.start, this.end);
  final int start;
  final int end;
  bool hits(int s, int e) => s < end && e > start;
}

bool _over(Iterable<_Span> spans, int s, int e) => spans.any((x) => x.hits(s, e));

class _Date extends _Span {
  const _Date(super.start, super.end, this.date, this.conf, this.cue, [this.alts = const []]);
  final DateTime date;
  final double conf;
  final String cue;
  final List<DateTime> alts;
}

class _Time extends _Span {
  const _Time(super.start, super.end, this.time, this.conf, {this.endTime, this.alts = const [], this.part});
  final String time;
  final double conf;
  final String? endTime;
  final List<String> alts;
  final String? part;
}

const _weekdays = <(String, int)>[
  (r'thu (2|hai)\b', 1),
  (r'thu (3|ba)\b', 2),
  (r'thu (4|tu)\b', 3),
  (r'thu (5|nam)\b', 4),
  (r'thu (6|sau)\b', 5),
  (r'thu (7|bay)\b', 6),
  (r'chu nhat\b', 7),
];

List<_Date> _dates(String s, String f, DateTime today, BoTense tense, List<_Span> taken) {
  final out = <_Date>[];
  final unaccented = boFold(s) == s.toLowerCase();
  void push(int st, int en, DateTime? d, double conf, [List<DateTime> alts = const []]) {
    if (d == null || _over(taken, st, en) || _over(out, st, en)) return;
    final words = f.substring((st - 12).clamp(0, f.length), st).trim().split(' ');
    final cue = words.length <= 2 ? words.join(' ') : words.sublist(words.length - 2).join(' ');
    out.add(_Date(st, en, d, conf, cue, alts));
  }

  void all(String re, void Function(RegExpMatch m) fn) {
    for (final m in RegExp(re).allMatches(f)) {
      fn(m);
    }
  }

  // 15/12, 15-12, 15/12/2026
  all(r'\b(\d{1,2})[/.-](\d{1,2})(?:[/.-](\d{2,4}))?\b', (m) {
    final dd = int.parse(m[1]!);
    final mm = int.parse(m[2]!);
    var yy = m[3] == null ? today.year : int.parse(m[3]!);
    if (yy < 100) yy += 2000;
    var d = _ymd(yy, mm, dd);
    if (d != null && m[3] == null) {
      if (tense == BoTense.future && d.isBefore(_addDays(today, -1))) d = _ymd(yy + 1, mm, dd);
      if (tense == BoTense.past && d != null && d.isAfter(_addDays(today, 1))) d = _ymd(yy - 1, mm, dd);
    }
    push(m.start, m.end, d, 0.95);
  });
  all(r'\b(?:ngay )?(\d{1,2}) thang (\d{1,2})(?: nam (\d{4}))?\b', (m) {
    push(m.start, m.end, _ymd(m[3] == null ? today.year : int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!)), 0.9);
  });
  for (final (re, wd) in _weekdays) {
    all('\\b$re( tuan (sau|toi|nay|truoc))?', (m) {
      final t = m[0]!;
      final w = RegExp(r'tuan (sau|toi)').hasMatch(t)
          ? 'next'
          : t.contains('tuan truoc')
              ? 'last'
              : t.contains('tuan nay')
                  ? 'this'
                  : null;
      push(m.start, m.end, _weekday(today, wd, w, tense), w == null ? 0.85 : 0.95);
    });
  }
  final firstNext = _addMonths(DateTime(today.year, today.month, 1), 1, day: 1);
  final rel = <(String, (DateTime?, double, List<DateTime>) Function(RegExpMatch))>[
    (r'\bcuoi thang (sau|toi)\b', (_) => (_endOfMonth(today, 1), 0.9, const [])),
    (r'\bcuoi thang( nay)?\b', (_) => (_endOfMonth(today), 0.9, const [])),
    (r'\bdau thang (sau|toi)\b', (_) => (firstNext, 0.8, [_addMonths(firstNext, 0, day: 5)])),
    (r'\bgiua thang (sau|toi)\b', (_) => (_addMonths(today, 1, day: 15), 0.8, const [])),
    (r'\bgiua thang( nay)?\b', (_) => (_addMonths(today, 0, day: 15), 0.8, const [])),
    (r'\bcuoi tuan (sau|toi)\b', (_) => (_weekday(today, 6, 'next', tense), 0.7, [_weekday(today, 7, 'next', tense)])),
    (r'\bcuoi tuan( nay)?\b', (_) => (_weekday(today, 6, 'this', tense), 0.7, [_weekday(today, 7, 'this', tense)])),
    (r'\b(\d{1,2}) (ngay|tuan|thang) (nua|sau|toi)\b', (m) {
      final n = int.parse(m[1]!);
      return (m[2] == 'ngay' ? _addDays(today, n) : m[2] == 'tuan' ? _addDays(today, 7 * n) : _addMonths(today, n), 0.9, const []);
    }),
    (r'\b(\d{1,2}) (ngay|tuan|thang) truoc\b', (m) {
      final n = int.parse(m[1]!);
      return (m[2] == 'ngay' ? _addDays(today, -n) : m[2] == 'tuan' ? _addDays(today, -7 * n) : _addMonths(today, -n), 0.9, const []);
    }),
    (r'\bsau (\d{1,2}) (ngay|tuan|thang)\b', (m) {
      final n = int.parse(m[1]!);
      return (m[2] == 'ngay' ? _addDays(today, n) : m[2] == 'tuan' ? _addDays(today, 7 * n) : _addMonths(today, n), 0.85, const []);
    }),
    (r'\b(thang sau|thang toi)\b', (_) => (_addMonths(today, 1), 0.6, [_endOfMonth(today, 1), firstNext])),
    (r'\btuan (sau|toi)\b', (_) => (_addDays(today, 7), 0.6, [_weekday(today, 1, 'next', tense), _weekday(today, 5, 'next', tense)])),
    (r'\b(hom kia|bua kia)\b', (_) => (_addDays(today, -2), 0.95, const [])),
    (r'\b(hom qua|bua qua|toi qua|sang qua|trua qua|chieu qua)\b', (_) => (_addDays(today, -1), 0.95, const [])),
    (r'\b(ngay mot|ngay kia)\b', (_) => (_addDays(today, 2), 0.95, const [])),
    (r'\bmot\b', (m) {
      final orig = s.substring(m.start, m.end).toLowerCase();
      final cue = RegExp(r'(hen|den|toi|tra)\s*$').hasMatch(f.substring(0, m.start));
      return orig == 'mốt' || (unaccented && cue) ? (_addDays(today, 2), 0.8, const <DateTime>[]) : (null, 0, const <DateTime>[]);
    }),
    (r'\b(ngay mai|sang mai|trua mai|chieu mai|toi mai)\b', (_) => (_addDays(today, 1), 0.95, const [])),
    (r'\bmai\b', (m) => m.start > 0 && s[m.start] == 'M' ? (null, 0, const <DateTime>[]) : (_addDays(today, 1), 0.9, const <DateTime>[])),
    (r'\b(hom nay|toi nay|sang nay|trua nay|chieu nay|bua nay|nay)\b', (_) => (today, 0.95, const [])),
    (r'\bngay (\d{1,2})\b(?! (ngay|tuan|thang) (nua|sau|toi|truoc))', (m) {
      final d = int.parse(m[1]!);
      var x = _ymd(today.year, today.month, d);
      if (x != null && tense == BoTense.future && x.isBefore(today)) x = _addMonths(DateTime(today.year, today.month, 1), 1, day: d);
      if (x != null && tense == BoTense.past && x.isAfter(today)) x = _addMonths(DateTime(today.year, today.month, 1), -1, day: d);
      return (x, 0.85, const []);
    }),
  ];
  for (final (re, fn) in rel) {
    all(re, (m) {
      final (d, conf, alts) = fn(m);
      push(m.start, m.end, d, conf, alts);
    });
  }
  out.sort((a, b) => a.start.compareTo(b.start));
  return out;
}

String? _partOfDay(String f, int near) {
  final w = f.substring((near - 12).clamp(0, f.length), (near + 18).clamp(0, f.length));
  if (RegExp(r'\b(toi|dem)\b').hasMatch(w)) return 'toi';
  if (RegExp(r'\bchieu\b').hasMatch(w)) return 'chieu';
  if (RegExp(r'\btrua\b').hasMatch(w)) return 'trua';
  if (RegExp(r'\bsang\b').hasMatch(w)) return 'sang';
  return null;
}

String? _clock(int h, String? mm, String? half, String? kem, String? part) {
  if (h > 24) return null;
  var hh = h;
  if ((part == 'chieu' || part == 'toi') && hh < 12) hh += 12;
  if (part == 'trua' && hh < 6) hh += 12;
  var mi = mm == null ? 0 : int.parse(mm);
  if (half == 'ruoi') mi = 30;
  if (kem != null) {
    hh -= 1;
    mi = 60 - int.parse(kem);
  }
  if (hh < 0 || hh > 23 || mi < 0 || mi > 59) return null;
  return '${_two(hh)}:${_two(mi)}';
}

/// "sáng", "trưa", "chiều", "tối" alone.
const boSlotTimes = {'sang': '07:30', 'trua': '12:00', 'chieu': '15:00', 'toi': '19:00'};

List<_Time> _times(String f, List<_Span> taken) {
  final out = <_Time>[];
  const t = r'(\d{1,2})(?:\s*(?:gio\s*|h|g)(?![a-z])(\d{2}(?![/.-]\d))?|:(\d{2}))(?:\s+(ruoi|kem (\d{1,2})))?';
  for (final m in RegExp('\\b(?:tu )?$t\\s*(?:-|den|toi)\\s*$t').allMatches(f)) {
    if (_over(taken, m.start, m.end)) continue;
    final part = _partOfDay(f, m.start);
    final a = _clock(int.parse(m[1]!), m[2] ?? m[3], m[4], m[5], part);
    final b = _clock(int.parse(m[6]!), m[7] ?? m[8], m[9], m[10], part);
    if (a != null && b != null) out.add(_Time(m.start, m.end, a, 0.9, endTime: b, part: part));
  }
  for (final m in RegExp('\\b(?:luc )?$t(?!\\d)').allMatches(f)) {
    if (_over(taken, m.start, m.end) || _over(out, m.start, m.end)) continue;
    if (RegExp(r'^\s*(nua|truoc)').hasMatch(f.substring(m.end, (m.end + 6).clamp(0, f.length)))) continue;
    if (RegExp(r'nhac( toi| minh)? truoc\s*$').hasMatch(f.substring((m.start - 16).clamp(0, f.length), m.start))) continue;
    final part = _partOfDay(f, m.start);
    final c = _clock(int.parse(m[1]!), m[2] ?? m[3], m[4], m[5], part);
    if (c != null) out.add(_Time(m.start, m.end, c, 0.9, part: part));
  }
  return out;
}

/// LiMa's convention (text_expand): a bare 1 to 6 o'clock with no part of the day is most likely the afternoon.
/// Bơ proposes the afternoon but marks it unsure, with the morning one tap away.
_Time? _afternoon(_Time? t) {
  if (t == null || t.part != null || t.endTime != null) return t;
  final h = int.parse(t.time.substring(0, 2));
  if (h < 1 || h > 6) return t;
  final pm = '${_two(h + 12)}${t.time.substring(2)}';
  return _Time(t.start, t.end, pm, 0.6, alts: [t.time], part: 'chieu');
}

// ---------------------------------------------------------------- kinds, places, reminders, frequency
/// Folded keywords -> LiMa activity kind (most specific first); same table as LIFE_KIND_RULES in fill.ts.
const _lifeKinds = <(String, String)>[
  (r'\b(di ngu|ngu trua|ngu)\b', 'SLEEP'),
  (r'\b(gym|chay bo|tap the duc|yoga|boi|da bong|cau long|tennis|dap xe|di bo)\b', 'SPORT'),
  (r'\b(sinh nhat|dam cuoi|di choi|gap|ca phe|cafe|nhau|ban be|hen ho)\b', 'SOCIAL'),
  (r'\b(hop|lam viec|di lam|bao cao|cong ty|sep|deadline|khach hang|phong van)\b', 'WORK'),
  (r'\b(hoc|lop|doc sach|tieng anh|thu vien|on thi|bai tap|khai giang)\b', 'STUDY'),
  (r'\b(an sang|an trua|an toi|an com|nau an|bua)\b', 'MEAL'),
  (r'\b(di cho|ve nha|grab|san bay|don con|dua con|bao duong)\b', 'COMMUTE'),
  (r'\b(nghi ngoi|thu gian|xem phim|massage|spa)\b', 'REST'),
];

/// Activity kind the words belong to ("họp nhóm" -> WORK); null when unknown.
String? boLifeKind(String text) {
  final f = boFold(text);
  for (final (re, k) in _lifeKinds) {
    if (RegExp(re).hasMatch(f)) return k;
  }
  return null;
}

(String, _Span, double)? _place(String s, String f, BoContext ctx) {
  for (final p in ctx.places) {
    final fp = boFold(p);
    final i = fp.length < 3 ? -1 : RegExp('(?<![a-z0-9])${_escape(fp)}(?![a-z0-9])').firstMatch(f)?.start ?? -1;
    if (i >= 0) return (p, _Span(i, i + fp.length), 0.9);
  }
  final m = RegExp(r'\b(o|tai)\s+(.+?)(?=\s+(?:(?:luc|vao|ngay|hom|mai|toi|sang|chieu|trua|thu|chu nhat|tu|den|nhac|het)\b|\d)|[,.;]|$)').firstMatch(f);
  if (m == null) return null;
  final start = m.end - m[2]!.length;
  final name = s.substring(start, m.end).trim();
  if (name.length < 2 || name.length > 60) return null;
  return (name, _Span(m.start, m.end), 0.75);
}

(int, _Span)? _remind(String f) {
  final m = RegExp(r'\bnhac( toi| minh)?( truoc)? (\d{1,3}) ?(phut|p|tieng|gio|h|ngay)\b').firstMatch(f);
  if (m == null) return null;
  final n = int.parse(m[3]!);
  final mult = m[4] == 'ngay' ? 1440 : (m[4] == 'tieng' || m[4] == 'gio' || m[4] == 'h' ? 60 : 1);
  return ((n * mult).clamp(0, 10080), _Span(m.start, m.end));
}

(String, _Span)? _frequency(String f) {
  const rules = <(String, String)>[
    (r'\b(hang ngay|moi ngay|ngay nao cung)\b', 'DAILY'),
    (r'\b(hang tuan|moi tuan|tuan nao cung)\b', 'WEEKLY'),
    (r'\b(hang thang|moi thang|thang nao cung)\b', 'MONTHLY'),
    (r'\b(hang nam|moi nam|nam nao cung)\b', 'YEARLY'),
  ];
  for (final (re, fq) in rules) {
    final m = RegExp(re).firstMatch(f);
    if (m != null) return (fq, _Span(m.start, m.end));
  }
  return null;
}

const _connectors = {'hen', 'luc', 'vao', 'bang', 'tu', 'sang', 'qua', 'het', 'truoc', 'den', 'toi', 'voi', 'cho', 'o', 'tai', 'va', 'la', 'nhe', 'di', 'ngay', 'khoang', 'tam', 'tong', 'gia', 'con', 'thi', 'de', 'dung', 'tra', 'muon', 'vay', 'no', 'lai'};

String _rest(String s, List<_Span> used, [List<String> drop = const []]) {
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    b.write(_over(used, i, i + 1) ? ' ' : s[i]);
  }
  var out = b.toString();
  for (final p in drop.where((w) => w.contains(' '))) {
    for (final m in RegExp('(?<![a-z0-9])${_escape(p)}(?![a-z0-9])').allMatches(boFold(out)).toList()) {
      out = out.replaceRange(m.start, m.end, ' ' * (m.end - m.start));
    }
  }
  final single = drop.where((w) => !w.contains(' ')).toSet();
  final kept = out.replaceAll(RegExp(r'[,;]+'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !single.contains(boFold(w))).toList();
  while (kept.isNotEmpty && _connectors.contains(boFold(kept.first))) {
    kept.removeAt(0);
  }
  while (kept.isNotEmpty && _connectors.contains(boFold(kept.last))) {
    kept.removeLast();
  }
  final t = kept.join(' ').trim();
  return t.isEmpty ? '' : '${t[0].toUpperCase()}${t.substring(1)}';
}

/// A title typed without accents ("cf vs nam q1") goes through LiMa's short-note expansion: accents back, the
/// person's and the place's spelling, the activity kind. Accented titles are kept exactly as typed.
ExpandedNote? _expanded(String title, String typed, BoContext ctx) {
  if (title.isEmpty || boFold(typed) != typed.toLowerCase()) return null;
  final x = expandShort(title, now: ctx.today, contacts: ctx.contacts, places: ctx.places);
  if (x.title.isEmpty) return null;
  // expandShort lower-cases; names the owner capitalised ("Lan") keep their capital.
  final caps = {for (final w in title.split(' ')) if (w.isNotEmpty && w[0] != w[0].toLowerCase()) boFold(w)};
  final words = [for (final w in x.title.split(' ')) caps.contains(boFold(w)) && w.isNotEmpty ? '${w[0].toUpperCase()}${w.substring(1)}' : w];
  return ExpandedNote(original: x.original, clean: x.clean, title: words.join(' '), kind: x.kind, time: x.time, place: x.place, person: x.person);
}

// ---------------------------------------------------------------- the engine
class _B {
  final fields = <String, Object>{};
  final conf = <String, double>{};
  final alts = <String, List<Object>>{};
  void set(String f, Object? v, double c, [List<Object> a = const []]) {
    if (v == null || (v is String && v.trim().isEmpty)) return;
    fields[f] = v;
    conf[f] = (c.clamp(0, 1) * 100).round() / 100;
    final ok = a.where((x) => x != v).take(4).toList();
    if (ok.isNotEmpty) alts[f] = ok;
  }

  BoFill done() => BoFill(fields: fields, confidence: conf, alternatives: alts);
}

/// Fills one LiMa form from a sentence with rules only. Deterministic; never throws on odd input.
BoFill boFillRules(BoForm form, String text, BoContext ctx) {
  try {
    return _fill(form, text, ctx);
  } catch (_) {
    return const BoFill();
  }
}

BoFill _fill(BoForm form, String text, BoContext ctx) {
  final s = boExpand(text.length > 500 ? text.substring(0, 500) : text);
  final f = boFold(s);
  if (f.length != s.length || s.isEmpty) return const BoFill(); // astral characters: no index alignment, nothing guessed
  final today = _day(ctx.today);
  final b = _B();
  final used = <_Span>[];
  void take(_Span sp) => used.add(sp);

  final remind = form == BoForm.event ? _remind(f) : null;
  if (remind != null) take(remind.$2);
  final freq = form == BoForm.habit ? _frequency(f) : null;
  if (freq != null) take(freq.$2);
  final times = form == BoForm.lunar ? const <_Time>[] : _times(f, used);
  final dates = form == BoForm.lunar ? const <_Date>[] : _dates(s, f, today, form.tense, [...used, ...times]);

  void setDate(String field, _Date? d) {
    if (d == null) return;
    b.set(field, boIso(d.date), d.conf, d.alts.map(boIso).toList());
    take(d);
  }

  void setTime(String field, _Time? t, [String? endField]) {
    if (t == null) return;
    b.set(field, t.time, t.conf, t.alts);
    if (endField != null && t.endTime != null) b.set(endField, t.endTime, t.conf);
    take(t);
  }

  void title(String field, List<String> drop, {bool kind = false}) {
    final raw = _rest(s, used, drop);
    final x = _expanded(raw, text, ctx);
    b.set(field, x?.title ?? raw, 0.85);
    if (kind) {
      final k = boLifeKind(s) ?? x?.kind;
      if (k != null) b.set('kind', k, 0.8);
    }
    if (x?.place != null && !b.fields.containsKey('place') && form == BoForm.event) b.set('place', x!.place, 0.8);
  }

  switch (form) {
    case BoForm.event:
      setDate('date', dates.firstOrNull);
      setTime('start_time', _afternoon(times.firstOrNull), 'end_time');
      if (times.isEmpty) {
        final part = _partOfDay(f, f.length);
        if (part != null) b.set('start_time', boSlotTimes[part], 0.6, boSlotTimes.values.where((x) => x != boSlotTimes[part]).toList());
      }
      if (remind != null) b.set('remind_minutes', remind.$1, 0.95);
      final pl = _place(s, f, ctx);
      if (pl != null) {
        b.set('place', pl.$1, pl.$3);
        take(pl.$2);
      }
      title('title', const [], kind: true);
    case BoForm.task:
      setDate('due_date', dates.firstOrNull);
      setTime('due_time', _afternoon(times.firstOrNull));
      final hi = RegExp(r'\b(gap|khan|quan trong|uu tien|asap)\b').firstMatch(f);
      final lo = RegExp(r'\b(khong gap|thong tha|khi ranh|luc nao cung duoc)\b').firstMatch(f);
      if (lo != null) {
        b.set('priority', 'low', 0.85);
        take(_Span(lo.start, lo.end));
      } else if (hi != null) {
        b.set('priority', 'high', 0.85);
        take(_Span(hi.start, hi.end));
      }
      final est = RegExp(r'\b(mat|can|khoang|tam)?\s*(\d{1,3}) ?(phut|p|tieng|gio)\b').firstMatch(f);
      if (est != null && !times.any((t) => t.start <= est.end && t.end >= est.start)) {
        final n = int.parse(est[2]!) * (est[3] == 'tieng' || est[3] == 'gio' ? 60 : 1);
        if (n >= 5 && n <= 600) {
          b.set('estimate_min', n, 0.85);
          take(_Span(est.start, est.end));
        }
      }
      title('title', const ['truoc', 'han']);
    case BoForm.habit:
      final per = RegExp(r'\b(\d) (lan|buoi)( ?/ ?| moi | 1 | mot )tuan\b').firstMatch(f);
      if (per != null) {
        b.set('frequency', 'WEEKLY', 0.9);
        b.set('times_per_week', int.parse(per[1]!).clamp(1, 7), 0.9);
        take(_Span(per.start, per.end));
      } else if (freq != null) {
        b.set('frequency', freq.$1 == 'WEEKLY' ? 'WEEKLY' : 'DAILY', 0.9);
      } else {
        b.set('frequency', 'DAILY', 0.6, const ['WEEKLY']);
      }
      final tg = RegExp(r'\b(\d{1,5}) ?(ly|coc|phut|trang|buoc|km|lan|bai|tu|cau|gio)\b').firstMatch(f);
      if (tg != null && !_over(used, tg.start, tg.end) && !times.any((t) => t.hits(tg.start, tg.end))) {
        b.set('target', int.parse(tg[1]!), 0.85);
        b.set('unit', s.substring(tg.start + tg[1]!.length, tg.end).trim(), 0.85);
        take(_Span(tg.start, tg.end));
      }
      final t = times.where((x) => RegExp(r'nhac|luc|vao').hasMatch(f.substring((x.start - 8).clamp(0, f.length), x.start))).firstOrNull ?? times.firstOrNull;
      setTime('remind_time', t);
      for (final d in dates) {
        take(d); // "sáng mai", "thứ 2": not part of the name
      }
      final every = RegExp(r'\b(moi|hang|buoi) (sang|trua|chieu|toi|dem)\b').firstMatch(f);
      if (every != null) {
        take(_Span(every.start, every.end));
        if (t == null) {
          final slot = boSlotTimes[every[2] == 'dem' ? 'toi' : every[2]]!;
          b.set('remind_time', slot, 0.6, boSlotTimes.values.where((x) => x != slot).toList());
        }
      }
      title('name', const ['nhac', 'toi', 'minh'], kind: true);
    case BoForm.journalMeta:
      setDate('date', dates.firstOrNull);
      const moods = <(String, int)>[
        (r'\b(rat vui|tuyet voi|hanh phuc|qua vui)\b', 5),
        (r'\b(rat buon|te qua|kiet suc|that vong|qua te)\b', 1),
        (r'\b(vui|on|tot|thoai mai|binh yen)\b', 4),
        (r'\b(buon|met|chan|cang thang|lo lang|stress)\b', 2),
        (r'\b(binh thuong|tam on|thuong thoi)\b', 3),
      ];
      final md = moods.where((m) => RegExp(m.$1).hasMatch(f)).firstOrNull;
      if (md != null) b.set('mood', md.$2, 0.8);
      final tags = {for (final m in RegExp(r'#([\p{L}\d_]{1,24})', unicode: true).allMatches(s)) m[1]!};
      if (tags.isNotEmpty) b.set('tags', tags.take(8).toList(), 0.95);
      final pl = _place(s, f, ctx);
      if (pl != null) b.set('place', pl.$1, pl.$3);
    case BoForm.placeRename:
      const kinds = <(String, String)>[
        (r'\b(nha minh|nha toi|nha|home)\b', 'home'),
        (r'\b(cong ty|van phong|cho lam|office)\b', 'work'),
        (r'\b(truong|lop hoc|dai hoc)\b', 'school'),
        (r'\b(ca phe|cafe|coffee|tra sua)\b', 'cafe'),
        (r'\b(quan an|nha hang|quan com|quan pho|quan bun|an uong)\b', 'food'),
        (r'\b(sieu thi|cho|cua hang|shop|tiem)\b', 'shop'),
        (r'\b(gym|phong tap|ho boi|san bong|yoga)\b', 'gym'),
      ];
      final k = kinds.where((x) => RegExp(x.$1).hasMatch(f)).firstOrNull;
      b.set('kind', k?.$2 ?? 'other', k != null ? 0.85 : 0.5);
      b.set(
        'name',
        _rest(s, used, const ['day la', 'cho nay la', 'doi ten thanh', 'dat ten la', 'dat ten', 'doi ten'])
            .replaceFirst(RegExp(r'^(Đây là|Đặt tên|Đổi tên( thành)?)\s+', caseSensitive: false), ''),
        0.85,
      );
    case BoForm.lunar:
      _lunar(s, f, b, used);
  }
  return b.done();
}

/// "giỗ ông nội 15/7 âm", "rằm tháng 7", "mùng 1 tết", "sinh nhật mẹ ngày 3 tháng 8 âm lịch".
void _lunar(String s, String f, _B b, List<_Span> used) {
  int? day, month;
  var conf = 0.9;
  RegExpMatch? m;
  if ((m = RegExp(r'\b(\d{1,2})\s*[/.-]\s*(\d{1,2})\b').firstMatch(f)) != null) {
    day = int.parse(m![1]!);
    month = int.parse(m[2]!);
    conf = RegExp(r'\bam( lich)?\b').hasMatch(f) ? 0.9 : 0.7;
  } else if ((m = RegExp(r'\b(?:ngay |mung |mong )?(\d{1,2}) thang (\d{1,2})\b').firstMatch(f)) != null) {
    day = int.parse(m![1]!);
    month = int.parse(m[2]!);
  } else if ((m = RegExp(r'\b(ram|mung (\d{1,2})|mong (\d{1,2}))( thang (\d{1,2}|gieng|chap))?\b').firstMatch(f)) != null) {
    day = m![1] == 'ram' ? 15 : int.parse(m[2] ?? m[3]!);
    final mo = m[5];
    month = mo == null ? null : (mo == 'gieng' ? 1 : (mo == 'chap' ? 12 : int.parse(mo)));
  } else if ((m = RegExp(r'\b(mung (\d{1,2}) )?tet\b').firstMatch(f)) != null) {
    day = m![2] == null ? 1 : int.parse(m[2]!);
    month = 1;
  }
  if (m != null) used.add(_Span(m.start, m.end));
  if (day != null && day >= 1 && day <= 30) b.set('lunar_day', day, conf);
  if (month != null && month >= 1 && month <= 12) b.set('lunar_month', month, conf);
  b.set('name', _rest(s, used, const ['am lich', 'am', 'ngay', 'thang', 'vao']), 0.85);
}
