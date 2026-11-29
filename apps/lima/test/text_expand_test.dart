import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/text_expand.dart';

void main() {
  final morning = DateTime(2026, 11, 30, 9, 10);
  final noon = DateTime(2026, 11, 30, 12, 5);
  const contacts = ['Nam', 'Lan Anh', 'Minh'];
  const places = ['Văn phòng', 'Nhà sách Fahasa'];

  final cases = <(String, DateTime, String)>[
    ('cf vs nam q1 3h', morning, 'Cà phê với Nam - Quận 1 - 15:00'),
    ('an trua vs lan anh 12h', morning, 'Ăn trưa với Lan Anh - 12:00'),
    ('hop 9h30', morning, 'Họp - 09:30'),
    ('tap gym 6h sang', morning, 'Tập gym - 06:00'),
    ('chay bo 5h chieu', morning, 'Chạy bộ - 17:00'),
    ('doc sach 21h', morning, 'Đọc sách - 21:00'),
    ('an', noon, 'Ăn trưa'),
    ('an 19h', morning, 'Ăn tối - 19:00'),
    ('di cho q3', morning, 'Đi chợ - Quận 3'),
    ('hoc tieng anh 8h toi', morning, 'Học tiếng Anh - 20:00'),
    ('goi dien me', morning, 'Gọi điện mẹ'),
    ('ko di lam dc', morning, 'Không đi làm được'),
    ('tc 30p', morning, 'Tập thể dục 30p'),
    ('cf vs minh van phong 10h', morning, 'Cà phê với Minh - Văn phòng - 10:00'),
    ('sinh nhat ban 7h toi q7', morning, 'Sinh nhật bạn - Quận 7 - 19:00'),
    ('Họp với sếp 14:00', morning, 'Họp với Sếp - 14:00'),
  ];

  for (final (input, now, want) in cases) {
    test('"$input" -> "$want"', () {
      final e = expandShort(input, now: now, contacts: contacts, places: places);
      expect(e.clean, want);
      expect(e.original, input); // never lose what was typed
      expect(e.clean.contains('·'), isFalse);
    });
  }

  test('structured fields', () {
    final e = expandShort('cf vs nam q1 3h', now: morning, contacts: contacts);
    expect(e.kind, 'SOCIAL');
    expect(e.time, '15:00');
    expect(e.place, 'Quận 1');
    expect(e.person, 'Nam');
    expect(expandShort('chay bo 5h chieu', now: morning).kind, 'SPORT');
    expect(expandShort('hop 9h30', now: morning).kind, 'WORK');
    expect(expandShort('an', now: noon).kind, 'MEAL');
    expect(expandShort('Đã đọc xong chương 3', now: noon).changed, isFalse);
  });
}
