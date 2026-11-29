import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/core/api.dart';
import 'package:lima/features/home_widgets/bo_sync.dart';
import 'package:lima/features/home_widgets/widget_sync.dart';

import 'support.dart';

class FakeBoNative extends BoNative {
  FakeBoNative({this.isActive = true, this.last = 0});
  bool isActive;
  int last;
  final saved = <Map<String, Object?>>[];
  final hiddenFlags = <bool>[];
  @override
  Future<void> save(Map<String, Object?> payload) async => saved.add(payload);
  @override
  Future<void> setHidden(bool hidden) async => hiddenFlags.add(hidden);
  @override
  Future<bool> active() async => isActive;
  @override
  Future<int> lastFetch() async => last;
}

/// /companion/now answering per `app` query: status code + data.
LimaApi companionApi(Map<String, (int, Object?)> byApp, {List<http.Request>? log}) => LimaApi(
      FakeStore(),
      client: MockClient((req) async {
        log?.add(req);
        final r = byApp[req.url.queryParameters['app']];
        if (r == null) throw http.ClientException('offline');
        final body = r.$1 == 200 ? {'data': r.$2} : {'error': {'code': r.$1 == 404 ? 'NOT_FOUND' : 'VALIDATION_FAILED', 'message': 'x'}};
        return http.Response.bytes(utf8.encode(jsonEncode(body)), r.$1, headers: {'content-type': 'application/json'});
      }),
      base: 'https://api.test/v1',
      token: () => 't',
    );

const _now = {
  'enabled': true,
  'domain': 'money',
  'rule': 'meal_breakfast',
  'line': 'Sáng nay bạn ăn gì?\nChạm một cái là mình ghi liền.',
  'lines': ['Sáng nay bạn ăn gì?', 'Chạm một cái là mình ghi liền.'],
  'mood_state': 'curious',
  'quick_replies': [
    {'label': 'Bánh mì 20.000 ₫', 'action': {'type': 'routine_record', 'meal': 'breakfast', 'key': 'banh mi'}},
    {'label': 'Lẩu 350.000 ₫', 'action': {'type': 'routine_record', 'meal': 'breakfast', 'key': 'lau'}, 'confirm': true},
    {'label': 'Không ghi bữa này', 'action': {'type': 'meal_skip', 'meal': 'breakfast'}},
    {'label': 'Thừa', 'action': {'type': 'open', 'screen': 'budgets'}},
  ],
};

void main() {
  group('quiet hours and local lines', () {
    test('23:00 - 06:59 is quiet, 07:00 and 22:59 are not', () {
      expect(boQuiet(DateTime(2026, 11, 29, 23)), isTrue);
      expect(boQuiet(DateTime(2026, 11, 29, 3, 30)), isTrue);
      expect(boQuiet(DateTime(2026, 11, 29, 6, 59)), isTrue);
      expect(boQuiet(DateTime(2026, 11, 29, 7)), isFalse);
      expect(boQuiet(DateTime(2026, 11, 29, 22, 59)), isFalse);
    });

    test('fallback by time of day: wave in the morning, talking at noon and evening, sleepy at night', () {
      final m = boFallback(DateTime(2026, 11, 29, 8));
      expect(m['state'], 'wave');
      expect((m['lines'] as List).first, 'Chào buổi sáng!');
      final noon = boFallback(DateTime(2026, 11, 29, 12));
      expect(noon['state'], 'talking');
      expect((noon['chips'] as List).first, containsPair('route', 'moma:quick-entry'));
      final evening = boFallback(DateTime(2026, 11, 29, 20));
      expect((evening['lines'] as List).first, 'Hôm nay của bạn thế nào?');
      final night = boFallback(DateTime(2026, 11, 29, 23, 30));
      expect(night['state'], 'sleepy');
      expect(night['chips'], isEmpty, reason: 'no actions during quiet hours');
    });

    test('every local line is one fact per line, no "·"', () {
      for (var h = 0; h < 24; h++) {
        for (final l in boFallback(DateTime(2026, 11, 29, h))['lines'] as List) {
          expect('$l', isNot(contains('·')));
          expect('$l', isNot(contains('\n')));
        }
      }
    });
  });

  group('mapping /companion/now to the widget copy', () {
    final at = DateTime(2026, 11, 29, 8, 10);

    test('money line: emerald domain, lines kept on their own rows, up to 3 chips', () {
      final p = boPayload(_now, now: at, hidden: false);
      expect(p['domain'], 'money');
      expect(p['state'], 'curious');
      expect(p['lines'], ['Sáng nay bạn ăn gì?', 'Chạm một cái là mình ghi liền.']);
      expect(p['route'], 'moma:ai');
      final chips = (p['chips'] as List).cast<Map>();
      expect(chips, hasLength(3));
      expect(chips[0]['kind'], 'post');
      expect(chips[0]['action'], {'type': 'routine_record', 'meal': 'breakfast', 'key': 'banh mi'});
      expect(chips[1]['kind'], 'app', reason: 'a reply that needs confirmation opens the chat instead');
      expect(chips[1]['route'], 'moma:ai');
      expect(chips[2]['kind'], 'post');
      expect(p['fetched'], at.millisecondsSinceEpoch);
    });

    test('life line without domain (app=lima fallback), thinking becomes talking, line split', () {
      final p = boPayload({'line': 'Tiếp theo: Họp nhóm\n09:00 - 10:00\nNhớ mang laptop\nThừa', 'mood_state': 'thinking'}, now: at, hidden: false);
      expect(p['domain'], 'life');
      expect(p['state'], 'talking');
      expect(p['lines'], ['Tiếp theo: Họp nhóm', '09:00 - 10:00', 'Nhớ mang laptop']);
      expect(p['route'], '/bo');
    });

    test('chips: open screens map to the right app, chat / vent / dismiss, unknown dropped', () {
      expect(boChip({'label': 'Ngân sách', 'action': {'type': 'open', 'screen': 'budgets'}}, 'life'), containsPair('route', 'moma:planning'));
      expect(boChip({'label': 'Thói quen', 'action': {'type': 'open', 'screen': 'habits'}}, 'money'), containsPair('route', '/habits'));
      expect(boChip({'label': 'Hỏi Bơ', 'action': {'type': 'chat', 'prefill': ''}}, 'life'), containsPair('route', '/bo'));
      expect(boChip({'label': 'Tâm sự', 'action': {'type': 'vent'}}, 'money'), containsPair('route', '/bo'));
      expect(boChip({'label': 'Để sau', 'action': {'type': 'dismiss'}}, 'life'), containsPair('kind', 'dismiss'));
      expect(boChip({'label': 'Xóa hết', 'action': {'type': 'delete_all'}}, 'life'), isNull);
      expect(boChip({'label': '', 'action': {'type': 'dismiss'}}, 'life'), isNull);
    });

    test('chip labels are never cut: up to 18 characters kept, longer ones lose the trailing amount', () {
      expect(boChipLabel('Bánh mì 20.000 ₫'), 'Bánh mì 20.000 ₫');
      expect(boChipLabel('Cơm tấm sườn bì 45.000 ₫'), 'Cơm tấm sườn bì');
      expect(boChipLabel('Phở bò tái nạm gầu - 65.000 ₫'), 'Phở bò tái nạm gầu');
      expect(boChipLabel('Một nhãn rất dài không có số tiền'), 'Một nhãn rất dài không có số tiền');
      for (final q in _now['quick_replies'] as List) {
        final c = boChip(q, 'money');
        if (c != null) expect('${c['label']}', isNot(contains('…')));
      }
    });

    test('unknown mood state falls back to idle', () {
      expect(boPayload({'lines': ['Chào'], 'mood_state': 'dancing'}, now: at, hidden: false)['state'], 'idle');
    });
  });

  group('what the widget shows', () {
    final at = DateTime(2026, 11, 29, 9);
    final copy = boPayload(_now, now: at, hidden: false);

    test('fresh copy is shown; older than 90 minutes falls back to the local line', () {
      expect(boView(copy, at.add(const Duration(minutes: 30)))['lines'], copy['lines']);
      expect(boView(copy, at.add(const Duration(minutes: 91)))['lines'], boFallback(at)['lines']);
      expect(boView(null, at)['state'], 'wave');
    });

    test('lock or "Ẩn chi tiết" on: only "Mở LiMa để xem", no actions', () {
      final v = boView(boPayload(_now, now: at, hidden: true), at);
      expect(v['lines'], ['Mở LiMa để xem']);
      expect(v['chips'], isEmpty);
    });

    test('quiet hours win over everything: sleepy, no actions', () {
      final night = DateTime(2026, 11, 29, 23, 15);
      final v = boView(boPayload(_now, now: night, hidden: false), night);
      expect(v['state'], 'sleepy');
      expect(v['chips'], isEmpty);
    });
  });

  group('BoSync', () {
    test('app=all first', () async {
      final log = <http.Request>[];
      final native = FakeBoNative();
      final ok = await BoSync(companionApi({'all': (200, _now)}, log: log), native: native, hidden: () async => false).refresh(force: true);
      expect(ok, isTrue);
      expect(log.single.url.queryParameters['app'], 'all');
      expect(native.saved.single['domain'], 'money');
      expect(native.hiddenFlags, [false]);
    });

    test('app=all not deployed (400 / 404) → app=lima', () async {
      for (final code in [400, 404]) {
        final log = <http.Request>[];
        final native = FakeBoNative();
        final ok = await BoSync(
          companionApi({'all': (code, null), 'lima': (200, {'lines': ['Chào buổi sáng!'], 'mood_state': 'wave'})}, log: log),
          native: native,
          hidden: () async => false,
        ).refresh(force: true);
        expect(ok, isTrue);
        expect([for (final r in log) r.url.queryParameters['app']], ['all', 'lima']);
        expect(native.saved.single['domain'], 'life');
      }
    });

    test('offline: nothing pushed (the widget keeps its local line), hidden flag still pushed', () async {
      final native = FakeBoNative();
      final ok = await BoSync(companionApi({}), native: native, hidden: () async => true).refresh(force: true);
      expect(ok, isFalse);
      expect(native.saved, isEmpty);
      expect(native.hiddenFlags, [true]);
    });

    test('no Bơ widget or bubble: no request; app open within 15 minutes: no request', () async {
      final log = <http.Request>[];
      await BoSync(companionApi({'all': (200, _now)}, log: log), native: FakeBoNative(isActive: false), hidden: () async => false).refresh(force: true);
      final at = DateTime(2026, 11, 29, 9);
      await BoSync(
        companionApi({'all': (200, _now)}, log: log),
        native: FakeBoNative(last: at.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch),
        hidden: () async => false,
        clock: () => at,
      ).refresh();
      expect(log, isEmpty);
    });
  });

  group('quick replies from the widget', () {
    test('bo_reply posts /companion/reply with the domain\'s app and shows Bơ\'s answer', () async {
      final server = FakeServer();
      Map? body;
      server.routes['POST /companion/reply'] = (r) {
        body = jsonDecode(r.body) as Map;
        return {'applied': true, 'line': 'Đã ghi Bánh mì 20.000 ₫.\nNgon miệng nha!', 'mood_state': 'proud', 'quick_replies': []};
      };
      final answers = <(Map, String)>[];
      final ok = await applyWidgetAction(
        server.api(),
        {'id': 'a1', 'type': 'bo_reply', 'ref': 'money', 'value': 0, 'at': 0, 'action': jsonEncode({'type': 'routine_record', 'meal': 'breakfast', 'key': 'banh mi'})},
        onBo: (r, d) async => answers.add((r, d)),
      );
      expect(ok, isTrue);
      expect(body, {'app': 'moma', 'action': {'type': 'routine_record', 'meal': 'breakfast', 'key': 'banh mi'}, 'confirmed': false});
      expect(answers.single.$2, 'money');
      final shown = boReplyPayload(answers.single.$1, 'money', now: DateTime(2026, 11, 29, 8), hidden: false)!;
      expect(shown['lines'], ['Đã ghi Bánh mì 20.000 ₫.', 'Ngon miệng nha!']);
      expect(shown['state'], 'proud');
    });

    test('offline reply goes to the outbox; a forbidden action type is dropped without a request', () async {
      final server = FakeServer()..offline = true;
      final cache = MemCache();
      final ok = await applyWidgetAction(
        server.api(cache: cache),
        {'id': 'a2', 'type': 'bo_reply', 'ref': 'life', 'action': jsonEncode({'type': 'mood_log', 'mood': 4})},
      );
      expect(ok, isTrue);
      expect(cache.queue.single.path, '/companion/reply');
      server.offline = false;
      final before = server.requests.length;
      expect(await applyWidgetAction(server.api(), {'id': 'a3', 'type': 'bo_reply', 'ref': 'life', 'action': jsonEncode({'type': 'delete_account'})}), isTrue);
      expect(server.requests.length, before);
    });

    test('needs_confirm: ask in the chat instead of acting', () {
      final p = boReplyPayload({'applied': false, 'needs_confirm': true, 'confirm_text': 'Ghi Lẩu 350.000 ₫?'}, 'money', now: DateTime(2026, 11, 29, 12), hidden: false)!;
      expect(p['lines'], ['Ghi Lẩu 350.000 ₫?', 'Mở để xác nhận nhé.']);
      expect(((p['chips'] as List).single as Map)['route'], 'moma:ai');
      expect(boReplyPayload({'queued': true}, 'life', now: DateTime(2026, 11, 29, 12), hidden: false), isNull);
    });
  });
}
