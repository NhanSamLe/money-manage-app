import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../storage/local_store.dart';
import '../storage/offline_cache.dart';
import 'api_bases.dart';

class ApiException implements Exception {
  ApiException(this.code, this.message, {this.retryable = false});
  final String code;
  final String message;
  final bool retryable;
  @override
  String toString() => message;
}

/// Thin HTTP client for the MoMa API. Business rules live on the server/database, not here.
class ApiClient {
  /// [bases]: tests pass their own; the app shares one per process so every client agrees on the active server.
  ApiClient(
    this._store, {
    http.Client? client,
    OfflineCache? cache,
    ApiBases? bases,
  }) : _http = client ?? http.Client(),
       _cache = cache ?? OfflineCache.instance,
       bases = bases ?? (_shared ??= sharedBases(_store));
  final LocalStore _store;
  final http.Client _http;
  final OfflineCache? _cache;

  /// Primary + optional fallback address (failover, diagnostics in Giới thiệu).
  final ApiBases bases;
  static ApiBases? _shared;
  static const _timeout = Duration(seconds: 15);

  static ApiBases sharedBases(LocalStore store) => ApiBases(
    primary: store.apiBase,
    fallback: AppConfig.apiFallback,
    load: store.apiActive,
    save: store.setApiActive,
  );

  /// Called once per DEVICE_REVOKED answer (set in main: signs out and wipes offline data).
  static Future<void> Function()? onDeviceRevoked;

  Future<Map<String, String>> _headers({String? idempotencyKey}) async {
    String? token;
    try {
      token = Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      token = null; // Supabase not initialised (tests, a background engine before init)
    }
    final bearer = token == null ? null : 'Bearer $token';
    return {
      'content-type': 'application/json',
      'authorization': ?bearer,
      'x-device-id': await _store.deviceId(),
      'idempotency-key': ?idempotencyKey,
    };
  }

  /// Reads go network first and fall back to the last saved copy when there is no connection (D-021); a few
  /// rarely-changing endpoints are reused from the cache for a while without any request.
  Future<dynamic> get(String path, {Map<String, String>? query}) async {
    final cache = _cache;
    final cacheable = cache != null && OfflineCache.cacheable(path);
    final key = OfflineCache.keyFor(path, query);
    if (cacheable) {
      final fresh = await cache.fresh(path, key);
      if (fresh != null) return fresh.data;
    }
    final headers = await _headers();
    final http.Response res;
    try {
      res = await _send('GET', path, headers, query: query);
    } on ApiException catch (e) {
      if (e.code == 'OFFLINE') {
        final saved = cacheable ? await cache.read(key) : null;
        if (saved != null) NetStatus.wentOffline(dataAt: saved.at);
        if (saved != null) return saved.data;
      }
      rethrow;
    }
    final data = _decode(res);
    if (cacheable) await cache.write(key, data);
    return data;
  }

  /// Like [get] but also returns `meta` (next page cursor, totals, counts). Never served from the offline cache:
  /// callers fall back to what they already have when this throws.
  Future<({dynamic data, Map<String, dynamic> meta})> getWithMeta(
    String path, {
    Map<String, String>? query,
  }) async {
    final headers = await _headers();
    final res = await _send('GET', path, headers, query: query);
    final data = _decode(res);
    final Object? body = jsonDecode(utf8.decode(res.bodyBytes));
    final meta = body is Map<String, dynamic> && body['meta'] is Map
        ? (body['meta'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    return (data: data, meta: meta);
  }

  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    final headers = {
      ...await _headers(idempotencyKey: idempotencyKey),
      ...?extraHeaders,
    };
    return _decode(await _send('POST', path, headers, body: jsonEncode(body)));
  }

  Future<dynamic> put(String path, Object body) async {
    final headers = await _headers();
    return _decode(await _send('PUT', path, headers, body: jsonEncode(body)));
  }

  Future<dynamic> delete(String path) async {
    final headers = await _headers();
    return _decode(await _send('DELETE', path, headers));
  }

  /// Uploads raw bytes (a compressed photo) as the request body; returns the decoded `data`.
  Future<dynamic> postBytes(
    String path,
    List<int> bytes, {
    String contentType = 'image/jpeg',
  }) async {
    final headers = {...await _headers(), 'content-type': contentType};
    return _decode(
      await _send(
        'POST',
        path,
        headers,
        body: bytes,
        timeout: const Duration(seconds: 60),
      ),
    );
  }

  /// Replaces a binary resource (the shared profile photo) with raw bytes; returns the decoded `data`.
  Future<dynamic> putBytes(
    String path,
    List<int> bytes, {
    String contentType = 'image/jpeg',
  }) async {
    final headers = {...await _headers(), 'content-type': contentType};
    return _decode(
      await _send(
        'PUT',
        path,
        headers,
        body: bytes,
        timeout: const Duration(seconds: 60),
      ),
    );
  }

  /// Downloads a binary resource (an attachment picture). Errors come back as [ApiException] like JSON calls.
  Future<List<int>> getBytes(String path) async {
    final headers = await _headers();
    final res = await _send(
      'GET',
      path,
      headers,
      timeout: const Duration(seconds: 60),
    );
    if (res.statusCode >= 200 && res.statusCode < 300) return res.bodyBytes;
    _decode(res);
    throw ApiException('UNKNOWN', 'Có lỗi không xác định (${res.statusCode}).');
  }

  /// Sends one command. The caller owns [commandId] so a retry after a lost response reuses the same id.
  Future<Map<String, dynamic>> command(
    String type,
    Map<String, dynamic> payload, {
    required String commandId,
  }) async {
    final res = await post('/commands', {
      'command_id': commandId,
      'command_type': type,
      'schema_version': 1,
      'payload': payload,
    }, idempotencyKey: commandId);
    // Balances, lists... may all have changed: the next reads ask the server instead of the cache.
    _cache?.invalidate();
    return res as Map<String, dynamic>;
  }

  static String newId() => const Uuid().v4();

  Future<String> deviceIdForRegistration() => _store.deviceId();

  /// One request against the active base, repeated once on the other base after a network-layer failure when
  /// safe (see [retryAfterSend]). Redirects are never followed; certificates are checked as usual. Only when every
  /// base failed is the app marked offline; an HTTP 5xx is an answer, not "offline".
  Future<http.Response> _send(
    String method,
    String path,
    Map<String, String> headers, {
    Map<String, String>? query,
    Object? body,
    Duration timeout = _timeout,
  }) async {
    Future<http.Response> one(String base) async {
      final uri = Uri.parse('$base$path').replace(queryParameters: query);
      final req = http.Request(method, uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (body is String) req.body = body;
      if (body is List<int>) req.bodyBytes = body;
      return http.Response.fromStream(await _http.send(req));
    }

    try {
      final res = await bases.send(
        one,
        retryAfterSend: retryAfterSend(method, headers),
        // A conversation turn may think before it answers.
        timeout: path.startsWith('/ai/agent') || path.startsWith('/companion/chat')
            ? const Duration(seconds: 80)
            : timeout,
        health: _healthGet,
      );
      if (res.statusCode < 500) NetStatus.online();
      return res;
    } on BaseUnreachable catch (e) {
      if (e.allTried) NetStatus.wentOffline();
      throw ApiException(
        'OFFLINE',
        'Đang offline: thao tác này cần mạng. MoMa sẽ dùng được ngay khi có kết nối.',
        retryable: true,
      );
    }
  }

  /// Whether a request that may already have reached the server can be sent again to the other base: reads
  /// always; writes only with an idempotency key (commands). Other writes are repeated only when the failure
  /// happened before sending (DNS, connect, TLS) - decided in [ApiBases.send].
  static bool retryAfterSend(String method, Map<String, String> headers) =>
      method == 'GET' || (headers['idempotency-key'] ?? '').isNotEmpty;

  Future<http.Response> _healthGet(Uri url) async {
    final req = http.Request('GET', url)..followRedirects = false;
    return http.Response.fromStream(await _http.send(req));
  }

  /// "Is a server reachable?" for app resume, the offline banner's "Thử lại" and the background tick. When on the
  /// fallback the primary is asked first (and used again if it answers), then `/health` across both bases.
  Future<bool> probe() async {
    await bases.checkPrimary(_healthGet, force: true);
    try {
      await _send(
        'GET',
        '/health',
        await _headers(),
        timeout: const Duration(seconds: 6),
      );
      return true;
    } on ApiException {
      return false;
    }
  }

  /// While on the fallback: asks the primary again at most once every 15 minutes (a no-op otherwise).
  Future<void> recheckPrimary() => bases.checkPrimary(_healthGet);

  dynamic _decode(http.Response res) {
    final Object? body = res.body.isEmpty
        ? null
        : jsonDecode(utf8.decode(res.bodyBytes));
    final ok = res.statusCode >= 200 && res.statusCode < 300;
    if (ok && body is Map<String, dynamic>) {
      return body['data'];
    }
    if (body is Map<String, dynamic> && body['error'] is Map<String, dynamic>) {
      final e = body['error'] as Map<String, dynamic>;
      // Audit M-02: this device or session was revoked from another device: sign out and wipe local copies.
      if (e['code'] == 'DEVICE_REVOKED') {
        final hook = onDeviceRevoked;
        if (hook != null) Future<void>.microtask(hook);
      }
      throw ApiException(
        '${e['code']}',
        '${e['message']}',
        retryable: e['retryable'] == true,
      );
    }
    throw ApiException('UNKNOWN', 'Có lỗi không xác định (${res.statusCode}).');
  }
}
