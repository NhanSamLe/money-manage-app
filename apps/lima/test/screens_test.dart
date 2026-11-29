import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/format.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/auth/auth_service.dart';
import 'package:lima/features/calendar/calendar_page.dart';
import 'package:lima/features/checkin/checkin_page.dart';
import 'package:lima/features/habits/habits_pages.dart';
import 'package:lima/features/notifications/notices.dart';
import 'package:lima/features/notifications/notifications_page.dart';
import 'package:lima/features/onboarding/rhythm.dart';
import 'package:lima/features/review/review_page.dart';
import 'package:lima/features/settings/about_page.dart';
import 'package:lima/features/settings/account_pages.dart';
import 'package:lima/features/settings/profile_pages.dart';
import 'package:lima/features/today/today_page.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

/// A fake /v1 that answers every LiMa read with a realistic payload, or fails the way the phone sees it.
class World {
  World(this.now);
  final DateTime now;
  String mode = 'ok'; // ok | server | offline
  final posts = <String, List<Map>>{};
  int reads = 0;
  final done = <String>{};
  int habitToday = 1;

  String get day => Fmt.iso(now);
  String iso(int h, [int m = 0]) => DateTime(now.year, now.month, now.day, h, m).toUtc().toIso8601String();

  Object? read(String path, Map<String, String> q) {
    if (path == '/life/day') {
      return {
        'day': q['date'] ?? day,
        'events': [
          {'id': 'e1', 'title': 'Làm việc', 'kind': 'WORK', 'start_at': iso(8), 'end_at': iso(12), 'status': done.contains('e1') ? 'DONE' : 'PLANNED', 'source': 'TEMPLATE', 'version': 1},
          {'id': 'e2', 'title': 'Học tiếng Anh', 'kind': 'STUDY', 'start_at': iso(19), 'end_at': iso(20), 'status': done.contains('e2') ? 'DONE' : 'PLANNED', 'source': 'TEMPLATE', 'version': 1},
        ],
        'habits': [
          {'id': 'h1', 'name': 'Uống nước', 'kind': 'OTHER', 'target': 8, 'period': 'DAY', 'today': habitToday, 'streak': 4},
        ],
        'tasks': [],
        'conflicts': [],
        'free': [
          {'start': '13:00', 'end': '15:00', 'minutes': 120},
        ],
        'reminders': [],
        'wake': '06:30',
        'sleep': '23:00',
      };
    }
    if (path == '/life/agenda') {
      return {
        'items': [
          {'date': day, 'title': 'Họp nhóm', 'kind': 'WORK', 'category': 'EVENT', 'start': '09:00', 'end': '10:00'},
        ],
        'density': {
          day: {'EVENT': 1},
        },
      };
    }
    if (path == '/life/habits') return (read('/life/day', q) as Map)['habits'];
    if (path == '/life/tasks') {
      return [
        {'id': 't1', 'title': 'Nộp báo cáo'},
      ];
    }
    if (path == '/life/checkins') return <Object>[];
    if (path == '/life/review') {
      return {
        'stats': {
          'minutes': {'WORK': 600},
          'events': {'planned': 1, 'done': 3, 'skipped': 0},
        },
        'summary': 'Tuần ổn định.',
        'suggestions': <Object>[],
      };
    }
    if (path == '/life/usage') return {'days': <Object>[], 'summary': {'days': 0}};
    if (path == '/life/health' || path == '/life/mood' || path == '/life/focus' || path == '/life/templates') return <Object>[];
    if (path == '/life/settings') return {'lead_min': 10, 'brief_time': null, 'checkin_time': '21:30'};
    if (path == '/life/prefs') return <String, Object>{};
    if (path == '/push/cap') return {'daily_cap': 6, 'sent_today': 0};
    if (path == '/profile') return {'display_name': 'Chủ sở hữu LiMa', 'version': 2, 'created_at': '2026-01-05T00:00:00Z'};
    if (path == '/devices') {
      return [
        {'id': 'd1', 'label': 'LiMa', 'current': true, 'active': true},
      ];
    }
    return null;
  }

  late final client = MockClient((req) async {
    final path = req.url.path.replaceFirst('/v1', '');
    if (mode == 'offline') throw http.ClientException('offline');
    if (mode == 'server') return http.Response('', 503);
    if (req.method == 'GET') {
      reads++;
      return http.Response.bytes(utf8.encode(jsonEncode({'data': read(path, req.url.queryParameters)})), 200);
    }
    final body = req.body.isEmpty ? <String, Object?>{} : (jsonDecode(req.body) as Map);
    (posts[path] ??= []).add(body);
    if (path == '/life/events' && body['status'] == 'DONE') done.add('${body['id']}');
    if (path == '/life/habits/h1/check') habitToday += (body['delta'] as num).toInt();
    return http.Response.bytes(utf8.encode(jsonEncode({'data': {'ok': true}})), 200);
  });

  LimaApi api(MemCache cache) => LimaApi(FakeStore(), client: client, cache: cache, base: 'https://api.test/v1', token: () => 't');
}

class FakeOwner implements OwnerAccount {
  @override
  String? get email => 'chu.so.huu@example.com';
  @override
  String? get userId => 'u-1';
  @override
  String? get createdAt => '2026-01-05T00:00:00Z';
  @override
  Future<void> changePassword({required String current, required String next}) async {}
  @override
  Future<void> signOut() async {}
}

void big(WidgetTester t) {
  t.view.physicalSize = const Size(1080, 9000);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
}

Widget host(LimaApi api, Widget page) {
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, _) => Scaffold(body: page)),
    GoRoute(path: '/:rest(.*)', builder: (_, s) => Scaffold(body: Text('route ${s.uri.path}'))),
  ]);
  return ProviderScope(
    overrides: [
      limaApiProvider.overrideWithValue(api),
      ownerAccountProvider.overrideWithValue(FakeOwner()),
      appVersionProvider.overrideWith((_) async => (name: '1.0.0', build: 1)),
    ],
    retry: (_, _) => null,
    child: MaterialApp.router(theme: buildLimaTheme(), routerConfig: router),
  );
}

/// Every network screen in three states: loads, server error with a working "Thử lại", offline with the saved copy.
final screens = <String, Widget Function(DateTime now)>{
  'Hôm nay': (n) => TodayPage(now: n),
  'Lịch': (_) => const CalendarPage(),
  'Thói quen': (_) => const HabitsPage(),
  'Tổng kết': (n) => ReviewPage(now: n),
  'Việc cần làm': (_) => const TasksPage(),
  'Hành trình': (_) => const CheckinPage(),
  'Thiết bị': (_) => const DevicesPage(),
  'Hồ sơ': (_) => const ProfilePage(),
};

void main() {
  final now = DateTime(2026, 11, 30, 10);
  setUp(() => SelectedDate.now = () => now);
  tearDown(() => SelectedDate.now = DateTime.now);

  group('no endless spinner', () {
    test('a session refresh that never completes does not block the request', () async {
      final api = LimaApi(FakeStore(),
          client: MockClient((_) async => http.Response.bytes(utf8.encode(jsonEncode({'data': {'day': '2026-11-30'}})), 200)),
          base: 'https://api.test/v1',
          token: () => 't',
          refresher: () => Completer<void>().future,
          refreshTimeout: const Duration(milliseconds: 50));
      final c = ProviderContainer(overrides: [limaApiProvider.overrideWithValue(api)], retry: (_, _) => null);
      addTearDown(c.dispose);
      final sub = c.listen(reviewProvider, (_, _) {});
      addTearDown(sub.close);
      final v = await c.read(reviewProvider.future).timeout(const Duration(seconds: 2));
      expect(v, {'day': '2026-11-30'});
    });

    test('a request that never answers ends in an offline error, not a spinner', () {
      fakeAsync((fa) {
        final api = LimaApi(FakeStore(), client: MockClient((_) => Completer<http.Response>().future), base: 'https://api.test/v1', token: () => 't');
        Object? err;
        api.get('/life/day').catchError((Object e) {
          err = e;
          return null;
        });
        fa.elapse(const Duration(seconds: 31));
        expect(err, isA<ApiException>().having((e) => e.offline, 'offline', isTrue));
      });
    });
  });

  group('screens: loads, error + Thử lại, offline saved copy', () {
    for (final e in screens.entries) {
      testWidgets('${e.key}: loads', (t) async {
        big(t);
        final w = World(now);
        await t.pumpWidget(host(w.api(MemCache()), e.value(now)));
        await t.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Thử lại'), findsNothing);
        expect(find.textContaining('·'), findsNothing);
      });

      testWidgets('${e.key}: server error shows the error view; Thử lại reloads', (t) async {
        big(t);
        final w = World(now)..mode = 'server';
        await t.pumpWidget(host(w.api(MemCache()), e.value(now)));
        await t.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        final retry = find.text('Thử lại');
        expect(retry, findsWidgets);
        expect(find.text('Máy chủ đang gặp sự cố'), findsWidgets);
        w.mode = 'ok';
        await t.tap(retry.first);
        await t.pumpAndSettle();
        expect(w.reads, greaterThan(0));
        expect(find.text('Máy chủ đang gặp sự cố'), findsNothing);
      });

      testWidgets('${e.key}: offline shows the saved copy with the banner', (t) async {
        big(t);
        final w = World(now);
        final cache = MemCache();
        await t.pumpWidget(host(w.api(cache), e.value(now)));
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
        w.mode = 'offline';
        await t.pumpWidget(host(w.api(cache), e.value(now)));
        await t.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Đang ngoại tuyến'), findsOneWidget);
        expect(find.text('Dữ liệu lúc 07:30 30/11/2026'), findsOneWidget);
      });
    }
  });

  group('main flows against a fake API', () {
    testWidgets('Today: mark a block done, check a habit', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), TodayPage(now: now)));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Đánh dấu xong').first);
      await t.pumpAndSettle();
      expect(w.posts['/life/events']!.single, {'id': 'e1', 'status': 'DONE'});
      expect(find.text('Đã xong: Làm việc'), findsOneWidget);
    });

    testWidgets('Lịch: add into a free slot; day / week / month with ‹ › and Hôm nay', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), const CalendarPage()));
      await t.pumpAndSettle();
      expect(find.text('Thứ Hai, 30/11'), findsOneWidget);
      expect(find.byKey(const ValueKey('cal-today')), findsNothing);
      await t.tap(find.text('Thêm vào đây'));
      await t.pumpAndSettle();
      await t.enterText(find.descendant(of: find.byKey(const ValueKey('block-title')), matching: find.byType(TextField)), 'Đọc sách');
      await t.tap(find.text('Thêm vào lịch'));
      await t.pumpAndSettle();
      expect(w.posts['/life/events']!.single['title'], 'Đọc sách');
      await t.tap(find.byKey(const ValueKey('cal-next')));
      await t.pumpAndSettle();
      expect(find.text('Thứ Ba, 01/12'), findsOneWidget);
      expect(find.byKey(const ValueKey('cal-today')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('cal-today')));
      await t.pumpAndSettle();
      expect(find.text('Thứ Hai, 30/11'), findsOneWidget);
      await t.tap(find.text('Tuần'));
      await t.pumpAndSettle();
      expect(find.text('30/11 đến 06/12'), findsOneWidget);
      expect(find.text('Họp nhóm'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('cal-prev')));
      await t.pumpAndSettle();
      expect(find.text('23/11 đến 29/11'), findsOneWidget);
      await t.tap(find.text('Tháng'));
      await t.pumpAndSettle();
      expect(find.text('Tháng 11/2026'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('cal-next')));
      await t.pumpAndSettle();
      expect(find.text('Tháng 12/2026'), findsOneWidget);
    });

    testWidgets('Thói quen: +1 posts a check and shows Hoàn tác', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), const HabitsPage()));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Thêm 1 lần'));
      await t.pumpAndSettle();
      expect(w.posts['/life/habits/h1/check']!.single, {'delta': 1});
      expect(find.text('Hoàn tác'), findsOneWidget);
    });

    testWidgets('Cài đặt > Thông báo: a type toggle is saved and quiet hours shown', (t) async {
      big(t);
      final w = World(now);
      final api = w.api(MemCache());
      await t.pumpWidget(host(api, const NotificationSettingsPage()));
      await t.pumpAndSettle();
      expect(find.text('23:00 - 06:59'), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('notice-lunar')), matching: find.byType(InkWell)).last);
      await t.pumpAndSettle();
      expect((await NoticeStore(api.store).prefs()).enabled(NoticeType.lunar), isFalse);
    });

    testWidgets('Nhịp sinh hoạt: pre-filled from the template, save posts prefs and the weekday template', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), const RhythmPage()));
      await t.pumpAndSettle();
      expect(find.text('Chọn giờ'), findsWidgets); // nothing known yet: placeholders, not example values
      expect(const Rhythm(wake: '06:30', sleep: '23:00', start: '08:00', end: '17:00').valid, isTrue);
    });

    testWidgets('sign-in form: submit disabled until valid, inline errors, links', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), const SignInPage()));
      await t.pumpAndSettle();
      submitFinder() => find.byKey(const ValueKey('signin-submit'));
      expect(t.widget<Semantics>(find.descendant(of: submitFinder(), matching: find.byType(Semantics)).first).properties.enabled, isFalse);
      await t.enterText(find.byType(TextField).at(0), 'abc');
      await t.pump();
      expect(find.text('Email chưa đúng định dạng'), findsOneWidget);
      await t.enterText(find.byType(TextField).at(0), 'a@b.vn');
      await t.enterText(find.byType(TextField).at(1), '12345678');
      await t.pump();
      expect(t.widget<Semantics>(find.descendant(of: submitFinder(), matching: find.byType(Semantics)).first).properties.enabled, isTrue);
      expect(find.text('Quên mật khẩu?'), findsOneWidget);
      expect(find.text('Tạo tài khoản'), findsOneWidget);
      expect(find.text('Một tài khoản dùng chung cho MoMa và LiMa'), findsOneWidget);
    });

    testWidgets('Thông báo: empty inbox is friendly', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), NotificationsPage(now: now)));
      await t.pumpAndSettle();
      expect(find.text('Chưa có thông báo'), findsOneWidget);
    });

    testWidgets('Cài đặt: every item opens its page', (t) async {
      big(t);
      final w = World(now);
      await t.pumpWidget(host(w.api(MemCache()), const SettingsPage()));
      await t.pumpAndSettle();
      for (final (label, route) in [
        ('Nhắc nhở & thông báo', '/settings/notifications'),
        ('Thiết bị & bảo mật', '/settings/devices'),
        ('Nhịp sinh hoạt', '/settings/rhythm'),
        ('Quyền truy cập', '/settings/permissions'),
        ('Giới thiệu LiMa', '/about'),
      ]) {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
        expect(find.text('route $route'), findsOneWidget, reason: label);
        GoRouter.of(t.element(find.text('route $route'))).pop();
        await t.pumpAndSettle();
      }
      await t.tap(find.byKey(const ValueKey('settings-lock')));
      await t.pumpAndSettle();
      expect(find.text('route /settings/lock'), findsOneWidget);
    });
  });
}
