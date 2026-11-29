import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moma/core/network/api_bases.dart';
import 'package:moma/core/network/api_client.dart';
import 'package:moma/core/storage/local_store.dart';
import 'package:moma/core/storage/offline_cache.dart';

const _primary = 'https://primary.test/v1';
const _fallback = 'https://fallback.test/v1';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json'},
);

const _dns = SocketException(
  "Failed host lookup: 'primary.test'",
  osError: OSError('No address associated with hostname', 7),
);

/// A fake network: `down` hosts throw [failure]; everything else answers [answer].
class _Net {
  final down = <String, Object>{};
  final requests = <http.Request>[];
  http.Response Function(http.Request) answer = (r) => _json({
    'data': r.url.path.endsWith('/commands') ? {'status': 'ok'} : 'ok',
  });
  late final client = MockClient((req) async {
    requests.add(req);
    final f = down[req.url.host];
    if (f != null) throw f;
    return answer(req);
  });
  int hits(String host) => requests.where((r) => r.url.host == host).length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Net net;
  late LocalStore store;
  late DateTime now;

  ApiBases bases({String fallback = _fallback}) => ApiBases(
    primary: () async => _primary,
    fallback: fallback,
    load: store.apiActive,
    save: store.setApiActive,
    clock: () => now,
  );

  ApiClient client(ApiBases b) => ApiClient(
    store,
    client: net.client,
    cache: OfflineCache(MemoryKvStore(), owner: () => null),
    bases: b,
  );

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    NetStatus.reset();
    net = _Net();
    store = LocalStore();
    now = DateTime(2026, 11, 29, 8, 30);
  });

  test('primary DNS failure: the fallback answers, is remembered and stays active', () async {
    net.down['primary.test'] = _dns;
    final b = bases();
    final api = client(b);
    expect(await api.get('/accounts'), 'ok');
    expect(b.onFallback, isTrue);
    expect(b.diag.value.onFallback, isTrue);
    expect(b.diag.value.lastError, NetFailure.dns);
    expect(b.diag.value.lastOk, now);
    expect(NetStatus.offline, isFalse);
    expect(await store.apiActive(), startsWith('fallback:'));

    // The next request goes straight to the fallback (no new primary attempt within 15 minutes).
    expect(await api.get('/accounts'), 'ok');
    expect(net.hits('primary.test'), 1);
    expect(net.hits('fallback.test'), 2);

    // A new process (new ApiBases on the same storage) starts on the fallback.
    expect(await bases().active(), _fallback);
  });

  test('auth and device headers are identical on both bases; redirects are never followed', () async {
    net.down['primary.test'] = _dns;
    final api = client(bases());
    await api.command('X', {'a': 1}, commandId: 'cmd-1');
    expect(net.requests, hasLength(2));
    final h1 = net.requests[0].headers;
    final h2 = net.requests[1].headers;
    expect(h2, h1);
    expect(h2['idempotency-key'], 'cmd-1');
    expect(net.requests.every((r) => !r.followRedirects), isTrue);
    expect(net.requests[1].body, net.requests[0].body);
  });

  test('both bases fail at the network layer: offline', () async {
    net.down['primary.test'] = _dns;
    net.down['fallback.test'] = const SocketException(
      'Connection refused',
      osError: OSError('Connection refused', 111),
    );
    final b = bases();
    await expectLater(
      client(b).get('/accounts'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'OFFLINE')),
    );
    expect(NetStatus.offline, isTrue);
    expect(b.onFallback, isFalse);
    expect(b.diag.value.lastError, NetFailure.connect);
    expect(net.hits('fallback.test'), 1);
  });

  test('an HTTP 5xx is an answer, not offline: no failover', () async {
    net.answer = (_) => _json({
      'error': {'code': 'DB_ERROR', 'message': 'Lỗi', 'retryable': true},
    }, 503);
    final b = bases();
    await expectLater(
      client(b).get('/accounts'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'DB_ERROR')),
    );
    expect(NetStatus.offline, isFalse);
    expect(net.hits('fallback.test'), 0);
    expect(b.onFallback, isFalse);
  });

  test('a POST without idempotency key that failed after sending is not repeated', () async {
    net.down['primary.test'] = const SocketException(
      'Connection reset by peer',
      osError: OSError('Connection reset by peer', 104),
    );
    final b = bases();
    await expectLater(
      client(b).post('/ai/agent', {'q': 'x'}),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'OFFLINE')),
    );
    expect(net.hits('fallback.test'), 0);
    // The other base was not tried, so the app is not declared offline either.
    expect(NetStatus.offline, isFalse);

    // Same for a timeout (the server may have received the request) and a PUT.
    net.down['primary.test'] = TimeoutException('slow');
    await expectLater(
      client(b).put('/settings', {'a': 1}),
      throwsA(isA<ApiException>()),
    );
    expect(net.hits('fallback.test'), 0);
  });

  test('a write without key is repeated when nothing was sent (DNS); with a key also after sending', () async {
    net.down['primary.test'] = _dns;
    expect(await client(bases()).post('/ai/agent', {'q': 'x'}), 'ok');
    expect(net.hits('fallback.test'), 1);

    FlutterSecureStorage.setMockInitialValues({});
    net = _Net()..down['primary.test'] = TimeoutException('slow');
    await client(bases()).command('X', {}, commandId: 'cmd-2');
    expect(net.hits('fallback.test'), 1);
  });

  test('recovery: the primary is asked again after 15 minutes and on probe, then used again', () async {
    net.down['primary.test'] = _dns;
    final b = bases();
    final api = client(b);
    await api.get('/accounts');
    expect(b.onFallback, isTrue);

    net.down.remove('primary.test');
    await api.recheckPrimary(); // within 15 min: nothing
    expect(net.hits('primary.test'), 1);
    expect(b.onFallback, isTrue);

    now = now.add(const Duration(minutes: 16));
    await api.recheckPrimary();
    expect(net.hits('primary.test'), 2);
    expect(net.requests.last.url.toString(), '$_primary/health');
    expect(b.onFallback, isFalse);
    expect(b.diag.value.onFallback, isFalse);
    expect(await store.apiActive(), isNull);
    expect(await b.active(), _primary);
  });

  test('probe (resume, "Thử lại") checks the primary at once and flips back online', () async {
    await store.setApiActive('fallback:1');
    net.down['primary.test'] = _dns;
    net.down['fallback.test'] = _dns;
    final b = bases();
    final api = client(b);
    expect(await b.active(), _fallback);
    expect(await api.probe(), isFalse);
    expect(NetStatus.offline, isTrue);

    net.down.clear();
    expect(await api.probe(), isTrue);
    expect(b.onFallback, isFalse);
    expect(NetStatus.offline, isFalse);
  });

  test('empty fallback keeps today\'s behaviour: one try, offline', () async {
    net.down['primary.test'] = _dns;
    final b = bases(fallback: '');
    await expectLater(
      client(b).get('/accounts'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'OFFLINE')),
    );
    expect(net.requests, hasLength(1));
    expect(NetStatus.offline, isTrue);
    expect(b.onFallback, isFalse);
    expect(await store.apiActive(), isNull);
  });

  test('fallback must be https, another host, without credentials', () {
    expect(ApiBases.cleanFallback('', _primary), isNull);
    expect(ApiBases.cleanFallback('http://fallback.test/v1', _primary), isNull);
    expect(
      ApiBases.cleanFallback('https://u:p@fallback.test/v1', _primary),
      isNull,
    );
    expect(ApiBases.cleanFallback('https://primary.test/v2', _primary), isNull);
    expect(
      ApiBases.cleanFallback(
        'https://fallback.test/v1',
        'http://primary.test/v1',
      ),
      isNull,
    );
    expect(
      ApiBases.cleanFallback(' https://fallback.test/ ', _primary),
      _fallback,
    );
    expect(
      ApiBases.cleanFallback('https://fallback.test/v1/', _primary),
      _fallback,
    );
  });

  test('network errors are classified', () {
    expect(classifyNetError(_dns), NetFailure.dns);
    expect(
      classifyNetError(http.ClientException("Failed host lookup: 'x'")),
      NetFailure.dns,
    );
    expect(classifyNetError(const HandshakeException('bad')), NetFailure.tls);
    expect(classifyNetError(TimeoutException('t')), NetFailure.timeout);
    expect(
      classifyNetError(
        const SocketException(
          'x',
          osError: OSError('Network is unreachable', 101),
        ),
      ),
      NetFailure.connect,
    );
    expect(
      classifyNetError(http.ClientException('Connection reset by peer')),
      NetFailure.reset,
    );
    expect(classifyNetError(http.ClientException('weird')), NetFailure.other);
    expect(
      NetFailure.dns.beforeSend &&
          NetFailure.connect.beforeSend &&
          NetFailure.tls.beforeSend,
      isTrue,
    );
    expect(
      NetFailure.reset.beforeSend ||
          NetFailure.timeout.beforeSend ||
          NetFailure.other.beforeSend,
      isFalse,
    );
  });
}
