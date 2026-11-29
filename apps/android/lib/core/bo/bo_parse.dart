// "Bơ điền giúp", layer 2 offline: one Vietnamese sentence -> the fields of one MoMa form, with rules only.
// This is the app-side mirror of apps/api/src/modules/ai/fill.ts (same field names, same confidence scale), so a
// form fills the same way offline and online; the server adds the AI pass when these rules are unsure.
// Pure functions, no I/O. The result is always a PROPOSAL: the owner reviews and taps Lưu.

import '../quick_parse.dart' show foldVietnamese, parseAmountToken;

/// Field values below this confidence are highlighted with one-tap alternatives.
const boLowConfidence = 0.75;

/// Forms of MoMa the rules understand (the server knows these plus the LiMa forms).
enum BoForm {
  txExpense('tx_expense', tense: BoTense.past),
  txIncome('tx_income', tense: BoTense.past),
  transfer('transfer', tense: BoTense.past),
  debtCreate('debt_create', tense: BoTense.future),
  debtRepay('debt_repay', tense: BoTense.past),
  goal('goal', tense: BoTense.future),
  budget('budget', tense: BoTense.future),
  recurring('recurring', tense: BoTense.future),
  split('split', tense: BoTense.past),
  contact('contact', tense: BoTense.past),
  account('account', tense: BoTense.past),
  planEvent('plan_event', tense: BoTense.future);

  const BoForm(this.id, {required this.tense});
  final String id;
  final BoTense tense;

  /// Fields that must be present and sure before the rules answer alone (else the server may ask the AI).
  List<String> get required => switch (this) {
    BoForm.txExpense || BoForm.txIncome || BoForm.transfer => const ['amount'],
    BoForm.debtCreate => const ['direction', 'person', 'amount'],
    BoForm.debtRepay => const ['amount'],
    BoForm.goal => const ['name', 'target_amount'],
    BoForm.budget => const ['amount'],
    BoForm.recurring => const ['name', 'amount', 'frequency'],
    BoForm.split => const ['total'],
    BoForm.contact => const ['name'],
    BoForm.account => const ['name'],
    BoForm.planEvent => const ['title'],
  };

  /// Helpful fields worth asking the AI for when the rules leave them empty.
  List<String> get aiHelps => switch (this) {
    BoForm.txExpense || BoForm.txIncome || BoForm.budget => const [
      'category_id',
    ],
    _ => const [],
  };
}

/// How bare relative dates are read: transactions look back ("thứ 6" = last Friday), plans look ahead.
enum BoTense { past, future }

class BoAccountRef {
  const BoAccountRef(this.id, this.name, {this.kind});
  final String id;
  final String name;
  final String? kind;
  Map<String, Object> toJson() => {'id': id, 'name': name, 'kind': ?kind};
}

class BoCategoryRef {
  const BoCategoryRef(this.id, this.name, {this.type});
  final String id;
  final String name;
  final String? type;
  Map<String, Object> toJson() => {'id': id, 'name': name, 'type': ?type};
}

/// What the rules may match against (also sent to POST /ai/fill as fenced data). Never journal / vault content.
class BoContext {
  const BoContext({
    required this.today,
    this.accounts = const [],
    this.categories = const [],
    this.contacts = const [],
    this.merchants = const [],
    this.places = const [],
  });
  final DateTime today;
  final List<BoAccountRef> accounts;
  final List<BoCategoryRef> categories;
  final List<String> contacts;
  final List<String> merchants;
  final List<String> places;

  Map<String, Object> toJson() => {
    'today': _iso(today),
    if (accounts.isNotEmpty)
      'accounts': [for (final a in accounts.take(30)) a.toJson()],
    if (categories.isNotEmpty)
      'categories': [for (final c in categories.take(80)) c.toJson()],
    if (contacts.isNotEmpty)
      'contacts': [for (final c in contacts.take(50)) _cut(c, 60)],
    if (merchants.isNotEmpty)
      'merchants': [for (final m in merchants.take(30)) _cut(m, 60)],
    if (places.isNotEmpty) 'places': [for (final p in places.take(30)) _cut(p, 60)],
  };
}

String _cut(String s, int n) => s.length <= n ? s : s.substring(0, n);

/// Result of one fill: values by field name (int money, 'YYYY-MM-DD' dates, 'HH:MM' times, ids, text, lists).
class BoFill {
  const BoFill({
    this.fields = const {},
    this.confidence = const {},
    this.alternatives = const {},
    this.questions = const [],
    this.ai = false,
  });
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
        if (e.value is num) {
          confidence['${e.key}'] = (e.value as num).toDouble().clamp(0, 1);
        }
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

/// Whether the rules left something the server's AI pass could fix (same logic as needsAi in fill.ts).
bool boNeedsAi(BoForm form, BoFill r, BoContext ctx) {
  bool fixable(String f) {
    if (f.endsWith('account_id')) return ctx.accounts.isNotEmpty;
    if (f == 'category_id') return ctx.categories.isNotEmpty;
    return true;
  }

  for (final f in form.required) {
    if (fixable(f) && (!r.fields.containsKey(f) || r.conf(f) < boLowConfidence)) {
      return true;
    }
  }
  for (final f in form.aiHelps) {
    if (fixable(f) && !r.fields.containsKey(f)) return true;
  }
  return false;
}

// ---------------------------------------------------------------- dates
String _two(int n) => n.toString().padLeft(2, '0');
String _iso(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';
DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime _addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);
int _lastDay(int y, int m) => DateTime(y, m + 1, 0).day;
DateTime _addMonths(DateTime d, int n, {int? day}) {
  final first = DateTime(d.year, d.month + n, 1);
  return DateTime(
    first.year,
    first.month,
    (day ?? d.day).clamp(1, _lastDay(first.year, first.month)),
  );
}

DateTime _endOfMonth(DateTime d, [int plus = 0]) =>
    _addMonths(DateTime(d.year, d.month, 1), plus, day: 31);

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

class _Amount extends _Span {
  const _Amount(super.start, super.end, this.value, this.conf, {this.monthly = false, this.fee = false});
  final int value;
  final double conf;
  final bool monthly;
  final bool fee;
}

class _Date extends _Span {
  const _Date(super.start, super.end, this.date, this.conf, this.cue, [this.alts = const []]);
  final DateTime date;
  final double conf;
  final String cue;
  final List<DateTime> alts;
}

class _Time extends _Span {
  const _Time(super.start, super.end, this.time, this.conf, {this.endTime});
  final String time;
  final double conf;
  final String? endTime;
}

class _Person extends _Span {
  const _Person(super.start, super.end, this.name, this.conf, [this.alts = const []]);
  final String name;
  final double conf;
  final List<String> alts;
}

class _Acc extends _Span {
  const _Acc(super.start, super.end, this.id, this.conf);
  final String id;
  final double conf;
}

// ---------------------------------------------------------------- text helpers
String _fold(String s) => foldVietnamese(s);

String _escape(String s) => s.replaceAllMapped(RegExp(r'[.*+?^${}()|[\]\\]'), (m) => '\\${m[0]}');

final _shortForms = <(RegExp, String)>[
  (RegExp(r'\bck\b', caseSensitive: false), 'chuyển khoản'),
  (RegExp(r'\btm\b', caseSensitive: false), 'tiền mặt'),
  (RegExp(r'\bcf\b', caseSensitive: false), 'cà phê'),
  (RegExp(r'(?<![\p{L}\d])(dt|đt)(?![\p{L}\d])', caseSensitive: false, unicode: true), 'điện thoại'),
  (RegExp(r'(?<![\p{L}\d])(hd|hđ)(?![\p{L}\d])', caseSensitive: false, unicode: true), 'hóa đơn'),
  (RegExp(r'\bsn\b', caseSensitive: false), 'sinh nhật'),
  (RegExp(r'\bhnay\b', caseSensitive: false), 'hôm nay'),
  (RegExp(r'\bhqua\b', caseSensitive: false), 'hôm qua'),
  (RegExp(r'\bbm\b', caseSensitive: false), 'bánh mì'),
  (RegExp(r'\bts\b', caseSensitive: false), 'trà sữa'),
  (RegExp(r'\bcty\b', caseSensitive: false), 'công ty'),
  (RegExp(r'\btt\b', caseSensitive: false), 'thanh toán'),
  (RegExp(r'\bvs\b', caseSensitive: false), 'với'),
  (RegExp(r'\bcn\b', caseSensitive: false), 'chủ nhật'),
];

/// One line, built-in short forms expanded ("ck" -> "chuyển khoản", "t6" -> "thứ 6"), "a Nam" -> "anh Nam".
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

// ---------------------------------------------------------------- amounts
final _amountRe = RegExp(
  r'(\d+(?:[.,]\d+)*)\s*(nghìn|nghin|ngàn|ngan|triệu|trieu|tỷ|tỉ|ty|tr|k|m|củ|cu|lít|lit|xị|xi)?(\d{1,3})?(?:\s*(rưỡi|ruoi))?(?![\p{L}\d])',
  caseSensitive: false,
  unicode: true,
);

int? _amountOf(String num, String? unit, String? tail, String? half) {
  if (unit == null || unit.isEmpty) return parseAmountToken(num, null, null) ?? _bare(num);
  final u = _fold(unit);
  final mult = switch (u) {
    'cu' => 1000000,
    'lit' || 'xi' => 100000,
    'ti' => 1000000000,
    _ => null,
  };
  int? v;
  if (mult == null) {
    v = parseAmountToken(num, unit, tail);
  } else {
    final parts = num.split(RegExp(r'[.,]'));
    if (parts.length > 2) return null;
    final whole = int.tryParse(parts[0]);
    if (whole == null) return null;
    v = whole * mult;
    final frac = parts.length == 2 ? parts[1] : (tail ?? '');
    if (frac.isNotEmpty) {
      final f = int.tryParse(frac);
      var scale = 1;
      for (var i = 0; i < frac.length; i++) {
        scale *= 10;
      }
      if (f == null || (f * mult) % scale != 0) return null;
      v += (f * mult) ~/ scale;
    }
  }
  if (v == null) return null;
  if (half != null && half.isNotEmpty) {
    final m = switch (u) {
      'k' || 'nghin' || 'ngan' => 1000,
      'tr' || 'trieu' || 'm' || 'cu' => 1000000,
      'ty' || 'ti' => 1000000000,
      'lit' || 'xi' => 100000,
      _ => 0,
    };
    v += m ~/ 2;
  }
  return v > 0 ? v : null;
}

/// Bare digits under 1.000 ("trà sữa 45"): read as thousands, but unsure.
int? _bare(String num) => RegExp(r'^\d{1,3}$').hasMatch(num) ? int.parse(num) : null;

List<_Amount> _amounts(String s, String f, List<_Span> taken) {
  final out = <_Amount>[];
  for (final m in _amountRe.allMatches(s)) {
    final start = m.start;
    final end = start + m[0]!.trimRight().length;
    if (_over(taken, start, end)) continue;
    if (start > 0 && RegExp(r'\p{L}', unicode: true).hasMatch(s[start - 1])) continue;
    final unit = m[2];
    var value = _amountOf(m[1]!, unit, m[3], m[4]);
    if (value == null || value <= 0) continue;
    var conf = 0.95;
    if (unit == null || unit.isEmpty) {
      final after = f.substring(end, (end + 12).clamp(0, f.length));
      if (RegExp(r'^\s*(lan|nguoi|phut|p\b|gio|tieng|ly|coc|trang|buoi|ngay|tuan|thang|nam|km|cai|chiec|bat|dua|suat|phan|%)').hasMatch(after)) continue;
      if (RegExp(r'\b(thang|ngay|nam|thu|lan|so|phong|tang|lop|quan|tuan|ban|nha|hem|ngo|kiet)\s*$').hasMatch(f.substring((start - 8).clamp(0, f.length), start))) continue;
      if (value < 1000) {
        value *= 1000;
        conf = 0.5;
      } else {
        conf = 0.9;
      }
    }
    final before = f.substring((start - 14).clamp(0, f.length), start);
    final after = f.substring(end, (end + 10).clamp(0, f.length));
    out.add(
      _Amount(
        start,
        end,
        value,
        conf,
        monthly: RegExp(r'(moi|hang|1|mot) thang\s*$').hasMatch(before) ||
            RegExp(r'^\s*(/|mot |moi |1 )thang').hasMatch(after),
        fee: RegExp(r'phi\s*$').hasMatch(before),
      ),
    );
  }
  return out;
}

// ---------------------------------------------------------------- dates & times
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
  final unaccented = _fold(s) == s.toLowerCase();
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

const _slot = {'sang': '07:30', 'trua': '12:00', 'chieu': '15:00', 'toi': '19:00'};

List<_Time> _times(String f, List<_Span> taken) {
  final out = <_Time>[];
  const t = r'(\d{1,2})(?:\s*(?:gio\s*|h|g)(?![a-z])(\d{2}(?![/.-]\d))?|:(\d{2}))(?:\s+(ruoi|kem (\d{1,2})))?';
  for (final m in RegExp('\\b(?:tu )?$t\\s*(?:-|den|toi)\\s*$t').allMatches(f)) {
    if (_over(taken, m.start, m.end)) continue;
    final part = _partOfDay(f, m.start);
    final a = _clock(int.parse(m[1]!), m[2] ?? m[3], m[4], m[5], part);
    final b = _clock(int.parse(m[6]!), m[7] ?? m[8], m[9], m[10], part);
    if (a != null && b != null) out.add(_Time(m.start, m.end, a, 0.9, endTime: b));
  }
  for (final m in RegExp('\\b(?:luc )?$t(?!\\d)').allMatches(f)) {
    if (_over(taken, m.start, m.end) || _over(out, m.start, m.end)) continue;
    if (RegExp(r'^\s*(nua|truoc)').hasMatch(f.substring(m.end, (m.end + 6).clamp(0, f.length)))) continue;
    if (RegExp(r'nhac( toi| minh)? truoc\s*$').hasMatch(f.substring((m.start - 16).clamp(0, f.length), m.start))) continue;
    final c = _clock(int.parse(m[1]!), m[2] ?? m[3], m[4], m[5], _partOfDay(f, m.start));
    if (c != null) out.add(_Time(m.start, m.end, c, 0.9));
  }
  return out;
}

// ---------------------------------------------------------------- people
const _honorific = 'anh|chị|em|cô|chú|bác|ông|bà|bạn|thầy|dì|cậu|mợ|thím';
const _nameWord = r'\p{Lu}[\p{Ll}\p{M}]*';
const _name = '(?:(?:$_honorific)\\s+)?$_nameWord(?:\\s+$_nameWord){0,2}';
const _dateWords = {'mai', 'mot', 'nay', 'qua', 'kia'};
const _pronouns = {'toi', 'minh', 'tao', 'to', 'em', 'anh', 'chi', 'ban', 'no', 'ho', 'ai', 'nguoi', 'ong', 'ba', 'co', 'chu', 'bac', 'thay', 'me', 'bo', 'ca'};
const _notNameStart = {'cho', 'voi', 'cua', 'muon', 'vay', 'no', 'tra', 'gui', 'nho', 'cung', 'va', 'hom', 'nay', 'qua', 'sang', 'trua', 'chieu', 'toi', 'dem', 'an', 'mua', 'di', 'chuyen', 'dua', 'nhan', 'chia', 'hen', 'luc', 'ngay', 'thu', 'chu', 'tien', 'mai', 'mot'};

String _title(String w) => w.replaceAllMapped(RegExp(r'(^|\s)(\p{Ll})', unicode: true), (m) => '${m[1]}${m[2]!.toUpperCase()}');

(String, int) _trimName(String name, int start) {
  final words = name.split(' ');
  var st = start;
  while (words.length > 1 && _notNameStart.contains(_fold(words.first))) {
    st += words.removeAt(0).length + 1;
  }
  return (words.join(' '), st);
}

String _ci(String w) => '[${w[0]}${w[0].toUpperCase()}]${w.substring(1)}';

List<_Person> _people(String s, String f, List<String> contacts, List<_Span> taken) {
  final out = <_Person>[];
  void add(_Person p) {
    if (!_over(taken, p.start, p.end) && !_over(out, p.start, p.end)) out.add(p);
  }

  final unaccented = _fold(s) == s.toLowerCase();
  var rest = f;
  for (var i = 0; i < 4; i++) {
    _Person? best;
    final alts = <String>[];
    for (final c in contacts) {
      final fc = _fold(c);
      final words = fc.split(' ').where((w) => w.isNotEmpty).toList();
      for (final (needle, whole) in [(fc, true), (words.isEmpty ? '' : words.last, false)]) {
        if (needle.length < 2 || (!whole && words.length < 2)) continue;
        final m = RegExp('(?<![a-z0-9])${_escape(needle)}(?![a-z0-9])').firstMatch(rest);
        if (m == null) continue;
        final cap = RegExp(r'\p{Lu}', unicode: true).hasMatch(s[m.start]);
        final exact = s.substring(m.start, m.start + needle.length).toLowerCase() ==
            (whole ? c : c.split(' ').last).toLowerCase();
        if (!cap && !unaccented && !exact) continue;
        if (!cap && !unaccented && needle.length <= 3) continue;
        final conf = whole ? (cap || unaccented ? 0.95 : 0.8) : (cap ? 0.85 : 0.65);
        final len = needle.length;
        if (best == null || len > best.end - best.start) {
          best = _Person(m.start, m.start + len, c, conf);
        } else if (len == best.end - best.start && best.name != c) {
          alts.add(c);
        }
        break;
      }
    }
    if (best == null) break;
    add(alts.isEmpty ? best : _Person(best.start, best.end, best.name, 0.5, alts));
    rest = rest.replaceRange(best.start, best.end, ' ' * (best.end - best.start));
  }
  const verbs = 'mượn|muon|vay|nợ|no|trả|tra|gửi|gui|chuyển|chuyen|cho|đưa|dua';
  for (final m in RegExp('(?<![\\p{L}])($_name)(?=\\s+(?:$verbs)(?![\\p{L}]))', unicode: true).allMatches(s)) {
    final (n, st) = _trimName(m[1]!, m.start);
    final fn = _fold(n);
    if (_notNameStart.contains(fn) && !_dateWords.contains(fn)) continue;
    add(_Person(st, st + n.length, n, _dateWords.contains(fn) ? 0.5 : 0.85));
  }
  final kw = ['cho', 'với', 'voi', 'của', 'cua', 'mượn', 'muon', 'vay', 'nợ', 'no', 'trả', 'tra', 'gửi', 'gui', 'nhờ', 'nho', 'cùng', 'cung', 'và', 'va'].map(_ci).join('|');
  for (final m in RegExp('(?:(?<![\\p{L}])(?:$kw)|,)\\s+($_name)', unicode: true).allMatches(s)) {
    final raw = m[1]!;
    final (n, st) = _trimName(raw, m.end - raw.length);
    final fn = _fold(n);
    if (_notNameStart.contains(fn) && !_dateWords.contains(fn)) continue;
    add(_Person(st, st + n.length, n, _dateWords.contains(fn) ? 0.5 : 0.85));
  }
  for (final m in RegExp(r'(?:^|(?<=\bcho |\bvoi |\bmuon |\bvay |\btra |\bno ))([a-z]{2,10})(?=\s+(?:muon|vay|no|tra)\b)|(?<=\bcho )([a-z]{2,10})(?= (?:muon|vay)\b)').allMatches(f)) {
    final w = m[1] ?? m[2] ?? '';
    if (w.isEmpty || _pronouns.contains(w) || _dateWords.contains(w) || const {'muon', 'vay', 'no', 'tra', 'cho', 'tien'}.contains(w)) continue;
    final st = m.start;
    add(_Person(st, st + w.length, _title(s.substring(st, st + w.length)), 0.65));
  }
  out.sort((a, b) => a.start.compareTo(b.start));
  return out;
}

// ---------------------------------------------------------------- categories, accounts, merchants
const _expenseRules = <String, List<String>>{
  'Ăn uống': ['an ', 'an sang', 'an trua', 'an toi', 'trua', 'com ', 'pho', 'bun ', 'ca phe', 'cafe', 'tra sua', 'nhau', 'bia', 'do an', 'nha hang', 'banh mi', 'lau', 'nuoc ', 'highlands', 'starbucks', 'kfc', 'lotteria', 'an vat'],
  'Di chuyển': ['grab', 'xang', 'taxi', 'gui xe', 've xe', 'xe bus', 'be ', 'gojek', 'xanh sm', 'phi cau duong', 'do xang', 'sua xe', 'rua xe'],
  'Nhà ở': ['tien nha', 'thue nha', 'chung cu', 'sua nha', 'phi quan ly'],
  'Hóa đơn': ['tien dien', 'dien ', 'tien nuoc', 'internet', 'wifi', 'dien thoai', 'hoa don', 'cuoc ', 'gas', 'nap the'],
  'Mua sắm': ['mua ', 'quan ao', 'ao ', 'giay', 'shopee', 'lazada', 'tiki', 'tiktok shop', 'sieu thi', 'di cho', 'winmart', 'bach hoa'],
  'Giải trí': ['phim', 'netflix', 'spotify', 'game', 'karaoke', 'du lich', 've ', 'youtube'],
  'Sức khỏe': ['thuoc', 'kham', 'benh vien', 'gym', 'nha khoa', 'vitamin'],
  'Giáo dục': ['hoc phi', 'khoa hoc', 'sach', 'hoc '],
};
const _incomeRules = <String, List<String>>{
  'Lương': ['luong'],
  'Thưởng': ['thuong'],
  'Lãi': ['lai suat', 'tien lai', 'lai '],
};
const _incomeWords = ['luong', 'thuong', 'nhan tien', 'nhan duoc', 'thu nhap', 'lai suat', 'tien lai', 'ban duoc', 'duoc tra', 'hoan tien', 'tien ve'];

/// The sentence speaks of money coming in ("lương", "nhận tiền", "bán được"...).
bool boIsIncome(String text) {
  final f = ' ${_fold(text)} ';
  return _incomeWords.any((w) => f.contains(' $w'));
}

(String, double, List<String>)? _category(String f, BoContext ctx, String? kind) {
  final cats = ctx.categories.where((c) => kind == null || c.type == null || c.type == kind).toList();
  final padded = ' $f ';
  final named = cats.where((c) => _fold(c.name).length >= 3 && padded.contains(' ${_fold(c.name)} ')).toList()
    ..sort((a, b) => b.name.length.compareTo(a.name.length));
  if (named.isNotEmpty) return (named.first.id, 0.9, named.skip(1).take(3).map((c) => c.id).toList());
  final rules = kind == 'INCOME' ? _incomeRules : kind == 'EXPENSE' ? _expenseRules : {..._expenseRules, ..._incomeRules};
  final scored = <(String, int)>[];
  for (final e in rules.entries) {
    var len = 0;
    for (final w in e.value) {
      if (padded.contains(' $w') && w.trim().length > len) len = w.trim().length;
    }
    if (len == 0) continue;
    final c = cats.where((x) => _fold(x.name) == _fold(e.key)).firstOrNull;
    if (c != null && !scored.any((x) => x.$1 == c.id)) scored.add((c.id, len));
  }
  if (scored.isEmpty) return null;
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return (scored.first.$1, scored.length > 1 ? 0.6 : 0.8, scored.skip(1).take(3).map((x) => x.$1).toList());
}

/// Seeded category name the words belong to ("cà phê sáng" -> "Ăn uống"), longest keyword wins; null when unknown.
String? boCategoryNameFor(String text, {bool income = false}) {
  final padded = ' ${_fold(text)} ';
  String? best;
  var len = 0;
  for (final e in (income ? _incomeRules : _expenseRules).entries) {
    for (final w in e.value) {
      if (padded.contains(' $w') && w.trim().length > len) {
        len = w.trim().length;
        best = e.key;
      }
    }
  }
  return best;
}

const _bankAliases = <(String, String)>[
  (r'\bvcb\b', 'vietcombank'),
  (r'\btcb\b', 'techcombank'),
  (r'\b(vtb|ctg)\b', 'vietinbank'),
  (r'\bbidv\b', 'bidv'),
  (r'\bmb\b', 'mb'),
  (r'\bacb\b', 'acb'),
  (r'\btpb\b', 'tpbank'),
  (r'\bvpb\b', 'vpbank'),
  (r'\bmomo\b', 'momo'),
  (r'\bzalo ?pay\b', 'zalopay'),
  (r'\bshopee ?pay\b', 'shopeepay'),
];

List<_Acc> _accounts(String f, BoContext ctx, List<_Span> taken) {
  final out = <_Acc>[];
  void add(_Acc a) {
    if (!_over(taken, a.start, a.end) && !_over(out, a.start, a.end) && !out.any((o) => o.id == a.id)) out.add(a);
  }

  final sorted = [...ctx.accounts]..sort((a, b) => b.name.length.compareTo(a.name.length));
  for (final a in sorted) {
    final fa = _fold(a.name).replaceAll(RegExp(r'[^a-z0-9 ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (fa.length < 2) continue;
    final m = RegExp('(?<![a-z0-9])${_escape(fa)}(?![a-z0-9])').firstMatch(f);
    if (m != null) add(_Acc(m.start, m.end, a.id, 0.95));
  }
  for (final (re, bank) in _bankAliases) {
    final m = RegExp(re).firstMatch(f);
    if (m == null) continue;
    final acc = ctx.accounts.where((a) => _fold(a.name).replaceAll(' ', '').contains(bank)).toList();
    if (acc.length == 1) add(_Acc(m.start, m.end, acc.first.id, 0.9));
  }
  final cash = RegExp(r'\b(tien mat|cash)\b').firstMatch(f);
  if (cash != null) {
    final acc = ctx.accounts.where((a) => a.kind == 'CASH' || _fold(a.name).contains('tien mat')).toList();
    if (acc.isNotEmpty) add(_Acc(cash.start, cash.end, acc.first.id, acc.length == 1 ? 0.9 : 0.6));
  }
  out.sort((a, b) => a.start.compareTo(b.start));
  return out;
}

String? _merchant(String f, BoContext ctx) {
  String? best;
  for (final m in ctx.merchants) {
    final fm = _fold(m);
    if (fm.length < 3) continue;
    if (RegExp('(?<![a-z0-9])${_escape(fm)}(?![a-z0-9])').hasMatch(f) && (best == null || m.length > best.length)) best = m;
  }
  return best;
}

(String, _Span, double)? _place(String s, String f, BoContext ctx) {
  for (final p in ctx.places) {
    final fp = _fold(p);
    final i = fp.length < 3 ? -1 : f.indexOf(fp);
    if (i >= 0) return (p, _Span(i, i + fp.length), 0.9);
  }
  final m = RegExp(r'\b(o|tai)\s+(.+?)(?=\s+(?:(?:luc|vao|ngay|hom|mai|toi|sang|chieu|trua|thu|chu nhat|tu|den|nhac|het)\b|\d)|[,.;]|$)').firstMatch(f);
  if (m == null) return null;
  final start = m.end - m[2]!.length;
  final name = s.substring(start, m.end).trim();
  if (name.length < 2 || name.length > 60) return null;
  return (name, _Span(m.start, m.end), 0.75);
}

const _connectors = {'hen', 'luc', 'vao', 'bang', 'tu', 'sang', 'qua', 'het', 'truoc', 'den', 'toi', 'voi', 'cho', 'o', 'tai', 'va', 'la', 'nhe', 'di', 'ngay', 'khoang', 'tam', 'tong', 'gia', 'con', 'thi', 'de', 'dung', 'tra', 'muon', 'vay', 'no', 'lai'};

String _rest(String s, List<_Span> used, [List<String> drop = const []]) {
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    b.write(_over(used, i, i + 1) ? ' ' : s[i]);
  }
  var out = b.toString();
  for (final p in drop.where((w) => w.contains(' '))) {
    for (final m in RegExp('(?<![a-z0-9])${_escape(p)}(?![a-z0-9])').allMatches(_fold(out)).toList()) {
      out = out.replaceRange(m.start, m.end, ' ' * (m.end - m.start));
    }
  }
  final single = drop.where((w) => !w.contains(' ')).toSet();
  final kept = out.replaceAll(RegExp(r'[,;]+'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !single.contains(_fold(w))).toList();
  while (kept.isNotEmpty && _connectors.contains(_fold(kept.first))) {
    kept.removeAt(0);
  }
  while (kept.isNotEmpty && _connectors.contains(_fold(kept.last))) {
    kept.removeLast();
  }
  final t = kept.join(' ').trim();
  return t.isEmpty ? '' : '${t[0].toUpperCase()}${t.substring(1)}';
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

(String, _Span)? _phone(String s) {
  final m = RegExp(r'(?:\+84|0)(?:[\s.-]?\d){9,10}\b').firstMatch(s);
  if (m == null) return null;
  var p = m[0]!.replaceAll(RegExp(r'[\s.-]'), '');
  if (p.startsWith('+84')) p = '0${p.substring(3)}';
  return RegExp(r'^0\d{9,10}$').hasMatch(p) ? (p, _Span(m.start, m.end)) : null;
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

/// Fills one MoMa form from a sentence with rules only. Deterministic; never throws on odd input.
BoFill boFillRules(BoForm form, String text, BoContext ctx) {
  try {
    return _fill(form, text, ctx);
  } catch (_) {
    return const BoFill();
  }
}

BoFill _fill(BoForm form, String text, BoContext ctx) {
  final s = boExpand(text.length > 500 ? text.substring(0, 500) : text);
  final f = _fold(s);
  if (f.length != s.length) return const BoFill(); // astral characters: no index alignment, nothing guessed
  final today = _day(ctx.today);
  final b = _B();
  final used = <_Span>[];
  void take(_Span sp) => used.add(sp);

  final phone = form == BoForm.contact ? _phone(s) : null;
  if (phone != null) take(phone.$2);
  final freq = form == BoForm.recurring ? _frequency(f) : null;
  if (freq != null) take(freq.$2);
  final withPeople = form == BoForm.debtCreate || form == BoForm.debtRepay || form == BoForm.split || form == BoForm.contact;
  final people = withPeople ? _people(s, f, ctx.contacts, used) : const <_Person>[];
  final times = _times(f, [...used, ...people]);
  final dates = _dates(s, f, today, form.tense, [...used, ...people, ...times]);
  final amounts = _amounts(s, f, [...used, ...people, ...times, ...dates]);
  final accounts = _accounts(f, ctx, [...used, ...people, ...times, ...dates, ...amounts]);
  final income = boIsIncome(s);

  void setDate(String field, _Date? d) {
    if (d == null) return;
    b.set(field, _iso(d.date), d.conf, d.alts.map(_iso).toList());
    take(d);
  }

  void setTime(String field, _Time? t) {
    if (t == null) return;
    b.set(field, t.time, t.conf);
    take(t);
  }

  void mainAmount(String field, [bool Function(_Amount)? keep]) {
    final list = amounts.where(keep ?? (a) => !a.monthly && !a.fee).toList()
      ..sort((x, y) {
        final c = y.conf.compareTo(x.conf);
        return c != 0 ? c : x.start.compareTo(y.start);
      });
    if (list.isEmpty) return;
    final a = list.first;
    b.set(field, a.value, list.length > 1 ? (a.conf < 0.6 ? a.conf : 0.6) : a.conf, list.skip(1).map((x) => x.value).toList());
    take(a);
  }

  void setAccount(String field, _Acc? a) {
    if (a == null) return;
    b.set(field, a.id, a.conf);
    take(a);
  }

  void setCategory(String field, String? kind) {
    final c = _category(f, ctx, kind);
    if (c != null) b.set(field, c.$1, c.$2, c.$3);
  }

  String marked(_Person? p) => p == null
      ? f
      : '${f.substring(0, p.start)}@p${' ' * (p.end - p.start - 2).clamp(0, 99)}${f.substring(p.end)}';
  const h = '(?:(?:anh|chi|em|co|chu|bac|ong|ba|ban|thay|di|cau) )?';

  switch (form) {
    case BoForm.txExpense:
    case BoForm.txIncome:
      mainAmount('amount', (_) => true);
      setCategory('category_id', form == BoForm.txIncome ? 'INCOME' : 'EXPENSE');
      setAccount('account_id', accounts.firstOrNull);
      setDate('date', dates.firstOrNull);
      setTime('time', times.firstOrNull);
      b.set('merchant', _merchant(f, ctx), 0.85);
      b.set('note', _rest(s, used), 0.9);
    case BoForm.transfer:
      mainAmount('amount', (a) => !a.fee);
      final fee = amounts.where((a) => a.fee).firstOrNull;
      if (fee != null) {
        b.set('fee', fee.value, fee.conf);
        take(fee);
      }
      final to = accounts.where((a) => RegExp(r'\b(sang|qua|vao|den|toi|ra)\s*$').hasMatch(f.substring((a.start - 6).clamp(0, f.length), a.start))).firstOrNull;
      final from = accounts.where((a) => a != to).firstOrNull;
      setAccount('from_account_id', from);
      setAccount('to_account_id', to ?? accounts.where((a) => a != from).firstOrNull);
      setDate('date', dates.firstOrNull);
      setTime('time', times.firstOrNull);
      b.set('note', _rest(s, used), 0.9);
    case BoForm.debtCreate:
      final p = people.firstOrNull;
      if (p != null) {
        b.set('person', p.name, p.conf, p.alts);
        take(p);
      }
      final mk = marked(p);
      bool t(String re) => RegExp(re).hasMatch(mk);
      String? dir;
      var dconf = 0.9;
      if (t(r'@p\s*cho (toi |minh |em |tao |to )?(muon|vay)\b') || t('\\b(muon|vay|no|di vay|di muon) (cua )?$h@p') || t(r'\b(toi|minh|em|tao|to) (muon|vay|no)\b') || t(r'^(muon|vay|no)\b')) {
        dir = 'BORROWED';
      } else if (t('\\bcho $h@p\\s*(muon|vay)\\b') || t(r'@p\s*(muon|vay|no)\b') || t(r'\bcho (muon|vay)\b') || t('\\bcho $h@p')) {
        dir = 'LENT';
      }
      if (dir == null && p != null) {
        dir = 'LENT';
        dconf = 0.5;
      }
      if (dir != null) b.set('direction', dir, dconf, [dir == 'LENT' ? 'BORROWED' : 'LENT']);
      mainAmount('amount');
      for (final d in dates) {
        final due = RegExp(r'(hen|han|tra|den|toi|truoc)$').hasMatch(d.cue) || d.date.isAfter(today);
        if (due && !b.fields.containsKey('due_date')) {
          setDate('due_date', d);
        } else if (!due && !b.fields.containsKey('date')) {
          setDate('date', d);
        }
      }
      setAccount('account_id', accounts.firstOrNull);
      b.set('note', _rest(s, used, const ['hen', 'han', 'muon', 'vay', 'no', 'cho', 'tra']), 0.8);
    case BoForm.debtRepay:
      final p = people.firstOrNull;
      if (p != null) {
        b.set('person', p.name, p.conf, p.alts);
        take(p);
      }
      final mk = marked(p);
      if (RegExp(r'@p\s*(tra|gui|chuyen|hoan)\b').hasMatch(mk) || RegExp('\\bnhan (tien )?(cua |tu )?$h@p').hasMatch(mk)) {
        b.set('direction', 'IN', 0.9, const ['OUT']);
      } else if (RegExp('\\b(tra|gui|chuyen|hoan)( lai| no)? (cho )?$h@p').hasMatch(mk) || RegExp(r'\b(toi|minh|em) tra\b').hasMatch(mk)) {
        b.set('direction', 'OUT', 0.9, const ['IN']);
      }
      mainAmount('amount');
      setDate('date', dates.firstOrNull);
      setAccount('account_id', accounts.firstOrNull);
      b.set('note', _rest(s, used, const ['tra', 'lai', 'no', 'nhan', 'cho']), 0.8);
    case BoForm.goal:
      mainAmount('target_amount');
      final monthly = amounts.where((a) => a.monthly).firstOrNull;
      if (monthly != null) {
        b.set('monthly_amount', monthly.value, monthly.conf);
        take(monthly);
        final m = RegExp(r'(moi|hang|1|mot) thang\s*$').firstMatch(f.substring(0, monthly.start));
        if (m != null) take(_Span(m.start, monthly.start));
      }
      setDate('target_date', dates.where((d) => d.date.isAfter(today)).firstOrNull ?? dates.firstOrNull);
      if (dates.isEmpty) {
        final m = RegExp(r'\b(trong|sau|mat) (\d{1,2}) (thang|nam)\b').firstMatch(f);
        if (m != null) {
          b.set('target_date', _iso(_addMonths(today, int.parse(m[2]!) * (m[3] == 'nam' ? 12 : 1))), 0.8);
          take(_Span(m.start, m.end));
        }
      }
      b.set('name', _rest(s, used, const ['tiet kiem', 'de danh']), 0.8);
    case BoForm.budget:
      mainAmount('amount', (_) => true);
      setCategory('category_id', 'EXPENSE');
      final m = RegExp(r'\bthang (\d{1,2})(?:/(\d{4}))?\b').firstMatch(f);
      final mo = m == null ? null : int.parse(m[1]!);
      if (mo != null && mo >= 1 && mo <= 12) {
        final y = m![2] != null ? int.parse(m[2]!) : today.year + (mo < today.month ? 1 : 0);
        b.set('month', '$y-${_two(mo)}', 0.9);
      } else if (RegExp(r'\bthang (sau|toi)\b').hasMatch(f)) {
        b.set('month', _iso(_addMonths(today, 1)).substring(0, 7), 0.9);
      } else if (RegExp(r'\bthang nay\b').hasMatch(f)) {
        b.set('month', _iso(today).substring(0, 7), 0.9);
      }
    case BoForm.recurring:
      mainAmount('amount', (a) => !a.fee);
      final kind = income ? 'INCOME' : 'EXPENSE';
      b.set('kind', kind, income ? 0.85 : 0.7, [kind == 'INCOME' ? 'EXPENSE' : 'INCOME']);
      var fq = freq?.$1;
      final dom = RegExp(r'\bngay (\d{1,2})\b').firstMatch(f);
      final wd = _weekdays.where((w) => RegExp(w.$1).hasMatch(f)).firstOrNull;
      if (fq == null && dom != null) fq = 'MONTHLY';
      if (fq == null && wd != null) fq = 'WEEKLY';
      if (fq != null) b.set('frequency', fq, freq != null ? 0.95 : 0.7);
      if (dom != null && int.parse(dom[1]!) <= 31 && fq != 'WEEKLY') {
        b.set('day_of_month', int.parse(dom[1]!), 0.9);
        take(_Span(dom.start, dom.end));
      }
      if (wd != null && fq == 'WEEKLY') {
        b.set('weekday', wd.$2, 0.9);
        final m = RegExp(wd.$1).firstMatch(f);
        if (m != null) take(_Span(m.start, m.end));
      }
      if (fq == 'MONTHLY' && dom == null && RegExp(r'\bcuoi thang\b').hasMatch(f)) b.set('day_of_month', 31, 0.8);
      setDate('start_date', dates.where((d) => RegExp(r'(tu|bat dau)$').hasMatch(d.cue)).firstOrNull);
      for (final d in dates) {
        take(d);
      }
      setCategory('category_id', kind);
      setAccount('account_id', accounts.firstOrNull);
      b.set('name', _rest(s, used, const ['vao', 'luc']), 0.85);
    case BoForm.split:
      mainAmount('total');
      if (people.isNotEmpty) {
        b.set('people', [for (final p in people) p.name], people.map((p) => p.conf).reduce((a, c) => a < c ? a : c));
        people.forEach(take);
      }
      final n = RegExp(r'\b(chia|cho) (\d{1,2}) (nguoi|dua)\b').firstMatch(f);
      if (n != null) take(_Span(n.start, n.end));
      setDate('date', dates.firstOrNull);
      b.set('title', _rest(s, used, const ['chia', 'deu', 'voi', 'va', 'cung']), 0.8);
    case BoForm.contact:
      if (phone != null) b.set('phone', phone.$1, 0.95);
      final p = people.firstOrNull;
      final all = _rest(s, used);
      if (p != null) {
        b.set('name', p.name, p.conf);
        take(p);
        b.set('note', _rest(s, used), 0.7);
      } else if (all.isNotEmpty) {
        final words = all.split(' ');
        b.set('name', _title(words.take(3).join(' ')), 0.6);
        if (words.length > 3) b.set('note', words.skip(3).join(' '), 0.5);
      }
    case BoForm.account:
      final a = amounts.firstOrNull;
      if (a != null) {
        b.set('opening_balance', a.value, a.conf);
        take(a);
      } else if (RegExp(r'\b(khong|het tien|chua co tien)\b').hasMatch(f)) {
        b.set('opening_balance', 0, 0.7);
      }
      const kinds = <(String, String)>[
        (r'\b(the tin dung|credit|visa|mastercard)\b', 'CREDIT'),
        (r'\b(tiet kiem|gui gop|so tiet kiem)\b', 'SAVING'),
        (r'\b(momo|zalo ?pay|shopee ?pay|vnpay|vi dien tu|viettel money)\b', 'EWALLET'),
        (r'\b(tien mat|vi tien|cash)\b', 'CASH'),
        (r'\b(ngan hang|bank|the ghi no|atm|vcb|vietcombank|techcombank|tcb|bidv|vietinbank|acb|mb|tpbank|vpbank|agribank|sacombank)\b', 'BANK'),
      ];
      final k = kinds.where((x) => RegExp(x.$1).hasMatch(f)).firstOrNull;
      if (k != null) b.set('kind', k.$2, 0.85);
      b.set('name', _rest(s, used, const ['so du', 'dang co', 'hien co']).replaceFirst(RegExp(r'\s+(số dư|còn)$', caseSensitive: false), ''), 0.8);
    case BoForm.planEvent:
      mainAmount('budget');
      setDate('date', dates.firstOrNull);
      setTime('time', times.firstOrNull);
      if (times.isEmpty) {
        final part = _partOfDay(f, f.length);
        if (part != null) b.set('time', _slot[part], 0.6, _slot.values.where((x) => x != _slot[part]).toList());
      }
      final pl = _place(s, f, ctx);
      if (pl != null) {
        b.set('place', pl.$1, pl.$3);
        take(pl.$2);
      }
      b.set('title', _rest(s, used, const ['du chi', 'ngan sach', 'khoang', 'tam']), 0.85);
  }
  return b.done();
}

/// Reads a receipt / bill photo's text (OCR on the phone). Untrusted words: only amount, date and merchant are
/// taken, the text is never sent to the AI and never triggers anything. The owner still reviews and saves.
BoFill boFillFromReceipt(String ocr, BoContext ctx) {
  final lines = ocr.split(RegExp(r'[\r\n]+')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  if (lines.isEmpty) return const BoFill();
  final b = _B();
  int? total;
  int? biggest;
  for (final l in lines) {
    final fl = _fold(l);
    final nums = RegExp(r'(\d{1,3}(?:[.,]\d{3})+|\d{4,9})(?!\d)').allMatches(l).map((m) => int.tryParse(m[1]!.replaceAll(RegExp(r'[.,]'), ''))).whereType<int>().where((v) => v >= 1000 && v < 1000000000);
    if (nums.isEmpty) continue;
    final top = nums.reduce((a, c) => a > c ? a : c);
    if (biggest == null || top > biggest) biggest = top;
    if (RegExp(r'\b(tong cong|tong tien|thanh toan|total|tong|can tra|khach tra)\b').hasMatch(fl)) total = top;
  }
  final amount = total ?? biggest;
  if (amount != null) b.set('amount', amount, total != null ? 0.85 : 0.6);
  final d = RegExp(r'\b(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})\b').firstMatch(ocr);
  if (d != null) {
    var y = int.parse(d[3]!);
    if (y < 100) y += 2000;
    final x = _ymd(y, int.parse(d[2]!), int.parse(d[1]!));
    if (x != null && !x.isAfter(_addDays(ctx.today, 1))) b.set('date', _iso(x), 0.8);
  }
  final merchant = _merchant(_fold(ocr), ctx) ?? lines.firstWhere((l) => RegExp(r'\p{L}{3,}', unicode: true).hasMatch(l), orElse: () => '');
  if (merchant.isNotEmpty) b.set('merchant', _cut(merchant, 60), _merchant(_fold(ocr), ctx) != null ? 0.85 : 0.5);
  return b.done();
}
