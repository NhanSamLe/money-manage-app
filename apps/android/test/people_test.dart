import 'package:flutter_test/flutter_test.dart';
import 'package:moma/core/people.dart';
import 'package:moma/core/planning_models.dart';

Contact _c(String id, String alias, [String? note]) =>
    Contact(id: id, alias: alias, version: 1, note: note);

void main() {
  final people = [
    _c('than', 'Trần Gia Thân'),
    _c('thanh', 'Tăng Khải Thạnh', 'Biệt danh: Thạnh còi'),
  ];

  test('saved names and nicknames are used at once, accents or not', () {
    expect(findPeople('TRAN GIA THAN', people).exact?.id, 'than');
    expect(findPeople('Tang Khai Thanh', people).exact?.id, 'thanh');
    expect(findPeople('thạnh còi', people).exact?.id, 'thanh');
  });

  test('a short or misread name is offered, never picked', () {
    for (final typed in ['Thân', 'Trần Gia Thiên']) {
      final r = findPeople(typed, people);
      expect(r.exact, isNull);
      expect(r.candidates.map((c) => c.id), ['than']);
    }
    expect(findPeople('Lê Minh Lan', people).candidates, isEmpty);
  });

  test('the nickname line is replaced and other notes stay', () {
    final note = noteWithNicknames('Bạn cùng phòng\nBiệt danh: cũ', [
      'Thân béo',
      'than beo',
    ]);
    expect(note, 'Biệt danh: Thân béo\nBạn cùng phòng');
    expect(nicknamesOf(note), ['Thân béo']);
  });
}
