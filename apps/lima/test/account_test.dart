import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/models.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/core/validators.dart';
import 'package:lima/features/auth/auth_service.dart';
import 'package:lima/features/notifications/notices.dart';
import 'package:lima/features/notifications/notifications_page.dart';
import 'package:lima/features/onboarding/onboarding_page.dart';
import 'package:lima/features/onboarding/onboarding_store.dart';
import 'package:lima/features/onboarding/permissions.dart';
import 'package:lima/features/onboarding/rhythm.dart';
import 'package:lima/features/review/review_data.dart';
import 'package:lima/features/review/review_page.dart';
import 'package:lima/features/settings/about_page.dart';
import 'package:lima/features/settings/account_pages.dart';
import 'package:lima/features/settings/profile_pages.dart';
import 'package:lima/main.dart' show authRedirect;
import 'package:lima/ui/lima_offline.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

class FakePerms implements PermissionGateway {
  final granted_ = <LimaPermission>{};
  final asked = <LimaPermission>[];
  @override
  Future<bool> granted(LimaPermission p) async => granted_.contains(p);
  @override
  Future<bool> request(LimaPermission p) async {
    asked.add(p);
    granted_.add(p);
    return true;
  }
}

class FakeOwner implements OwnerAccount {
  int signOuts = 0;
  @override
  String? get email => 'chu.so.huu@example.com';
  @override
  String? get userId => 'u-1';
  @override
  String? get createdAt => '2026-01-05T00:00:00Z';
  @override
  Future<void> changePassword({required String current, required String next}) async {}
  @override
  Future<void> signOut() async => signOuts++;
}

void tall(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 9000);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
}

Reminder rem(int id, DateTime at, String kind, [String title = 'Việc']) => Reminder(id: id, at: at, kind: kind, title: title, body: '');

void main() {
  group('first-run setup completion', () {
    test('remembered per account on this phone; signed out never shows setup', () async {
      final s = OnboardingStore(FakeStore());
      expect(await s.done('user-a'), isFalse);
      await s.markDone('user-a');
      expect(await s.done('user-a'), isTrue);
      expect(await s.done('user-b'), isFalse);
      expect(await s.done(null), isTrue);
    });

    testWidgets('steps are skippable and finishing marks the account done', (t) async {
      tall(t);
      final store = FakeStore();
      final server = FakeServer();
      server.routes['GET /life/prefs'] = (_) => {};
      final perms = FakePerms();
      await t.pumpWidget(ProviderScope(
        overrides: [
          limaApiProvider.overrideWithValue(LimaApi(store, client: server.client, base: 'https://api.test/v1', token: () => 't')),
          currentUserIdProvider.overrideWithValue(() => 'user-a'),
          permissionGatewayProvider.overrideWithValue(perms),
        ],
        child: MaterialApp.router(
          theme: buildLimaTheme(),
          routerConfig: GoRouter(initialLocation: '/setup', routes: [
            GoRoute(path: '/setup', builder: (_, _) => const OnboardingPage()),
            GoRoute(path: '/', builder: (_, _) => const Text('home')),
          ]),
        ),
      ));
      await t.pumpAndSettle();
      expect(find.text('Chào mừng đến LiMa'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('onb-start')));
      await t.pumpAndSettle();
      expect(find.text('Bước 2/5'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('onb-skip')));
      await t.pumpAndSettle();
      expect(find.text('Nhịp sinh hoạt'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('onb-skip')));
      await t.pumpAndSettle();
      // Permissions: one at a time, reason shown first.
      expect(find.text('Thông báo'), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('perm-location')), matching: find.text('Cho phép')));
      await t.pumpAndSettle();
      expect(perms.asked, [LimaPermission.location]);
      await t.tap(find.byKey(const ValueKey('onb-perm-next')));
      await t.pumpAndSettle();
      expect(await OnboardingStore(store).done('user-a'), isFalse);
      await t.tap(find.byKey(const ValueKey('onb-done')));
      await t.pumpAndSettle();
      expect(await OnboardingStore(store).done('user-a'), isTrue);
      expect(find.text('home'), findsOneWidget);
    });
  });

  group('daily rhythm', () {
    test('validation inline; submit only when valid', () {
      expect(const Rhythm().valid, isFalse);
      expect(const Rhythm(wake: '06:30', sleep: '06:30').errors()['sleep'], 'Giờ ngủ cần khác giờ thức dậy');
      expect(const Rhythm(wake: '06:30', sleep: '23:00', start: '17:00', end: '08:00').errors()['end'], 'Giờ kết thúc cần sau giờ bắt đầu');
      expect(const Rhythm(wake: '06:30', sleep: '23:00', start: '08:00', end: '17:00').valid, isTrue);
      expect(const Rhythm(wake: '06:30', sleep: '23:00', mode: RhythmMode.free).valid, isTrue);
    });

    test('applied to the weekday template: sleep, work split around lunch; weekend untouched', () {
      final tpls = [
        {
          'id': 'w',
          'days': [1, 2, 3, 4, 5],
          'blocks': [
            {'id': 'b1', 'title': 'Ăn trưa', 'kind': 'MEAL', 'start': '12:00', 'end': '13:00'},
            {'id': 'b2', 'title': 'Làm việc', 'kind': 'WORK', 'start': '08:00', 'end': '12:00'},
            {'id': 'b3', 'title': 'Ngủ', 'kind': 'SLEEP', 'start': '23:00', 'end': '06:30'},
          ],
        },
        {'id': 's', 'days': [6], 'blocks': <Object>[]},
      ];
      final out = applyRhythm(tpls, const Rhythm(wake: '06:00', sleep: '22:30', mode: RhythmMode.study, start: '07:30', end: '16:30'));
      expect(out, hasLength(1));
      final blocks = (out.single['blocks'] as List).cast<Map>();
      expect(blocks.firstWhere((b) => b['kind'] == 'SLEEP'), containsPair('start', '22:30'));
      expect(blocks.firstWhere((b) => b['kind'] == 'SLEEP'), containsPair('id', 'b3'));
      final study = blocks.where((b) => b['kind'] == 'STUDY').toList();
      expect([for (final b in study) '${b['start']}-${b['end']}'], ['07:30-12:00', '13:00-16:30']);
      expect(blocks.any((b) => b['kind'] == 'WORK'), isFalse);
    });

    test('pre-filled from Health Connect, else phone use, else the template (owner only confirms)', () {
      final health = [
        for (var i = 1; i <= 5; i++) {'day': '2026-11-2$i', 'sleep_start': '2026-11-2${i}T16:30:00Z', 'sleep_end': '2026-11-2${i}T23:15:00Z'},
      ];
      final tpl = [
        {
          'days': [1, 2, 3, 4, 5],
          'blocks': [
            {'kind': 'WORK', 'start': '08:00', 'end': '12:00'},
            {'kind': 'WORK', 'start': '13:00', 'end': '17:30'},
            {'kind': 'SLEEP', 'start': '23:00', 'end': '06:30'},
          ],
        },
      ];
      final r = suggestRhythm(health: health, templates: tpl);
      expect(r.sleep, '23:30'); // 16:30Z = 23:30 in Vietnam
      expect(r.wake, '06:15');
      expect(r.start, '08:00');
      expect(r.end, '17:30');
      final fromTpl = suggestRhythm(templates: tpl);
      expect(fromTpl.wake, '06:30');
      expect(suggestRhythm(prefs: {'rhythm_wake': '05:45', 'rhythm_sleep': '22:00', 'rhythm_mode': 'NONE'}, templates: tpl).mode, RhythmMode.free);
    }, skip: DateTime.now().timeZoneOffset != const Duration(hours: 7) ? 'needs the Vietnam time zone' : null);
  });

  group('notifications', () {
    final now = DateTime(2026, 11, 30, 10);
    test('types off, quiet hours 23:00 - 06:59, daily cap of optional nudges; schedule never capped', () {
      final items = [
        rem(1, DateTime(2026, 11, 30, 11), 'BLOCK', 'Họp'),
        rem(2, DateTime(2026, 11, 30, 11, 50), 'BLOCK', 'Ăn trưa'),
        rem(3, DateTime(2026, 11, 30, 23, 30), 'BLOCK', 'Đêm'),
        rem(4, DateTime(2026, 11, 30, 20), 'HABIT'),
        rem(5, DateTime(2026, 11, 30, 21), 'CHECKIN'),
        rem(6, DateTime(2026, 11, 30, 21, 30), 'LUNAR'),
        rem(7, DateTime(2026, 11, 30, 9), 'BLOCK'), // past
      ];
      final all = planNotices(items, const NoticePrefs(dailyCap: 2), now: now, mealIds: {2});
      expect([for (final p in all) p.id], [1, 2, 4, 5]);
      expect(all[1].type, NoticeType.meal);
      final noMeal = planNotices(items, const NoticePrefs(off: {NoticeType.meal}, quietOn: false, dailyCap: 6), now: now, mealIds: {2});
      expect([for (final p in noMeal) p.id], [1, 4, 5, 6, 3]);
      expect(const NoticePrefs().quiet(DateTime(2026, 1, 1, 6, 59)), isTrue);
      expect(const NoticePrefs().quiet(DateTime(2026, 1, 1, 7)), isFalse);
      expect(NoticePrefs.decode(const NoticePrefs(off: {NoticeType.lunar}, dailyCap: 3).encode()).enabled(NoticeType.lunar), isFalse);
    });

    test('due reminders move into the inbox once; read, delete; 30 days kept', () async {
      final s = NoticeStore(FakeStore());
      await s.setPlanned(planNotices([rem(1, DateTime(2026, 11, 30, 11), 'BLOCK', 'Họp'), rem(2, DateTime(2026, 11, 30, 21), 'CHECKIN', 'Nhìn lại')], const NoticePrefs(), now: now), now);
      expect(await s.items(), isEmpty);
      expect(await s.collect(DateTime(2026, 11, 30, 12)), 1);
      expect(await s.collect(DateTime(2026, 11, 30, 12)), 0);
      final items = await s.items();
      expect(items.single.title, 'Họp');
      expect(items.single.read, isFalse);
      await s.markRead();
      expect((await s.items()).single.read, isTrue);
      await s.remove(items.single.key);
      expect(await s.items(), isEmpty);
    });

    testWidgets('inbox: grouped by day, HH:mm, filter chips, swipe to delete', (t) async {
      tall(t);
      final store = FakeStore();
      final ns = NoticeStore(store);
      final n = DateTime(2026, 11, 30, 18);
      await ns.add(InboxEntry(key: 'a', at: DateTime(2026, 11, 30, 7, 30), type: NoticeType.brief, title: 'Kế hoạch hôm nay', body: 'Xem lịch hôm nay'), n);
      await ns.add(InboxEntry(key: 'b', at: DateTime(2026, 11, 29, 20), type: NoticeType.habits, title: 'Còn 2 thói quen hôm nay', body: 'Mở LiMa để đánh dấu'), n);
      await t.pumpWidget(ProviderScope(
        overrides: [limaApiProvider.overrideWithValue(LimaApi(store, base: 'https://api.test/v1', token: () => 't'))],
        child: MaterialApp(theme: buildLimaTheme(), home: NotificationsPage(now: n)),
      ));
      await t.pumpAndSettle();
      expect(find.text('Hôm qua'), findsOneWidget);
      expect(find.text('07:30'), findsOneWidget);
      expect(find.text('20:00'), findsOneWidget);
      await t.ensureVisible(find.text('Thói quen'));
      await t.pumpAndSettle();
      await t.tap(find.text('Thói quen'));
      await t.pumpAndSettle();
      expect(find.text('Kế hoạch hôm nay'), findsNothing);
      await t.ensureVisible(find.text('Tất cả'));
      await t.pumpAndSettle();
      await t.tap(find.text('Tất cả'));
      await t.pumpAndSettle();
      await t.drag(find.text('Kế hoạch hôm nay'), const Offset(-600, 0));
      await t.pumpAndSettle();
      expect(find.text('Kế hoạch hôm nay'), findsNothing);
      expect((await ns.items()).map((e) => e.key), ['b']);
    });
  });

  group('Tổng kết', () {
    final start = DateTime(2026, 11, 23);
    test('week label and score', () {
      expect(weekLabel(start), (title: 'Tuần 48', range: '23/11 đến 29/11'));
      expect(WeekSummary.scoreOf({
        'habits': [
          {'target': 1, 'period': 'DAY', 'done': 7},
        ],
        'events': {'planned': 0, 'done': 5, 'skipped': 5},
      }), 75);
    });

    Widget page(FakeServer server) => ProviderScope(
          overrides: [limaApiProvider.overrideWithValue(server.api(cache: MemCache()))],
          child: MaterialApp(theme: buildLimaTheme(), home: Scaffold(body: ReviewPage(now: DateTime(2026, 11, 29, 20)))),
        );

    testWidgets('empty week: one friendly state with two one-tap actions, no "0 phút"', (t) async {
      tall(t);
      final server = FakeServer();
      server.routes['GET /life/review'] = (_) => null;
      await t.pumpWidget(page(server));
      await t.pumpAndSettle();
      expect(find.text('Chưa đủ dữ liệu tuần này'), findsOneWidget);
      expect(find.byKey(const ValueKey('empty-today')), findsOneWidget);
      expect(find.byKey(const ValueKey('empty-log')), findsOneWidget);
      expect(find.text('0 phút'), findsNothing);
      expect(find.text('Tuần 48'), findsOneWidget);
    });

    testWidgets('populated week: hero, breakdown, metrics with deltas, review card; no bare "0 phút"', (t) async {
      tall(t);
      final server = FakeServer();
      server.routes['GET /life/review'] = (r) => r.url.queryParameters['week_start'] == '2026-11-23'
          ? {
              'stats': {
                'minutes': {'WORK': 1200, 'STUDY': 200, 'SLEEP': 0},
                'events': {'planned': 2, 'done': 8, 'skipped': 0},
                'habits': [
                  {'name': 'Uống nước', 'target': 1, 'period': 'DAY', 'done': 6},
                ],
                'sleep': [
                  {'day': '2026-11-23', 'bed': '23:00', 'wake': '06:30', 'hours': 7.5},
                  {'day': '2026-11-24', 'bed': '00:30', 'wake': '06:30', 'hours': 6.0},
                ],
                'money': {'expense_total': '1020000'},
              },
              'summary': 'Tuần ổn định.',
              'suggestions': ['Ngủ trước 23:00'],
            }
          : {
              'stats': {
                'events': {'planned': 5, 'done': 5, 'skipped': 0},
              },
            };
      await t.pumpWidget(page(server));
      await t.pumpAndSettle();
      expect(find.text('Tuần này bạn ngủ đủ 1/2 đêm'), findsOneWidget);
      expect(find.byKey(const ValueKey('review-breakdown')), findsOneWidget);
      expect(find.text('20 giờ'), findsOneWidget);
      expect(find.text('3 giờ 20 phút'), findsOneWidget);
      expect(find.text('0 phút'), findsNothing);
      expect(find.byKey(const ValueKey('metric-sleep')), findsOneWidget);
      expect(find.byKey(const ValueKey('metric-habits')), findsOneWidget);
      expect(find.text('1.020.000 ₫'), findsOneWidget);
      expect(find.text('Tuần ổn định.'), findsOneWidget);
      expect(find.text('Ngủ trước 23:00'), findsOneWidget);
      expect(find.text('Làm mới'), findsOneWidget);
      expect(find.textContaining('·'), findsNothing);
    });
  });

  group('account', () {
    test('validators: inline Vietnamese, same password rule as MoMa', () {
      expect(validateNewPassword('abc'), 'Mật khẩu có ít nhất 8 ký tự');
      expect(validateNewPassword('abcdefgh'), 'Mật khẩu cần có cả chữ và số');
      expect(validateNewPassword('abcdefg1'), isNull);
      expect(validateOtp('12'), 'Mã xác nhận gồm 6 đến 8 chữ số');
      expect(validateSame('a', 'b'), 'Mật khẩu nhập lại chưa khớp');
      expect(validateDisplayName('1'), 'Tên có ít nhất 2 ký tự');
    });

    test('router: signed out goes to sign-in except the public pages', () {
      expect(authRedirect(signedIn: false, location: '/'), '/signin');
      expect(authRedirect(signedIn: false, location: '/settings/lock'), '/signin');
      expect(authRedirect(signedIn: false, location: '/forgot'), isNull);
      expect(authRedirect(signedIn: false, location: '/register'), isNull);
      expect(authRedirect(signedIn: true, location: '/'), isNull);
    });

    test('LiMa release pick: LiMa asset only, newest build', () {
      final r = LimaRelease.pick([
        {'tag_name': 'v1.4.0+9', 'assets': [{'name': 'MoMa-1.4.0.apk', 'size': 9, 'browser_download_url': 'https://github.com/x/m.apk'}]},
        {'tag_name': 'lima-v1.0.1+2', 'assets': [{'name': 'LiMa-1.0.1.apk', 'size': 9, 'browser_download_url': 'https://github.com/x/l.apk'}]},
        {'tag_name': 'lima-v1.0.2+3', 'draft': true, 'assets': [{'name': 'LiMa-1.0.2.apk', 'size': 9, 'browser_download_url': 'https://github.com/x/l2.apk'}]},
      ]);
      expect(r?.build, 2);
      expect(r?.apkUrl, 'https://github.com/x/l.apk');
    });

    test('DEVICE_REVOKED signs out once; server errors fall back to the saved copy with its time', () async {
      var revoked = 0;
      LimaApi.onDeviceRevoked = () async => revoked++;
      addTearDown(() => LimaApi.onDeviceRevoked = null);
      var status = 200;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/devices')) {
          return http.Response.bytes(utf8.encode(jsonEncode({'error': {'code': 'DEVICE_REVOKED', 'message': 'Thiết bị đã bị thu hồi.'}})), 403);
        }
        if (status != 200) return http.Response('', status);
        return http.Response.bytes(utf8.encode(jsonEncode({'data': {'day': '2026-11-30'}})), 200);
      });
      final cache = MemCache();
      final api = LimaApi(FakeStore(), client: client, cache: cache, base: 'https://api.test/v1', token: () => 't');
      await expectLater(api.get('/devices'), throwsA(isA<ApiException>().having((e) => e.signedOut, 'signedOut', isTrue)));
      await Future<void>.delayed(Duration.zero);
      expect(revoked, 1);
      await api.get('/life/day');
      expect(api.freshness.value.stale, isFalse);
      status = 503;
      expect(await api.get('/life/day'), {'day': '2026-11-30'});
      expect(api.freshness.value.reason, 'SERVER');
      expect(api.freshness.value.savedAt, DateTime(2026, 11, 30, 7, 30));
      status = 401;
      await expectLater(api.get('/life/day'), throwsA(isA<ApiException>().having((e) => e.signedOut, 'signedOut', isTrue)));
    });

    test('error messages: offline, server, signed out each have their own words', () {
      expect(describeError(ApiException('OFFLINE', ''), what: 'lịch').title, 'Không có kết nối mạng');
      expect(describeError(ApiException('SERVER', '', status: 503)).title, 'Máy chủ đang gặp sự cố');
      expect(describeError(ApiException('UNAUTHENTICATED', '', status: 401)).title, 'Phiên đăng nhập đã hết hạn');
    });

    testWidgets('settings: MoMa grouping, lock and devices entries, sign-out asks first', (t) async {
      tall(t);
      final owner = FakeOwner();
      final server = FakeServer();
      server.routes['GET /profile'] = (_) => {'display_name': 'Sâm', 'version': 1};
      await t.pumpWidget(ProviderScope(
        overrides: [
          limaApiProvider.overrideWithValue(server.api(cache: MemCache())),
          ownerAccountProvider.overrideWithValue(owner),
          appVersionProvider.overrideWith((_) async => (name: '1.0.0', build: 1)),
        ],
        child: MaterialApp(theme: buildLimaTheme(), home: const SettingsPage()),
      ));
      await t.pumpAndSettle();
      expect(find.text('Sâm'), findsOneWidget);
      expect(find.text('Dữ liệu'), findsOneWidget);
      expect(find.text('Ứng dụng'), findsOneWidget);
      expect(find.text('Khóa ứng dụng'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('settings-signout')), 300);
      expect(find.text('Thiết bị & bảo mật'), findsOneWidget);
      expect(find.text('Kiểm tra cập nhật'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('settings-signout')));
      await t.pumpAndSettle();
      expect(find.text('Đăng xuất?'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('lima-dialog-primary')));
      await t.pumpAndSettle();
      expect(owner.signOuts, 1);
    });

    testWidgets('devices: revoke another device with DEVICE_REVOKE', (t) async {
      tall(t);
      final server = FakeServer();
      Map? cmd;
      server.routes['GET /devices'] = (_) => [
            {'id': 'd1', 'label': 'LiMa', 'current': true, 'active': true, 'last_seen_at': '2026-11-30T00:30:00Z'},
            {'id': 'd2', 'label': 'Android', 'current': false, 'active': true, 'last_seen_at': '2026-11-29T00:30:00Z', 'version': 3},
          ];
      server.routes['POST /commands'] = (r) => cmd = jsonDecode(r.body) as Map;
      await t.pumpWidget(ProviderScope(
        overrides: [limaApiProvider.overrideWithValue(server.api(cache: MemCache()))],
        child: MaterialApp(theme: buildLimaTheme(), home: const DevicesPage()),
      ));
      await t.pumpAndSettle();
      expect(find.text('Thiết bị này\nDùng lần cuối 07:30 30/11/2026'), findsOneWidget);
      await t.tap(find.text('Thu hồi'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('lima-dialog-primary')));
      await t.pumpAndSettle();
      expect(cmd?['command_type'], 'DEVICE_REVOKE');
      expect((cmd?['payload'] as Map)['device_id'], 'd2');
    });
  });
}
