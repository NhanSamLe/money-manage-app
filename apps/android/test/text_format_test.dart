import 'package:flutter_test/flutter_test.dart';
import 'package:moma/core/money/money.dart';
import 'package:moma/core/ui/text_format.dart';

void main() {
  test('money is always "1.020.000 ₫", never abbreviated', () {
    expect(formatVnd(1020000), '1.020.000 ₫');
    expect(formatVnd(-65000), '-65.000 ₫');
    expect(formatVnd(0), '0 ₫');
    expect(formatVnd(849999.6), '850.000 ₫');
  });

  test('facts: one per line, empty parts dropped; inline joins with " - "', () {
    expect(
      facts(['Đang offline', null, '', 'Cập nhật 07:30']),
      'Đang offline\nCập nhật 07:30',
    );
    expect(
      inline(['Vietcombank', null, '•••• 6789']),
      'Vietcombank - •••• 6789',
    );
  });

  test('Vietnamese decimals and percent use a comma', () {
    expect(decimalVi(12.5), '12,5');
    expect(decimalVi(7.0), '7');
    expect(decimalVi(1.234, maxFrac: 2), '1,23');
    expect(decimalVi(1234.5), '1.234,5');
    expect(percentVi(7.5), '7,5%');
    expect(percentVi(-1.234, maxFrac: 2), '-1,23%');
  });

  test('wire dates show as dd/MM/yyyy', () {
    expect(isoDateVi('2026-12-05'), '05/12/2026');
    expect(isoDateVi(null), '');
    expect(isoDateVi('hôm nay'), 'hôm nay');
  });
}
