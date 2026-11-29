import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/features/settings/devices_page.dart';

import 'support/fake_api.dart';

// Audit M-02: Settings > Thiết bị & bảo mật lists signed-in devices and revokes one with DEVICE_REVOKE.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  FakeApi api() => FakeApi(
    data: {
      ...FakeApi.defaultData(),
      '/devices': [
        {
          'id': 'd-this',
          'label': 'Android',
          'active': true,
          'current': true,
          'last_seen_at': '2026-11-29T00:30:00Z',
          'version': 3,
        },
        {
          'id': 'd-old',
          'label': 'LiMa',
          'active': true,
          'current': false,
          'last_seen_at': '2026-11-20T12:05:00Z',
          'version': 2,
        },
        {
          'id': 'd-gone',
          'label': 'Máy cũ',
          'active': false,
          'current': false,
          'version': 4,
        },
      ],
      '/push/privacy': {'hide_amounts': false},
      '/ai/guard': {
        'fuse_enabled': false,
        'daily_cap_micro': 2000000,
        'today_micro': 0,
      },
    },
  );

  test('last-seen time is Vietnam local, 07:30 format', () {
    expect(deviceSeenText('2026-11-29T00:30:00Z'), '07:30 29/11/2026');
    expect(deviceSeenText(null), isNull);
  });

  testWidgets(
    'only other active devices can be revoked; revoking sends DEVICE_REVOKE',
    (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      final a = api();
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [apiProvider.overrideWithValue(a)],
          child: const MaterialApp(home: DevicesPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Thiết bị này\nDùng lần cuối 07:30 29/11/2026'),
        findsOneWidget,
      );
      expect(find.text('Đã thu hồi'), findsOneWidget);
      expect(
        find.text('Thu hồi'),
        findsOneWidget,
      ); // not on this phone, not on the revoked one
      expect(find.text('Cầu chì AI'), findsOneWidget);

      await tester.tap(find.text('Thu hồi'));
      await tester.pumpAndSettle();
      expect(find.text('Thu hồi LiMa?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Thu hồi').last);
      await tester.pumpAndSettle();
      expect(a.commands.single.type, 'DEVICE_REVOKE');
      expect(a.commands.single.payload, {
        'device_id': 'd-old',
        'expected_version': 2,
      });
    },
  );
}
