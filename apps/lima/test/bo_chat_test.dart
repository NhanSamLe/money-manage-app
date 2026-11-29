import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/core/api.dart';
import 'package:lima/features/home_widgets/bo_chat.dart';

import 'support.dart';

/// [reply] answers one request: status + data. null = no network.
({LimaApi api, List<http.Request> log}) _api((int, Object?)? Function(http.Request) reply) {
  final log = <http.Request>[];
  final api = LimaApi(
    FakeStore(),
    client: MockClient((req) async {
      log.add(req);
      final r = reply(req);
      if (r == null) throw http.ClientException('offline');
      final body = r.$1 == 200 ? {'data': r.$2} : {'error': {'code': r.$2, 'message': 'x'}};
      return http.Response.bytes(utf8.encode(jsonEncode(body)), r.$1, headers: {'content-type': 'application/json'});
    }),
    base: 'https://api.test/v1',
    token: () => 't',
  );
  return (api: api, log: log);
}

BoChatSession _session(LimaApi api, {bool hidden = false, bool signedIn = true}) =>
    BoChatSession(api, signedIn: () => signedIn, hidden: () async => hidden, clock: () => DateTime(2026, 11, 29, 12));

List<String> _texts(Map<String, Object?> a) => [for (final b in a['blocks'] as List) '${(b as Map)['text'] ?? b['label']}'];
List<Map> _chips(Map<String, Object?> a) => [for (final c in a['chips'] as List) c as Map];
Map _body(http.Request r) => jsonDecode(r.body) as Map;

const _lunch = {'type': 'routine_record', 'meal': 'lunch', 'key': 'lau'};

void main() {
  group('privacy gate', () {
    test('"Ẩn chi tiết": chatting still works, stored data is not shown; signed out sends nothing', () async {
      final t = _api((_) => (200, {'type': 'reply', 'reply': 'Chào bạn'}));
      final hidden = _session(t.api, hidden: true);
      expect(_texts(await hidden.today()), boLockedLines);
      expect(t.log, isEmpty);
      expect((await hidden.send('chào'))['kind'], 'reply');
      expect(t.log, hasLength(1));
      final out = await _session(t.api, signedIn: false).send('chào');
      expect(out['kind'], 'signed_out');
      expect(t.log, hasLength(1));
    });
  });

  group('send', () {
    test('posts to /companion/chat with bounded history; citations become source lines, cautions shown', () async {
      final t = _api((_) => (200, {
            'type': 'reply',
            'reply': 'Thay nhớt mỗi 6.000 km [vehicle.oil].\nNhớ kiểm tra lốp.',
            'mood_state': 'talking',
            'citations': [{'id': 'vehicle.oil', 'publisher': 'Honda Việt Nam', 'caution': 'Hỏi thợ trước.'}],
          }));
      final s = _session(t.api);
      final a = await s.send('  bao lâu thay nhớt?  ');
      expect(_texts(a), ['Thay nhớt mỗi 6.000 km.', 'Nhớ kiểm tra lốp.', 'Nguồn: Honda Việt Nam', 'Hỏi thợ trước.']);
      expect(t.log.single.url.path, '/v1/companion/chat');
      expect(_body(t.log.single), {'app': 'lima', 'mode': 'chat', 'text': 'bao lâu thay nhớt?'});
      await s.send('a' * 4500);
      final b = _body(t.log.last);
      expect((b['text'] as String).length, 4000);
      expect(b['history'], hasLength(2));
      for (var i = 0; i < 22; i++) {
        await s.send('b' * 4400);
      }
      final h = _body(t.log.last)['history'] as List;
      expect(h, hasLength(40));
      expect(h.every((x) => ((x as Map)['text'] as String).length <= 4000), isTrue);
    });

    test('venting uses mode vent and never carries over into small talk', () async {
      final t = _api((_) => (200, {'type': 'reply', 'reply': 'Mình đang nghe nè.', 'mood_state': 'listening', 'summary_saved': true}));
      final s = _session(t.api);
      final a = await s.send('hôm nay mệt', vent: true);
      expect(_body(t.log.single)['mode'], 'vent');
      expect(a['state'], 'listening');
      expect(_texts(a).last, 'Bơ chỉ giữ một câu tóm tắt ngắn.');
      await s.send('mấy giờ rồi');
      expect(_body(t.log.last).containsKey('history'), isFalse);
    });

    test('offline: one friendly line, and the message is never queued', () async {
      final cache = MemCache();
      final api = LimaApi(FakeStore(), cache: cache, client: MockClient((_) async => throw http.ClientException('x')), base: 'https://api.test/v1', token: () => 't');
      final s = _session(api);
      final a = await s.send('tâm sự', vent: true);
      expect(a['kind'], 'offline');
      expect(a['state'], 'offline');
      expect(_texts(a), [boOfflineLine]);
      expect((await s.act(jsonEncode({'type': 'meal_skip', 'meal': 'lunch'}), 'money'))['kind'], 'offline');
      expect(await api.pendingCount(), 0);
      expect(s.history, isEmpty);
    });

    test('server errors become friendly lines', () async {
      for (final (status, code) in [(503, 'AI_UNAVAILABLE'), (429, 'RATE_LIMITED'), (400, 'VALIDATION_FAILED')]) {
        final t = _api((_) => (status, code));
        final a = await _session(t.api).send('chào');
        expect(a['kind'], 'error', reason: code);
      }
      final t = _api((_) => (401, 'UNAUTHENTICATED'));
      expect((await _session(t.api).send('chào'))['kind'], 'signed_out');
    });

    test('crisis card: fixed text, 115 first, hotlines with call buttons and source; not kept in history', () async {
      final t = _api((_) => (200, {
            'type': 'crisis',
            'crisis_card': {
              'title': 'Mình ở đây với bạn',
              'lines': ['Nghe bạn nói vậy, mình lo cho bạn lắm.'],
              'emergency': {'label': 'Nguy hiểm ngay lúc này: gọi cấp cứu 115', 'phone': '115'},
              'hotlines': [
                {'name': 'Đường dây Ngày Mai', 'phone': '0963061414', 'display': '096 306 1414', 'hours': 'T4 đến CN, 13:00 - 20:30', 'open_now': false, 'source': {'publisher': 'Find A Helpline', 'checked': '2026-11-29'}, 'verify': 'Nên gọi xác minh trước.'},
                {'name': 'Số lạ', 'phone': '*#06#'},
              ],
              'footer': 'Mình là trợ lý, không thay được chuyên gia.',
            },
          }));
      final s = _session(t.api);
      final a = await s.send('...', vent: true);
      expect(a['kind'], 'crisis');
      final calls = [for (final b in a['blocks'] as List) if ((b as Map)['type'] == 'call') b['phone']];
      expect(calls, ['115', '0963061414']);
      expect(_texts(a), containsAllInOrder(['Mình ở đây với bạn', 'Nguy hiểm ngay lúc này: gọi cấp cứu 115', 'Đường dây Ngày Mai', '096 306 1414', 'Ngoài giờ', 'Gọi Đường dây Ngày Mai', 'Nguồn: Find A Helpline', 'Kiểm tra ngày 29/11/2026', 'Nên gọi xác minh trước.']));
      expect(s.history, isEmpty);
    });
  });

  group('today and quick replies', () {
    test('shows the server lines and chips', () async {
      final t = _api((_) => (200, {
            'domain': 'money',
            'mood_state': 'curious',
            'lines': ['Trưa nay bạn ăn gì?'],
            'quick_replies': [
              {'label': 'Lẩu 350.000 ₫', 'action': _lunch},
              {'label': 'Xem ngân sách', 'action': {'type': 'open', 'screen': 'budgets'}},
              {'label': 'Tâm sự với Bơ', 'action': {'type': 'vent'}},
              {'label': 'Kể thêm', 'action': {'type': 'chat', 'prefill': 'Hôm nay '}},
              {'label': 'Lạ', 'action': {'type': 'delete_all'}},
            ],
          }));
      final a = await _session(t.api).today();
      expect(_texts(a), ['Trưa nay bạn ăn gì?']);
      expect(a['domain'], 'money');
      expect([for (final c in _chips(a)) c['kind']], ['act', 'open', 'vent', 'prefill']);
      expect(_chips(a)[0]['label'], 'Lẩu 350.000 ₫');
      expect(_chips(a)[1]['route'], 'moma:planning');
      expect(t.log.every((r) => r.method == 'GET'), isTrue, reason: 'reading never writes');
    });

    test('offline: the friendly line plus the local line for this time of day', () async {
      final t = _api((_) => null);
      final a = await _session(t.api).today();
      expect(a['kind'], 'offline');
      expect(_texts(a), [boOfflineLine, 'Trưa rồi, nghỉ tay chút nhé.', 'Nhớ ăn trưa và ghi chi tiêu.']);
    });

    test('a tap sends confirmed false; only "Có" sends confirmed true', () async {
      final t = _api((r) => _body(r)['confirmed'] == true
          ? (200, {'applied': true, 'line': 'Đã ghi Lẩu 350.000 ₫.\nNgon miệng nha!', 'mood_state': 'proud', 'quick_replies': []})
          : (200, {'applied': false, 'needs_confirm': true, 'confirm_text': 'Ghi Lẩu 350.000 ₫?'}));
      final s = _session(t.api);
      final ask = await s.act(jsonEncode(_lunch), 'money');
      expect(_body(t.log.single), {'app': 'moma', 'action': _lunch, 'confirmed': false});
      expect(_texts(ask), ['Ghi Lẩu 350.000 ₫?']);
      final yes = _chips(ask).first;
      expect([yes['label'], yes['confirmed']], ['Có', true]);
      final done = await s.act('${yes['action']}', 'money', confirmed: true);
      expect(_texts(done), ['Đã ghi Lẩu 350.000 ₫.', 'Ngon miệng nha!']);
      expect(t.log, hasLength(2));
    });

    test('a reply marked confirm is asked on the phone before anything is sent; other actions are refused', () async {
      final t = _api((_) => (200, {}));
      final s = _session(t.api);
      final ask = await s.act(jsonEncode(_lunch), 'money', ask: true, label: 'Lẩu');
      expect(_texts(ask), ['Xác nhận "Lẩu" nhé?']);
      expect((await s.act(jsonEncode({'type': 'delete_all'}), 'money', confirmed: true))['kind'], 'error');
      expect(t.log, isEmpty);
    });

    test('channel calls answer JSON and never throw', () async {
      final t = _api((_) => (200, {'type': 'reply', 'reply': 'Chào bạn'}));
      final s = _session(t.api);
      expect(jsonDecode(await s.handle(const MethodCall('send', {'text': 'chào'})))['kind'], 'reply');
      expect(jsonDecode(await s.handle(const MethodCall('nope')))['kind'], 'error');
      final broken = BoChatSession(t.api, signedIn: () => throw StateError('x'), hidden: () async => false);
      expect(jsonDecode(await broken.handle(const MethodCall('today')))['kind'], 'error');
    });

    test('clipping never splits a surrogate pair', () {
      expect(boClip('ab😀', 3), 'ab');
      expect(boClip('abc', 3), 'abc');
    });
  });

  group('native chat surface', () {
    String kt(String f) => File('android/app/src/main/kotlin/vn/lima/app/widgets/$f').readAsStringSync();
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

    test('dialog and recogniser screens are private and kept out of recents', () {
      for (final name in ['.widgets.BoChatActivity', '.widgets.BoVoiceActivity']) {
        final start = manifest.indexOf('android:name="$name"');
        expect(start, greaterThan(0), reason: name);
        final tag = manifest.substring(start, manifest.indexOf('/>', start));
        expect(tag, contains('android:exported="false"'), reason: name);
        expect(tag, contains('android:excludeFromRecents="true"'), reason: name);
        expect(tag, isNot(contains('showWhenLocked')), reason: name);
      }
      expect(manifest, isNot(contains('RECORD_AUDIO')), reason: 'the system recogniser records, not LiMa');
    });

    test('no logging, no token or network code natively, immutable PendingIntents', () {
      for (final f in ['BoChat.kt', 'BoChatView.kt', 'BoChatActivity.kt']) {
        final src = kt(f);
        for (final bad in ['Log.', 'println', 'FLAG_MUTABLE', 'HttpURLConnection', 'Authorization', 'SharedPreferences', 'showWhenLocked']) {
          expect(src, isNot(contains(bad)), reason: '$f: $bad');
        }
      }
      expect(kt('BoWidget.kt'), contains('BoLinks.chat(ctx, 8171)'), reason: 'the card opens the small chat, not LiMa');
      expect(kt('BoChatView.kt'), contains('"Nói thay vì gõ"'));
    });
  });
}
