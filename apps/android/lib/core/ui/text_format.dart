// Owner's UI text rules: never join facts with "·"; one fact per line, " - " only where a single line is required;
// Vietnamese decimals use a comma ("12,5%"). Money always goes through formatVnd (core/money/money.dart).

/// One fact per line: ['Đang offline', null, 'Cập nhật 07:30'] -> "Đang offline\nCập nhật 07:30". Empty parts drop.
String facts(Iterable<String?> parts) => _clean(parts).join('\n');

/// When a single line is truly required (chips, compact rows): "A - B". Empty parts drop.
String inline(Iterable<String?> parts) => _clean(parts).join(' - ');

Iterable<String> _clean(Iterable<String?> parts) =>
    parts.whereType<String>().where((s) => s.trim().isNotEmpty);

/// Vietnamese decimal: 12.5 -> "12,5", 7.0 -> "7", 1.234 (maxFrac 2) -> "1,23", 1234.5 -> "1.234,5".
String decimalVi(num n, {int maxFrac = 1}) {
  if (!n.isFinite) return '0';
  final neg = n < 0;
  final parts = n.abs().toStringAsFixed(maxFrac).split('.');
  final digits = parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write('.');
    buf.write(digits[i]);
  }
  final frac = parts.length > 1
      ? parts[1].replaceFirst(RegExp(r'0+$'), '')
      : '';
  return '${neg ? '-' : ''}$buf${frac.isEmpty ? '' : ',$frac'}';
}

/// "12,5%" (decimal comma, no space before %).
String percentVi(num n, {int maxFrac = 1}) =>
    '${decimalVi(n, maxFrac: maxFrac)}%';

/// "2026-12-05" (wire date) -> "05/12/2026". Anything unparsable is shown as it came.
String isoDateVi(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}
