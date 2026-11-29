import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/api_bases.dart' show classifyNetError;

import 'support.dart';

const _primary = 'https://primary.test/v1';
const _fallback = 'https://fallback.test/v1';

const _dns = SocketException("Failed host lookup: 'primary.test'", osError: OSError('No address associated with hostname', 7));

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

/// A fake network: `down` hosts throw their failure; everything else answers [answer].
class _Net {
  final down = <String, Object>{};
  final requests = <http.Request>[];
  http.Response Function(http.Request) answer = (_) => _json({'data': 'ok'});
  late final client = MockClient((req) async {
    requests.add(req);
    final f = down[req.url.host];
    if (f != null) throw f;
    return answer(req);
  });
  int hits(String host) => requests.where((r) => r.url.host == host).length;
}

void main() {
  late _Net net;
  late FakeStore store;
  late DateTime now;

  LimaApi api({String fallback = _fallback, LimaCache? cache}) =>
      LimaApi(store, client: net.client, cache: cache, base: _primary, fallback: fallback, token: () => 't', refresher: () async {}, clock: () => now);

  setUp(() {
    net = _Net();
    store = FakeStore();
    now = DateTime(2026, 11, 29, 8, 30);
  });

  test('primary DNS failure: the fallback answers, is remembered and stays active', () async {
    net.down['primary.test'] = _dns;
    final cache = MemCache();
    final a = api(cache: cache);
    expect(await a.get('/life/day'), 'ok');
    expect(a.bases.onFallback, isTrue);
    expect(a.bases.diag.value.lastError, NetFailure.dns);
    expect(a.bases.diag.value.lastOk, now);
    expect(a.freshness.value.stale, isFalse);
    expect(await store.read('api_active'), startsWith('fallback:'));
    // Saved copies keep the primary-based key, whichever server answered.
    expect(await cache.get('$_primary/life/day'), 'ok');

    expect(await a.get('/life/day'), 'ok');
    expect(net.hits('primary.test'), 1);
    expect(net.hits('fallback.test'), 2);
    expect(await api().bases.active(), _fallback); // a new process starts on the fallback
  });

  test('headers are identical on both bases; redirects are never followed', () async {
    net.down['primary.test'] = _dns;
    await api().command('PROFILE_UPDATE', {'a': 1});
    expect(net.requests, hasLength(2));
    expect(net.requests[1].headers, net.requests[0].headers);
    expect(net.requests[1].headers['authorization'], 'Bearer t');
    expect(net.requests[1].headers['idempotency-key'], isNotEmpty);
    expect(net.requests.every((r) => !r.followRedirects), isTrue);
  });

  test('both bases fail: offline (saved copy shown)', () async {
    net.down['primary.test'] = _dns;
    net.down['fallback.test'] = const SocketException('Connection refused', osError: OSError('Connection refused', 111));
    final cache = MemCache();
    await cache.put('$_primary/life/day', 'saved');
    final a = api(cache: cache);
    expect(await a.get('/life/day'), 'saved');
    expect(a.freshness.value.reason, 'OFFLINE');
    expect(a.bases.onFallback, isFalse);
    expect(a.bases.diag.value.lastError, NetFailure.connect);
    await expectLater(a.getLive('/life/day'), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', isTrue)));
  });

  test('an HTTP 5xx is an answer, not offline: no failover', () async {
    net.answer = (_) => _json({'error': {'code': 'DB_ERROR', 'message': 'Lỗi'}}, 503);
    final a = api();
    await expectLater(a.getLive('/life/day'), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', isFalse)));
    expect(net.hits('fallback.test'), 0);
    expect(a.bases.onFallback, isFalse);
  });

  test('a POST without idempotency key that failed after sending is not repeated', () async {
    net.down['primary.test'] = const SocketException('Connection reset by peer', osError: OSError('Connection reset by peer', 104));
    final a = api();
    await expectLater(a.post('/ai/agent', {'q': 'x'}, queueOffline: false), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', isTrue)));
    expect(net.hits('fallback.test'), 0);

    net.down['primary.test'] = TimeoutException('slow');
    await expectLater(a.delete('/life/tasks/1'), throwsA(isA<ApiException>()));
    expect(net.hits('fallback.test'), 0);

    // Nothing was sent (DNS): repeated on the fallback.
    net.down['primary.test'] = _dns;
    expect(await a.post('/ai/agent', {'q': 'x'}, queueOffline: false), 'ok');
    expect(net.hits('fallback.test'), 1);
  });

  test('recovery: the primary is asked again after 15 minutes and on probe, then used again', () async {
    net.down['primary.test'] = _dns;
    final a = api();
    await a.get('/life/day');
    expect(a.bases.onFallback, isTrue);

    net.down.remove('primary.test');
    await a.recheckPrimary(); // within 15 minutes: nothing
    expect(net.hits('primary.test'), 1);

    now = now.add(const Duration(minutes: 16));
    await a.recheckPrimary();
    expect(net.requests.last.url.toString(), '$_primary/health');
    expect(a.bases.onFallback, isFalse);
    expect(await store.read('api_active'), isNull);

    // probe() (resume, "Thử lại") switches back at once, without waiting 15 minutes.
    net.down['primary.test'] = _dns;
    await a.get('/life/day');
    expect(a.bases.onFallback, isTrue);
    net.down.remove('primary.test');
    expect(await a.probe(), isTrue);
    expect(a.bases.onFallback, isFalse);
  });

  test('empty fallback keeps today\'s behaviour: one try, offline', () async {
    net.down['primary.test'] = _dns;
    final a = api(fallback: '');
    await expectLater(a.getLive('/life/day'), throwsA(isA<ApiException>().having((e) => e.offline, 'offline', isTrue)));
    expect(net.requests, hasLength(1));
    expect(a.bases.onFallback, isFalse);
    expect(await store.read('api_active'), isNull);
    expect(await a.probe(), isFalse);
  });

  test('a non-https fallback is ignored', () async {
    net.down['primary.test'] = _dns;
    final a = api(fallback: 'http://fallback.test/v1');
    await expectLater(a.getLive('/life/day'), throwsA(isA<ApiException>()));
    expect(net.hits('fallback.test'), 0);
    expect(classifyNetError(const HandshakeException('x')), NetFailure.tls);
  });
}
