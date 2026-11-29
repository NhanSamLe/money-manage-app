import 'dart:math' as math;

/// Vietnamese lunar calendar (Âm lịch), computed on device at UTC+7.
/// Hồ Ngọc Đức's astronomical algorithm (after Meeus); mirrored on the server in
/// apps/api/src/modules/integrations/lunar.ts. Both are tested against official Tết dates.
class LunarDate {
  const LunarDate(this.day, this.month, this.year, {this.leap = false});
  final int day;
  final int month;
  final int year;
  final bool leap;

  @override
  bool operator ==(Object other) =>
      other is LunarDate && other.day == day && other.month == month && other.year == year && other.leap == leap;

  @override
  int get hashCode => Object.hash(day, month, year, leap);

  @override
  String toString() => '$day/$month${leap ? ' nhuận' : ''}/$year';
}

class Lunar {
  Lunar._();

  static const _tz = 7.0;

  static int _jdFromDate(int dd, int mm, int yy) {
    final a = (14 - mm) ~/ 12;
    final y = yy + 4800 - a;
    final m = mm + 12 * a - 3;
    var jd = dd + (153 * m + 2) ~/ 5 + 365 * y + y ~/ 4 - y ~/ 100 + y ~/ 400 - 32045;
    if (jd < 2299161) jd = dd + (153 * m + 2) ~/ 5 + 365 * y + y ~/ 4 - 32083;
    return jd;
  }

  static DateTime _jdToDate(int jd) {
    int b, c;
    if (jd > 2299160) {
      final a = jd + 32044;
      b = (4 * a + 3) ~/ 146097;
      c = a - (b * 146097) ~/ 4;
    } else {
      b = 0;
      c = jd + 32082;
    }
    final d = (4 * c + 3) ~/ 1461;
    final e = c - (1461 * d) ~/ 4;
    final m = (5 * e + 2) ~/ 153;
    final day = e - (153 * m + 2) ~/ 5 + 1;
    final month = m + 3 - 12 * (m ~/ 10);
    final year = b * 100 + d - 4800 + m ~/ 10;
    return DateTime(year, month, day);
  }

  static double _newMoon(int k) {
    final t = k / 1236.85;
    final t2 = t * t;
    final t3 = t2 * t;
    const dr = math.pi / 180;
    var jd1 = 2415020.75933 + 29.53058868 * k + 0.0001178 * t2 - 0.000000155 * t3;
    jd1 += 0.00033 * math.sin((166.56 + 132.87 * t - 0.009173 * t2) * dr);
    final m = 359.2242 + 29.10535608 * k - 0.0000333 * t2 - 0.00000347 * t3;
    final mpr = 306.0253 + 385.81691806 * k + 0.0107306 * t2 + 0.00001236 * t3;
    final f = 21.2964 + 390.67050646 * k - 0.0016528 * t2 - 0.00000239 * t3;
    var c1 = (0.1734 - 0.000393 * t) * math.sin(m * dr) + 0.0021 * math.sin(2 * dr * m);
    c1 = c1 - 0.4068 * math.sin(mpr * dr) + 0.0161 * math.sin(dr * 2 * mpr);
    c1 = c1 - 0.0004 * math.sin(dr * 3 * mpr);
    c1 = c1 + 0.0104 * math.sin(dr * 2 * f) - 0.0051 * math.sin(dr * (m + mpr));
    c1 = c1 - 0.0074 * math.sin(dr * (m - mpr)) + 0.0004 * math.sin(dr * (2 * f + m));
    c1 = c1 - 0.0004 * math.sin(dr * (2 * f - m)) - 0.0006 * math.sin(dr * (2 * f + mpr));
    c1 = c1 + 0.001 * math.sin(dr * (2 * f - mpr)) + 0.0005 * math.sin(dr * (2 * mpr + m));
    final deltat = t < -11
        ? 0.001 + 0.000839 * t + 0.0002261 * t2 - 0.00000845 * t3 - 0.000000081 * t * t3
        : -0.000278 + 0.000265 * t + 0.000262 * t2;
    return jd1 + c1 - deltat;
  }

  static double _sunLongitude(double jdn) {
    final t = (jdn - 2451545.0) / 36525;
    final t2 = t * t;
    const dr = math.pi / 180;
    final m = 357.5291 + 35999.0503 * t - 0.0001559 * t2 - 0.00000048 * t * t2;
    final l0 = 280.46645 + 36000.76983 * t + 0.0003032 * t2;
    var dl = (1.9146 - 0.004817 * t - 0.000014 * t2) * math.sin(dr * m);
    dl = dl + (0.019993 - 0.000101 * t) * math.sin(dr * 2 * m) + 0.00029 * math.sin(dr * 3 * m);
    var l = (l0 + dl) * dr;
    l = l - math.pi * 2 * (l / (math.pi * 2)).floor();
    return l;
  }

  static int _newMoonDay(int k) => (_newMoon(k) + 0.5 + _tz / 24).floor();
  static int _sector(int jdn) => (_sunLongitude(jdn - 0.5 - _tz / 24) / math.pi * 6).floor();

  static int _month11(int yy) {
    final off = _jdFromDate(31, 12, yy) - 2415021;
    final k = (off / 29.530588853).floor();
    var nm = _newMoonDay(k);
    if (_sector(nm) >= 9) nm = _newMoonDay(k - 1);
    return nm;
  }

  static int _leapOffset(int a11) {
    final k = ((a11 - 2415021.076998695) / 29.530588853 + 0.5).floor();
    int last;
    var i = 1;
    var arc = _sector(_newMoonDay(k + i));
    do {
      last = arc;
      i++;
      arc = _sector(_newMoonDay(k + i));
    } while (arc != last && i < 14);
    return i - 1;
  }

  static LunarDate fromSolar(DateTime d) {
    final dayNumber = _jdFromDate(d.day, d.month, d.year);
    final k = ((dayNumber - 2415021.076998695) / 29.530588853).floor();
    var monthStart = _newMoonDay(k + 1);
    if (monthStart > dayNumber) monthStart = _newMoonDay(k);
    var a11 = _month11(d.year);
    var b11 = a11;
    int lunarYear;
    if (a11 >= monthStart) {
      lunarYear = d.year;
      a11 = _month11(d.year - 1);
    } else {
      lunarYear = d.year + 1;
      b11 = _month11(d.year + 1);
    }
    final lunarDay = dayNumber - monthStart + 1;
    final diff = (monthStart - a11) ~/ 29;
    var leap = false;
    var lunarMonth = diff + 11;
    if (b11 - a11 > 365) {
      final leapDiff = _leapOffset(a11);
      if (diff >= leapDiff) {
        lunarMonth = diff + 10;
        if (diff == leapDiff) leap = true;
      }
    }
    if (lunarMonth > 12) lunarMonth -= 12;
    if (lunarMonth >= 11 && diff < 4) lunarYear -= 1;
    return LunarDate(lunarDay, lunarMonth, lunarYear, leap: leap);
  }

  /// Solar date of a lunar date, or null when it does not exist (e.g. a leap month that year does not have).
  static DateTime? toSolar(int day, int month, int year, {bool leap = false}) {
    int a11, b11;
    if (month < 11) {
      a11 = _month11(year - 1);
      b11 = _month11(year);
    } else {
      a11 = _month11(year);
      b11 = _month11(year + 1);
    }
    final k = (0.5 + (a11 - 2415021.076998695) / 29.530588853).floor();
    var off = month - 11;
    if (off < 0) off += 12;
    if (b11 - a11 > 365) {
      final leapOff = _leapOffset(a11);
      var leapMonth = leapOff - 2;
      if (leapMonth < 0) leapMonth += 12;
      if (leap && month != leapMonth) return null;
      if (leap || off >= leapOff) off += 1;
    } else if (leap) {
      return null;
    }
    return _jdToDate(_newMoonDay(k + off) + day - 1);
  }
}

enum HolidayKind { public, tradition, monthly, personal }

class Holiday {
  const Holiday(this.date, this.name, this.kind, {this.dayOff = false});
  final DateTime date;
  final String name;
  final HolidayKind kind;
  final bool dayOff;
}

/// A yearly reminder in lunar dates (giỗ, sinh nhật âm lịch).
class LunarAnniversary {
  const LunarAnniversary({required this.name, required this.day, required this.month});
  final String name;
  final int day;
  final int month;
}

class VnHolidays {
  VnHolidays._();

  /// Holidays, rằm / mùng 1 and personal lunar anniversaries in [from, to] (inclusive, at most ~2 years).
  static List<Holiday> between(DateTime from, DateTime to, {List<LunarAnniversary> personal = const []}) {
    final a = DateTime(from.year, from.month, from.day);
    final b = DateTime(to.year, to.month, to.day);
    if (b.isBefore(a) || b.difference(a).inDays > 800) return const [];
    final out = <Holiday>[];
    void add(Holiday h) {
      if (!h.date.isBefore(a) && !h.date.isAfter(b)) out.add(h);
    }

    for (var y = a.year - 1; y <= b.year + 1; y++) {
      add(Holiday(DateTime(y, 1, 1), 'Tết Dương lịch', HolidayKind.public, dayOff: true));
      add(Holiday(DateTime(y, 4, 30), 'Ngày Giải phóng miền Nam', HolidayKind.public, dayOff: true));
      add(Holiday(DateTime(y, 5, 1), 'Ngày Quốc tế Lao động', HolidayKind.public, dayOff: true));
      add(Holiday(DateTime(y, 9, 2), 'Quốc khánh', HolidayKind.public, dayOff: true));
      final tet = Lunar.toSolar(1, 1, y);
      if (tet != null) {
        add(Holiday(tet.subtract(const Duration(days: 1)), 'Giao thừa', HolidayKind.tradition, dayOff: true));
        for (var i = 0; i < 3; i++) {
          add(Holiday(tet.add(Duration(days: i)), 'Mùng ${i + 1} Tết', HolidayKind.tradition, dayOff: true));
        }
      }
      const fixed = [
        (10, 3, 'Giỗ Tổ Hùng Vương', true),
        (15, 1, 'Rằm tháng Giêng', false),
        (15, 7, 'Rằm tháng Bảy (Vu Lan)', false),
        (15, 8, 'Tết Trung thu', false),
        (23, 12, 'Ông Công ông Táo', false),
        (5, 5, 'Tết Đoan ngọ', false),
      ];
      for (final (d, m, name, off) in fixed) {
        final s = Lunar.toSolar(d, m, y);
        if (s != null) add(Holiday(s, name, off ? HolidayKind.public : HolidayKind.tradition, dayOff: off));
      }
      for (final p in personal) {
        final s = Lunar.toSolar(p.day, p.month, y);
        if (s != null) add(Holiday(s, p.name, HolidayKind.personal));
      }
    }
    final named = out.map((h) => h.date).toSet();
    for (var d = a; !d.isAfter(b); d = DateTime(d.year, d.month, d.day + 1)) {
      final l = Lunar.fromSolar(d);
      if ((l.day != 1 && l.day != 15) || named.contains(d)) continue;
      out.add(Holiday(d, l.day == 1 ? 'Mùng 1 tháng ${l.month}${l.leap ? ' nhuận' : ''}' : 'Rằm tháng ${l.month}${l.leap ? ' nhuận' : ''}',
          HolidayKind.monthly));
    }
    out.sort((x, y) => x.date.compareTo(y.date));
    return out;
  }
}
