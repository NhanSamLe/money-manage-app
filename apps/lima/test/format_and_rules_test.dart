import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/format.dart';
import 'package:lima/features/settings/account_pages.dart';
import 'package:lima/ui/lima_feedback.dart';
import 'package:lima/ui/lima_inputs.dart';
import 'package:lima/ui/lima_schedule.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('exact formats', () {
    test('time, ranges, dates', () {
      expect(Fmt.time(DateTime(2026, 11, 30, 7, 30)), '07:30');
      expect(Fmt.time(DateTime(2026, 11, 30, 19, 5)), '19:05');
      expect(Fmt.range(DateTime(2026, 11, 30, 7, 30), DateTime(2026, 11, 30, 11, 30)), '07:30 - 11:30');
      expect(Fmt.date(DateTime(2026, 1, 5)), '05/01/2026');
      expect(Fmt.dayLabel(DateTime(2026, 11, 30)), 'Thứ Hai, 30/11');
      expect(Fmt.dayLong(DateTime(2026, 11, 30)), 'Thứ Hai, 30 tháng 11');
      expect(Fmt.iso(DateTime(2026, 3, 9)), '2026-03-09');
    });
    test('money, percent, durations', () {
      expect(Fmt.money(1020000), '1.020.000 ₫');
      expect(Fmt.money('535000'), '535.000 ₫');
      expect(Fmt.money(0), '0 ₫');
      expect(Fmt.money(-45000), '-45.000 ₫');
      expect(Fmt.percent(12.5), '12,5%');
      expect(Fmt.percent(40), '40%');
      expect(Fmt.duration(90), '1 giờ 30 phút');
      expect(Fmt.duration(45), '45 phút');
      expect(Fmt.duration(120), '2 giờ');
    });
  });

  group('UI wording rules', () {
    test('placeholders say "Nhập ..." / "Chọn ...", never an example value', () {
      expect(LimaTextField.nhap('tên việc'), 'Nhập tên việc');
      expect(LimaSelect.chon('loại hoạt động'), 'Chọn loại hoạt động');
      expect(QuickLogBar.placeholder, 'Nhập tin nhắn cho LiMa');
    });

    test('no middle dot "·" in any string literal in lib/ (use " - ")', () {
      final offenders = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          // UI strings only: comments may mention the rule itself.
          final code = lines[i].trimLeft().startsWith('//') ? '' : lines[i];
          if (RegExp(r'''('[^']*·[^']*')|("[^"]*·[^"]*")''').hasMatch(code)) offenders.add('${f.path}:${i + 1}');
        }
      }
      expect(offenders, isEmpty);
    });

    test('every placeholder literal in lib/ starts with Nhập or Chọn', () {
      final re = RegExp(r"placeholder:\s*'([^']*)'");
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        for (final m in re.allMatches(f.readAsStringSync())) {
          final v = m.group(1)!;
          if (!v.startsWith('Nhập') && !v.startsWith('Chọn')) bad.add('${f.path}: $v');
        }
      }
      expect(bad, isEmpty);
    });

    test('sign-in validation messages are Vietnamese and inline', () {
      expect(validateEmail(''), 'Bạn chưa nhập email');
      expect(validateEmail('abc'), 'Email chưa đúng định dạng');
      expect(validateEmail('a@b.vn'), isNull);
      expect(validatePassword('123'), 'Mật khẩu có ít nhất 6 ký tự');
    });
  });

  testWidgets('dialog action row: two buttons share the full width equally, one-line labels', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildLimaTheme(),
      home: const Scaffold(body: LimaDialog(title: 'Xóa khỏi lịch?', message: 'Học tiếng Anh', primary: 'Xóa', secondary: 'Giữ lại', tone: LimaTone.danger)),
    ));
    await tester.pumpAndSettle();
    final row = tester.getSize(find.byKey(const ValueKey('lima-dialog-actions')));
    final a = tester.getSize(find.byKey(const ValueKey('lima-dialog-secondary')));
    final b = tester.getSize(find.byKey(const ValueKey('lima-dialog-primary')));
    expect(a.width, closeTo(b.width, 0.5));
    expect(a.width, closeTo((row.width - 12) / 2, 0.5)); // gap 12
    expect(a.height, 48);
    for (final label in ['Xóa', 'Giữ lại']) {
      final t = tester.widget<Text>(find.text(label));
      expect(t.maxLines, 1);
    }
    // Content centred, row full width of the dialog content.
    expect(row.width, closeTo(390 - 48 - 48, 0.5)); // screen - dialog inset (24 + 24) - dialog padding (24 + 24)
  });

  testWidgets('a single dialog action is full width', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: buildLimaTheme(), home: const Scaffold(body: LimaDialog(title: 'Lưu mã khôi phục', primary: 'Đã lưu'))));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('lima-dialog-primary'))).width, closeTo(tester.getSize(find.byKey(const ValueKey('lima-dialog-actions'))).width, 0.5));
  });
}
