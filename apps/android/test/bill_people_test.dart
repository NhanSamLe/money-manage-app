import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/features/splits/bill_people.dart';
import 'package:moma/features/splits/split_api.dart';
import 'package:moma/features/splits/split_sheet.dart';
import 'package:moma/features/transactions/tx_attachments.dart';

import 'support/fake_api.dart';

const _owner = 'Lê Đào Nhân Sâm';

void main() {
  group('parseBillPeople', () {
    test('table of names with the amounts adding up to the total', () {
      final r = parseBillPeople(
        'Họ tên Biển số Phí\n1 Trần Gia Thiên 51B-123.45 100.000\n2 Tăng Khải Thạnh 59A-111.22 200.000\nTổng cộng 300.000',
        total: 300000,
        ownerName: _owner,
      );
      expect(r.people.map((p) => p.name), [
        'Trần Gia Thiên',
        'Tăng Khải Thạnh',
      ]);
      expect(r.useAmounts, isTrue);
      expect(r.people.map((p) => p.amount), [100000, 200000]);
      expect(r.ownerNamed, isFalse);
    });

    test('names only: equal split, owner excluded and flagged', () {
      final r = parseBillPeople(
        'Bảng gửi xe\nLê Đào Nhân Sâm\nTrần Gia Thiên\nTăng Khải Thạnh',
        total: 716560,
        ownerName: _owner,
      );
      expect(r.people.map((p) => p.name), [
        'Trần Gia Thiên',
        'Tăng Khải Thạnh',
      ]);
      expect(r.ownerNamed, isTrue);
      expect(r.useAmounts, isFalse);
      expect(r.mismatch, isFalse);
    });

    test(
      'per-person fees not adding up to the total: equal split, mismatch',
      () {
        final r = parseBillPeople(
          'Lê Đào Nhân Sâm 60.000\nTrần Gia Thiên 60.000\nTăng Khải Thạnh 60.000\nTổng cộng số tiền phải trả tháng 11/2026 là: 716.560',
          total: 716560,
          ownerName: _owner,
        );
        expect(r.count, 3);
        expect(r.mismatch, isTrue);
        expect(r.useAmounts, isFalse);
        expect(r.people.every((p) => p.amount == null), isTrue);
      },
    );

    test('names and amounts in separate columns pair by order', () {
      final r = parseBillPeople(
        'Nguyễn Văn Nam\nTrần Thị Lan\n400.000\n600.000',
        total: 1000000,
      );
      expect(r.useAmounts, isTrue);
      expect(r.people.map((p) => p.amount), [400000, 600000]);
    });

    test('no names: headings, totals and fees are not people', () {
      final r = parseBillPeople(
        'Tiền điện tháng 11\nTổng cộng số tiền phải trả: 716.560\nSố điện 120 kWh',
        total: 716560,
        ownerName: _owner,
      );
      expect(r.isEmpty, isTrue);
    });

    test('receipt lines are not people; one-word names count only for contacts', () {
      const text =
          'Bia Tiger 100.000\nCơm Chiên 60.000\nInternet 220.000\nHùng 50.000';
      expect(
        parseBillPeople(text, total: 430000, ownerName: _owner).isEmpty,
        isTrue,
      );
      final r = parseBillPeople(
        text,
        total: 430000,
        ownerName: _owner,
        contactNames: ['Hùng'],
      );
      expect(r.people.single.name, 'Hùng');
    });

    test('owner name without accents or in capitals is still the owner', () {
      final r = parseBillPeople(
        'LE DAO NHAN SAM\nTRẦN GIA THIÊN',
        total: 100000,
        ownerName: _owner,
      );
      expect(r.ownerNamed, isTrue);
      expect(r.people.single.name, 'Trần Gia Thiên');
    });
  });

  group('SplitSheet photo banner', () {
    Future<_Api> open(
      WidgetTester t,
      String ocr, {
      bool attached = true,
      List<Map<String, dynamic>> serverPeople = const [],
    }) async {
      final api = _Api(attached: attached, serverPeople: serverPeople);
      await t.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            apiProvider.overrideWithValue(api),
            attachmentFilesProvider.overrideWithValue(
              AttachmentFiles(
                cacheRoot: () async => null,
                queueRoot: () async => null,
              ),
            ),
            billTextReaderProvider.overrideWithValue((_) async => ocr),
          ],
          child: MaterialApp(
            theme: buildMomaTheme(),
            home: const Scaffold(
              body: SingleChildScrollView(
                child: SplitSheet(txId: 'tx1', total: 716560),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      return api;
    }

    testWidgets('prefills people without saving, Bỏ gợi ý clears', (t) async {
      final api = await open(
        t,
        'Lê Đào Nhân Sâm 60.000\nTrần Gia Thiên 60.000\nTăng Khải Thạnh 60.000',
      );
      expect(find.text('Bơ đọc từ ảnh chứng từ: 3 người'), findsOneWidget);
      expect(find.text('Kiểm tra rồi bấm Xác nhận chia.'), findsOneWidget);
      // 716.560 / 3 rounded up to 5.000; the owner keeps the rest and owes nobody.
      expect(
        find.text(
          'Trần Gia Thiên 240.000 ₫, Tăng Khải Thạnh 240.000 ₫, Bạn 236.560 ₫',
        ),
        findsOneWidget,
      );
      expect(find.text('Tăng Khải Thạnh (mới)'), findsOneWidget);
      expect(api.posts, isEmpty);
      await t.tap(find.byKey(const ValueKey('split-photo-dismiss')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('split-photo-banner')), findsNothing);
      expect(find.byKey(const Key('split-preview')), findsNothing);
    });

    testWidgets('rules find nobody: read-only server preview', (t) async {
      final api = await open(
        t,
        'Chia cho thiên nhé',
        serverPeople: [
          {'name': 'Thiên', 'amount': null},
          {'name': 'Không Có Trong Ảnh', 'amount': null},
        ],
      );
      expect(api.posts.single['preview'], isTrue);
      expect(find.text('Bơ đọc từ ảnh chứng từ: 1 người'), findsOneWidget);
    });

    testWidgets('no readable names: one clear line, manual flow stays', (
      t,
    ) async {
      await open(t, 'Tiền điện tháng 11');
      expect(find.byKey(const ValueKey('split-photo-none')), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-sentence-bar')), findsOneWidget);
    });

    testWidgets('OCR fails: sheet is not blocked', (t) async {
      await open(t, '');
      expect(find.byKey(const ValueKey('bo-sentence-bar')), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });

    testWidgets('no attachment: no banner', (t) async {
      await open(t, 'Trần Gia Thiên', attached: false);
      expect(find.byKey(const ValueKey('split-photo-banner')), findsNothing);
    });
  });
}

class _Api extends FakeApi {
  _Api({required bool attached, required this.serverPeople})
    : super(
        data: {
          ...FakeApi.defaultData(),
          '/contacts': [
            {'id': 'k1', 'alias': 'Trần Gia Thiên', 'note': null, 'version': 1},
          ],
          '/profile': {'display_name': _owner},
          '/transactions/tx1/attachments': [
            if (attached)
              {
                'id': 'att1',
                'tx_id': 'tx1',
                'content_type': 'image/jpeg',
                'size_bytes': 3,
                'created_at': '2026-11-29T01:00:00Z',
              },
          ],
        },
      );

  final List<Map<String, dynamic>> serverPeople;
  final posts = <Map<String, dynamic>>[];

  @override
  Future<List<int>> getBytes(String path) async => [1, 2, 3];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((body as Map).cast<String, dynamic>());
    return {
      'reading': {'people': serverPeople},
    };
  }
}
