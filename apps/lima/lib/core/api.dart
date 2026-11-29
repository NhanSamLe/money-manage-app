import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'api_bases.dart';

export 'api_bases.dart' show ApiBases, NetDiag, NetFailure;

/// Public configuration (same backend and Supabase project as MoMa: one account, one owner). No secrets here.
class LimaConfig {
  LimaConfig._();
  static const supabaseUrl = String.fromEnvironment('LIMA_SUPABASE_URL', defaultValue: 'https://dedjaugwvhipnxbwxaav.supabase.co');
  static const supabaseKey = String.fromEnvironment('LIMA_SUPABASE_KEY', defaultValue: 'sb_publishable_RamavXHPtMcVAwC6PswQWQ_wZPBdXol');
  static const apiBase = String.fromEnvironment('LIMA_API_BASE', defaultValue: 'https://moma-api.superaicore.indevs.in/v1');

  /// Second address of the same API Worker, used when [apiBase] does not answer (DNS SERVFAIL on some resolvers).
  /// Build-time only, never committed: `--dart-define-from-file=...api-endpoints.json` (docs/RELEASE.md). Empty = none.
  static const apiFallback = String.fromEnvironment('LIMA_API_FALLBACK');
}

/// LiMa's own Keystore-backed storage (separate keys from MoMa; a different app package anyway): device id, theme,
/// journal unlock material. Nothing here is shared with MoMa.
class LimaStore {
  LimaStore([FlutterSecureStorage? s]) : _s = s ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  Future<String?> read(String k) => _s.read(key: 'lima_$k');
  Future<void> write(String k, String? v) => v == null ? _s.delete(key: 'lima_$k') : _s.write(key: 'lima_$k', value: v);
  Future<String>? _deviceId;

  /// Read once per process: every request needs it, and parallel Keystore reads must not queue up behind each other.
  Future<String> deviceId() => _deviceId ??= () async {
        final cur = await read('device_id');
        if (cur != null) return cur;
        final id = const Uuid().v4();
        await write('device_id', id);
        return id;
      }()
          .catchError((Object e) {
        _deviceId = null;
        throw e;
      });
}

/// Supabase session in the Android Keystore (own key for LiMa).
class LimaSessionStorage extends LocalStorage {
  LimaSessionStorage() : _s = const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  static const _key = 'lima_sb_session';
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => (await _s.read(key: _key)) != null;
  @override
  Future<String?> accessToken() => _s.read(key: _key);
  @override
  Future<void> removePersistedSession() => _s.delete(key: _key);
  @override
  Future<void> persistSession(String v) => _s.write(key: _key, value: v);
}

class ApiException implements Exception {
  ApiException(this.code, this.message, {this.retryable = false, this.status});
  final String code;
  final String message;
  final bool retryable;
  final int? status;
  bool get offline => code == 'OFFLINE';

  /// 5xx or a retryable server error: a saved copy is better than an error.
  bool get serverTrouble => (status ?? 0) >= 500 || code == 'SERVER' || code == 'TEMPORARY_FAILURE' || code == 'DB_ERROR';

  /// Not signed in any more (expired / revoked session).
  bool get signedOut => status == 401 || code == 'UNAUTHENTICATED' || code == 'UNAUTHORIZED' || code == 'DEVICE_REVOKED';
  @override
  String toString() => message;
}

/// Read cache (last good copy of each GET) + write outbox (idempotent upserts replayed when online).
abstract class LimaCache {
  Future<Object?> get(String key);

  /// When [key] was last saved (null when never).
  Future<DateTime?> savedAt(String key);
  Future<void> put(String key, Object? data);
  Future<void> enqueue(String method, String path, Object body);
  Future<List<({int id, String method, String path, Object body})>> pending();
  Future<void> done(int id);
  Future<void> clear();
}

class SqliteLimaCache implements LimaCache {
  SqliteLimaCache._(this._db);
  final Database _db;
  static Future<SqliteLimaCache?> open() async {
    try {
      final db = await openDatabase(p.join(await getDatabasesPath(), 'lima_cache.db'), version: 1, onCreate: (db, _) async {
        await db.execute('create table kv(k text primary key, json text not null, at integer not null)');
        await db.execute('create table outbox(id integer primary key autoincrement, method text not null, path text not null, body text not null, at integer not null)');
      });
      return SqliteLimaCache._(db);
    } catch (_) {
      return null; // no cache: online only
    }
  }

  @override
  Future<Object?> get(String key) async {
    final r = await _db.query('kv', where: 'k = ?', whereArgs: [key]);
    return r.isEmpty ? null : jsonDecode(r.first['json'] as String);
  }

  @override
  Future<DateTime?> savedAt(String key) async {
    final r = await _db.query('kv', columns: ['at'], where: 'k = ?', whereArgs: [key]);
    return r.isEmpty ? null : DateTime.fromMillisecondsSinceEpoch(r.first['at'] as int);
  }


  @override
  Future<void> put(String key, Object? data) =>
      _db.insert('kv', {'k': key, 'json': jsonEncode(data), 'at': DateTime.now().millisecondsSinceEpoch}, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> enqueue(String method, String path, Object body) =>
      _db.insert('outbox', {'method': method, 'path': path, 'body': jsonEncode(body), 'at': DateTime.now().millisecondsSinceEpoch});

  @override
  Future<List<({int id, String method, String path, Object body})>> pending() async => [
        for (final r in await _db.query('outbox', orderBy: 'id'))
          (id: r['id'] as int, method: r['method'] as String, path: r['path'] as String, body: jsonDecode(r['body'] as String) as Object),
      ];

  @override
  Future<void> done(int id) => _db.delete('outbox', where: 'id = ?', whereArgs: [id]);

  @override
  Future<void> clear() async {
    await _db.delete('kv');
    await _db.delete('outbox');
  }
}

/// Where the data on screen came from: live, or the last saved copy (offline / server trouble) and when it was saved.
class Freshness {
  const Freshness.live()
      : savedAt = null,
        reason = null;
  const Freshness.saved(this.savedAt, this.reason);
  final DateTime? savedAt;

  /// 'OFFLINE' or 'SERVER' while showing a saved copy.
  final String? reason;
  bool get stale => reason != null;
}

/// HTTP client for /v1 (LiMa routes are /life/*; the shared assistant is /ai/agent with context "life").
class LimaApi {
  LimaApi(this.store,
      {http.Client? client, this.cache, this.base = LimaConfig.apiBase, String fallback = LimaConfig.apiFallback, this.token, this.refresher, this.refreshTimeout = const Duration(seconds: 10), DateTime Function()? clock})
      : _http = client ?? http.Client(),
        bases = ApiBases(primary: () async => base, fallback: fallback, load: () => store.read('api_active'), save: (v) => store.write('api_active', v), clock: clock);
  final LimaStore store;
  final LimaCache? cache;

  /// Primary API base (also the stable part of the saved-copy keys, whichever server answered).
  final String base;
  final http.Client _http;

  /// Primary + optional fallback address: failover, recovery to the primary, diagnostics in Giới thiệu.
  final ApiBases bases;

  /// Overridable for tests; defaults to the Supabase session.
  final String? Function()? token;

  /// Refreshes an expired session (tests pass one that never completes); defaults to Supabase.
  final Future<void> Function()? refresher;

  /// A refresh that hangs never blocks a request: after this the current token is used and the server decides.
  final Duration refreshTimeout;
  static const _timeout = Duration(seconds: 20);

  /// Hard ceiling for a whole read (headers, network, saved copy): no screen can spin forever.
  static const readCeiling = Duration(seconds: 30);

  /// Called once per DEVICE_REVOKED answer (set in main: signs out and wipes local copies).
  static Future<void> Function()? onDeviceRevoked;

  /// Live, or a saved copy since when (drives the offline banner "Dữ liệu lúc HH:mm").
  final freshness = ValueNotifier<Freshness>(const Freshness.live());

  String? _bearer() {
    try {
      return token?.call() ?? Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return token?.call();
    }
  }

  /// An expired access token (phone asleep, app resumed) is refreshed before the request instead of failing it.
  Future<void> _freshSession() async {
    try {
      final r = refresher;
      if (r != null) {
        await r().timeout(refreshTimeout);
        return;
      }
      if (token != null) return;
      final auth = Supabase.instance.client.auth;
      final s = auth.currentSession;
      if (s != null && s.isExpired) await auth.refreshSession().timeout(refreshTimeout);
    } catch (_) {
      // Hung, offline or no Supabase (tests): continue with the current token; a 401 becomes "phiên hết hạn".
    }
  }

  Future<Map<String, String>> _headers([String? contentType = 'application/json']) async {
    await _freshSession();
    final bearer = _bearer();
    return {
      'content-type': ?contentType,
      'authorization': ?(bearer == null ? null : 'Bearer $bearer'),
      'x-device-id': await store.deviceId(),
    };
  }

  Uri _uri(String path, [Map<String, String>? q]) => Uri.parse('$base$path').replace(queryParameters: q);

  static ApiException _offline() => ApiException('OFFLINE', 'Không có kết nối mạng. LiMa dùng dữ liệu đã lưu.', retryable: true);

  /// One request against the active base, repeated once on the other base after a network-layer failure when safe:
  /// reads always, writes with an idempotency key always, other writes only when nothing was sent (DNS, connect, TLS).
  /// Same headers on both bases; redirects are never followed; certificates are checked as usual. An HTTP 5xx is an
  /// answer, not "offline".
  Future<http.Response> _send(String method, String path, {Map<String, String>? query, Object? body, String? contentType = 'application/json', Map<String, String>? extraHeaders}) async {
    final Map<String, String> headers;
    try {
      headers = {...await _headers(contentType), ...?extraHeaders};
    } catch (_) {
      throw _offline();
    }
    Future<http.Response> one(String b) async {
      final req = http.Request(method, Uri.parse('$b$path').replace(queryParameters: query))
        ..followRedirects = false
        ..headers.addAll(headers);
      if (body is String) req.body = body;
      if (body is List<int>) req.bodyBytes = body;
      return http.Response.fromStream(await _http.send(req));
    }

    try {
      return await bases.send(one, retryAfterSend: retryAfterSend(method, headers),
          // A conversation turn may think before it answers.
          timeout: path.startsWith('/ai/agent') || path.startsWith('/companion/chat') ? const Duration(seconds: 80) : _timeout,
          health: _healthGet);
    } on BaseUnreachable {
      throw _offline();
    } catch (_) {
      throw _offline();
    }
  }

  /// Whether a request that may already have reached the server can be repeated on the other base.
  static bool retryAfterSend(String method, Map<String, String> headers) => method == 'GET' || (headers['idempotency-key'] ?? '').isNotEmpty;

  Future<http.Response> _healthGet(Uri url) async => http.Response.fromStream(await _http.send(http.Request('GET', url)..followRedirects = false));

  /// "Is a server reachable?" (app resume, the offline banner's "Thử lại", the 20 s tick while offline). On the
  /// fallback the primary is asked first and used again if it answers; then `/health` across both bases.
  Future<bool> probe() async {
    await bases.checkPrimary(_healthGet, force: true);
    try {
      await _send('GET', '/health', contentType: null);
      return true;
    } on ApiException {
      return false;
    }
  }

  /// While on the fallback: asks the primary again at most once every 15 minutes (a no-op otherwise).
  Future<void> recheckPrimary() => bases.checkPrimary(_healthGet);

  Object? _decode(http.Response r) {
    Object? body;
    try {
      body = r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      body = null;
    }
    if (r.statusCode >= 200 && r.statusCode < 300) return body is Map ? body['data'] : body;
    if (body is Map && body['error'] is Map) {
      final e = body['error'] as Map;
      if (e['code'] == 'DEVICE_REVOKED') {
        final hook = onDeviceRevoked;
        if (hook != null) unawaited(Future<void>.microtask(hook));
      }
      throw ApiException('${e['code']}', '${e['message']}', retryable: e['retryable'] == true || r.statusCode >= 500, status: r.statusCode);
    }
    if (r.statusCode == 401) throw ApiException('UNAUTHENTICATED', 'Phiên đăng nhập đã hết hạn.', status: 401);
    throw ApiException('SERVER', 'Máy chủ đang gặp sự cố (mã ${r.statusCode}).', retryable: r.statusCode >= 500, status: r.statusCode);
  }

  /// Network first; offline or server trouble → last saved copy (never a raw error for reads that were seen before).
  Future<Object?> get(String path, {Map<String, String>? query}) => _get(path, query).timeout(
        readCeiling,
        onTimeout: () => throw ApiException('OFFLINE', 'Máy chủ phản hồi quá lâu. Thử lại nhé.', retryable: true),
      );

  Future<Object?> _get(String path, Map<String, String>? query) async {
    final key = _uri(path, query).toString();
    try {
      final data = _decode(await _send('GET', path, query: query));
      await cache?.put(key, data);
      if (freshness.value.stale) freshness.value = const Freshness.live();
      return data;
    } on ApiException catch (e) {
      if (!e.offline && !e.serverTrouble) rethrow;
      final c = cache;
      final saved = c == null ? null : await c.get(key);
      if (c != null && saved != null) {
        freshness.value = Freshness.saved(await c.savedAt(key), e.offline ? 'OFFLINE' : 'SERVER');
        return saved;
      }
      if (e.offline) freshness.value = Freshness.saved(freshness.value.savedAt, 'OFFLINE');
      rethrow;
    }
  }

  /// Writes: life writes are idempotent upserts keyed by client ids, so offline ones are queued and replayed.
  Future<Object?> post(String path, Object body, {bool queueOffline = true}) async {
    try {
      return _decode(await _send('POST', path, body: jsonEncode(body)));
    } on ApiException catch (e) {
      if (e.offline && queueOffline && cache != null) {
        await cache!.enqueue('POST', path, body);
        return {'queued': true};
      }
      rethrow;
    }
  }

  Future<Object?> put(String path, Object body) async => _decode(await _send('PUT', path, body: jsonEncode(body)));

  Future<Object?> delete(String path) async => _decode(await _send('DELETE', path));

  /// Replaces a binary resource (the shared profile photo) with raw bytes; online only.
  Future<Object?> putBytes(String path, List<int> bytes, {String contentType = 'image/jpeg'}) async =>
      _decode(await _send('PUT', path, body: bytes, contentType: contentType));

  /// Downloads a binary resource; errors come back as [ApiException] like JSON calls. Never cached here.
  Future<Uint8List> getBytes(String path) async {
    final r = await _send('GET', path, contentType: null);
    if (r.statusCode >= 200 && r.statusCode < 300) return r.bodyBytes;
    _decode(r);
    throw ApiException('SERVER', 'Máy chủ đang gặp sự cố (mã ${r.statusCode}).', status: r.statusCode);
  }

  /// A JSON read that never falls back to the saved copy (decisions that must not use old answers).
  Future<Object?> getLive(String path) async => _decode(await _send('GET', path));

  /// Shared idempotent command endpoint (PROFILE_UPDATE, DEVICE_REVOKE), online only.
  Future<Object?> command(String type, Map<String, Object?> payload) async {
    final id = newId();
    return _decode(await _send('POST', '/commands',
        extraHeaders: {'idempotency-key': id}, body: jsonEncode({'command_id': id, 'command_type': type, 'schema_version': 1, 'payload': payload})));
  }

  /// Sends queued writes in order; stops at the first network / server failure. Returns how many were sent.
  Future<int> flush() async {
    final c = cache;
    if (c == null) return 0;
    var n = 0;
    for (final item in await c.pending()) {
      try {
        await post(item.path, item.body, queueOffline: false);
        await c.done(item.id);
        n++;
      } on ApiException catch (e) {
        if (e.offline || e.serverTrouble) break;
        await c.done(item.id); // refused by the server: drop (the server stays the source of truth)
      }
    }
    return n;
  }

  /// Number of writes waiting for the network.
  Future<int> pendingCount() async => (await cache?.pending())?.length ?? 0;

  static String newId() => const Uuid().v4();
}
