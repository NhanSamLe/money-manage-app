import 'package:flutter_test/flutter_test.dart';
import 'package:moma/features/assistant/assistant_page.dart';

void main() {
  test('a bare yes confirms what is waiting', () {
    for (final t in [
      'đúng rồi',
      'đúng r bạn sửa đi',
      'đúng roiif',
      'ok',
      'Xác nhận',
      'làm đi nhé',
      'chốt',
    ]) {
      expect(isConfirmation(t), isTrue, reason: t);
    }
  });

  test('anything with new details or a no goes to the assistant', () {
    for (final t in [
      'đúng nhưng Thạnh 70k thôi',
      'không',
      'chưa đúng',
      'sửa Thân 100000',
      'đã ghi trước đó rồi sửa thôi',
      '',
    ]) {
      expect(isConfirmation(t), isFalse, reason: t);
    }
  });
}
