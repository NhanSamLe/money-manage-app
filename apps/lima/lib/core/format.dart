/// Exact display formats (owner's UI rules): 24-hour 07:30, dd/MM/yyyy or "Thứ Hai, 30/11", money "1.020.000 ₫",
/// percent "12,5%", durations "1 giờ 30 phút". Separators are " - " (never the middle dot).
class Fmt {
  Fmt._();

  static String _two(int v) => v.toString().padLeft(2, '0');

  static const weekdays = ['Thứ Hai', 'Thứ Ba', 'Thứ Tư', 'Thứ Năm', 'Thứ Sáu', 'Thứ Bảy', 'Chủ nhật'];
  static const weekdaysShort = ['T2', 'T3', 'T4', 'T5', 'T6', 'T7', 'CN'];

  /// 07:30 (local time of the instant).
  static String time(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

  /// 07:30 - 11:30
  static String range(DateTime a, DateTime? b) => b == null ? time(a) : '${time(a)} - ${time(b)}';

  /// 30/11/2026
  static String date(DateTime d) => '${_two(d.day)}/${_two(d.month)}/${d.year}';

  /// Thứ Hai, 30/11
  static String dayLabel(DateTime d) => '${weekdays[d.weekday - 1]}, ${_two(d.day)}/${_two(d.month)}';

  /// Thứ Hai, 30 tháng 11
  static String dayLong(DateTime d) => '${weekdays[d.weekday - 1]}, ${d.day} tháng ${d.month}';

  /// 2026-11-30 (API date).
  static String iso(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

  static DateTime parseIsoDate(String s) => DateTime(int.parse(s.substring(0, 4)), int.parse(s.substring(5, 7)), int.parse(s.substring(8, 10)));

  /// 1.020.000 ₫ (also accepts the API's numeric strings).
  static String money(Object amount) {
    final n = amount is num ? amount.round() : int.tryParse('$amount'.split('.').first) ?? 0;
    final neg = n < 0;
    final digits = n.abs().toString();
    final b = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) b.write('.');
      b.write(digits[i]);
    }
    return '${neg ? '-' : ''}$b ₫';
  }

  /// 12,5% (one decimal only when needed).
  static String percent(num v) {
    final r = (v * 10).round() / 10;
    final s = r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(1);
    return '${s.replaceAll('.', ',')}%';
  }

  /// 1 giờ 30 phút / 45 phút / 2 giờ
  static String duration(int minutes) {
    final m = minutes.abs();
    final h = m ~/ 60;
    final r = m % 60;
    if (h == 0) return '$r phút';
    if (r == 0) return '$h giờ';
    return '$h giờ $r phút';
  }

  /// "6/8"
  static String ratio(int a, int b) => '$a/$b';
}
