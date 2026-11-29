import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/today/today_page.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

Map<String, dynamic> _ev(String id, String title, String kind, DateTime s, DateTime e, {String status = 'PLANNED'}) =>
    {'id': id, 'title': title, 'kind': kind, 'start_at': s.toUtc().toIso8601String(), 'end_at': e.toUtc().toIso8601String(), 'status': status, 'source': 'TEMPLATE', 'version': 1};

void main() {
  group('offline-first client', () {
    test('reads fall back to the last saved copy; writes queue offline and replay in order', () async {
      final server = FakeServer();
      final cache = MemCache();
      server.routes['GET /life/tasks'] = (_) => [{'id': 't1', 'title': 'Nộp báo cáo'}];
      final api = server.api(cache: cache);
      expect(await api.get('/life/tasks'), isA<List>());
      server.offline = true;
      expect((await api.get('/life/tasks') as List).single['title'], 'Nộp báo cáo');
      expect(await api.post('/life/log', {'id': 'l1', 'text': '12h ăn cơm'}), {'queued': true});
      expect(await api.post('/life/log', {'id': 'l2', 'text': '13h làm việc'}), {'queued': true});
      expect(cache.queue, hasLength(2));
      server.offline = false;
      final posted = <String>[];
      server.routes['POST /life/log'] = (r) {
        posted.add((jsonDecode(r.body) as Map)['id'] as String);
        return {'ok': true};
      };
      expect(await api.flush(), 2);
      expect(posted, ['l1', 'l2']);
      expect(cache.queue, isEmpty);
    });
    test('server errors keep their Vietnamese message; offline without a copy is OFFLINE', () async {
      final server = FakeServer();
      final api = server.api(cache: MemCache());
      await expectLater(api.get('/life/unknown'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'NOT_FOUND')));
      server.offline = true;
      await expectLater(api.get('/life/day'), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', true)));
    });
  });

  testWidgets('Hôm nay: next block, timeline lines, conflict proposal, quick log posts to /life/log', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1600 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 30, 10, 0);
    final server = FakeServer();
    Map<String, dynamic>? moved;
    server.routes['GET /life/day'] = (_) => {
          'day': '2026-11-30',
          'events': [
            _ev('e1', 'Làm việc', 'WORK', DateTime(2026, 11, 30, 8), DateTime(2026, 11, 30, 12)),
            _ev('e2', 'Học tiếng Anh', 'STUDY', DateTime(2026, 11, 30, 19), DateTime(2026, 11, 30, 20)),
            _ev('e3', 'Ăn sáng', 'MEAL', DateTime(2026, 11, 30, 7), DateTime(2026, 11, 30, 7, 30), status: 'DONE'),
          ],
          'habits': [{'id': 'h1', 'name': 'Uống nước', 'kind': 'OTHER', 'target': 8, 'period': 'DAY', 'today': 3, 'streak': 4}],
          'tasks': [],
          'conflicts': [
            {'kind': 'OVERLAP', 'message': 'Lớp IELTS 19:00 - 21:00 trùng Họp 19:30 - 20:30', 'proposal': {'event_id': 'm2', 'start_at': '2026-11-30T14:00:00Z', 'end_at': '2026-11-30T15:00:00Z', 'label': 'Dời Họp sang 21:00'}},
          ],
          'free': [],
          'reminders': [],
          'wake': '06:30',
          'sleep': '23:00',
        };
    server.routes['POST /life/events'] = (r) => moved = (jsonDecode(r.body) as Map).cast<String, dynamic>();
    await tester.pumpWidget(ProviderScope(
      overrides: [limaApiProvider.overrideWithValue(server.api(cache: MemCache()))],
      child: MaterialApp(theme: buildLimaTheme(), home: Scaffold(body: TodayPage(now: now))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Chào buổi sáng'), findsOneWidget);
    expect(find.text('Thứ Hai, 30 tháng 11'), findsOneWidget);
    expect(find.text('Tiếp theo'), findsOneWidget);
    expect(find.text('Làm việc'), findsWidgets);
    expect(find.text('Đang diễn ra - còn 2 giờ'), findsOneWidget); // live block: one fact per line
    expect(find.text('19:00 - 20:00'), findsWidgets);
    expect(find.text('Uống nước'), findsOneWidget); // habit row: name, then progress
    expect(find.text('3/8'), findsOneWidget);
    await tester.tap(find.text('Dời'));
    await tester.pumpAndSettle();
    expect(moved, {'id': 'm2', 'start_at': '2026-11-30T14:00:00Z', 'end_at': '2026-11-30T15:00:00Z'});
  });
}
