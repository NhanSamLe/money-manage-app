/// Integer VND only. Wire format is a decimal string; never use double for money.
int parseVnd(String wire) => int.parse(wire);

/// The one VND formatter of the app (owner's UI rule): "1.020.000 ₫", "-65.000 ₫". Never "20k", "1,5tr" or "đ";
/// a tight spot wraps or uses a smaller font instead. Doubles (estimates, projections) are rounded to whole đồng.
String formatVnd(num value) {
  final v = value is int ? value : (value.isFinite ? value.round() : 0);
  final neg = v < 0;
  final digits = (neg ? -v : v).toString();
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write('.');
    buf.write(digits[i]);
  }
  return '${neg ? '-' : ''}$buf ₫';
}

/// Parses user input such as "1.250.000" into an int, or null if empty/invalid.
int? parseVndInput(String text) {
  final digits = text.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty || digits.length > 16) return null;
  return int.parse(digits);
}
