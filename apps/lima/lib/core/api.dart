import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

/// Public configuration (same backend and Supabase project as MoMa: one account, one owner). No secrets here.
class LimaConfig {
  LimaConfig._();
  static const supabaseUrl = String.fromEnvironment('LIMA_SUPABASE_URL', defaultValue: 'https://dedjaugwvhipnxbwxaav.supabase.co');
  static const supabaseKey = String.fromEnvironment('LIMA_SUPABASE_KEY', defaultValue: 'sb_publishable_RamavXHPtMcVAwC6PswQWQ_wZPBdXol');
  static const apiBase = String.fromEnvironment('LIMA_API_BASE', defaultValue: 'https://moma-api.superaicore.indevs.in/v1');
}

/// LiMa's own Keystore-backed storage (separate keys from MoMa; a different app package anyway): device id, theme,
/// journal unlock material. Nothing here is shared with MoMa.
class LimaStore {
  LimaStore([FlutterSecureStorage? s]) : _s = s ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  Future<String?> read(String k) => _s.read(key: 'lima_$k');
  Future<void> write(String k, String? v) => v == null ? _s.delete(key: 'lima_$k') : _s.write(key: 'lima_$k', value: v);
  Future<String> deviceId() async {
    final cur = await read('device_id');
    if (cur != null) return cur;
    final id = const Uuid().v4();
    await write('device_id', id);
    return id;
  }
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
  ApiException(this.code, this.message, {this.retryable = false});
  final String code;
  final String message;
  final bool retryable;
  bool get offline => code == 'OFFLINE';
  @override
  String toString() => message;
}

/// Read cache (last good copy of each GET) + write outbox (idempotent upserts replayed when online).
abstract class LimaCache {
  Future<Object?> get(String key);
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

/// HTTP client for /v1 (LiMa routes are /life/*; the shared assistant is /ai/agent with context "life").
class LimaApi {
  LimaApi(this.store, {http.Client? client, this.cache, this.base = LimaConfig.apiBase, this.token})
      : _http = client ?? http.Client();
  final LimaStore store;
  final LimaCache? cache;
  final String base;
  final http.Client _http;

  /// Overridable for tests; defaults to the Supabase session.
  final String? Function()? token;
  static const _timeout = Duration(seconds: 20);

  String? _bearer() {
    try {
      return token?.call() ?? Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return token?.call();
    }
  }

  Future<Map<String, String>> _headers([String? contentType = 'application/json']) async => {
        'content-type': ?contentType,
        if (_bearer() != null) 'authorization': 'Bearer ${_bearer()}',
        'x-device-id': await store.deviceId(),
      };

  Uri _uri(String path, [Map<String, String>? q]) => Uri.parse('$base$path').replace(queryParameters: q);

  Future<http.Response> _send(Future<http.Response> Function() f) async {
    try {
      return await f().timeout(_timeout);
    } catch (_) {
      throw ApiException('OFFLINE', 'Không có kết nối mạng. LiMa dùng dữ liệu đã lưu.', retryable: true);
    }
  }

  Object? _decode(http.Response r) {
    final body = r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
    if (r.statusCode >= 200 && r.statusCode < 300) return body is Map ? body['data'] : body;
    if (body is Map && body['error'] is Map) {
      final e = body['error'] as Map;
      throw ApiException('${e['code']}', '${e['message']}', retryable: e['retryable'] == true);
    }
    throw ApiException('UNKNOWN', 'Có lỗi không xác định (${r.statusCode}).');
  }

  /// Network first; offline → last saved copy (never a raw error for reads that were seen before).
  Future<Object?> get(String path, {Map<String, String>? query}) async {
    final key = _uri(path, query).toString();
    try {
      final data = _decode(await _send(() async => _http.get(_uri(path, query), headers: await _headers())));
      await cache?.put(key, data);
      return data;
    } on ApiException catch (e) {
      if (!e.offline) rethrow;
      final saved = await cache?.get(key);
      if (saved != null) return saved;
      rethrow;
    }
  }

  /// Writes: life writes are idempotent upserts keyed by client ids, so offline ones are queued and replayed.
  Future<Object?> post(String path, Object body, {bool queueOffline = true}) async {
    try {
      return _decode(await _send(() async => _http.post(_uri(path), headers: await _headers(), body: jsonEncode(body))));
    } on ApiException catch (e) {
      if (e.offline && queueOffline && cache != null) {
        await cache!.enqueue('POST', path, body);
        return {'queued': true};
      }
      rethrow;
    }
  }

  Future<Object?> put(String path, Object body) async => _decode(await _send(() async => _http.put(_uri(path), headers: await _headers(), body: jsonEncode(body))));

  Future<Object?> delete(String path) async => _decode(await _send(() async => _http.delete(_uri(path), headers: await _headers())));

  /// Sends queued writes in order; stops at the first network failure. Returns how many were sent.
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
        if (e.offline) break;
        await c.done(item.id); // refused by the server: drop (the server stays the source of truth)
      }
    }
    return n;
  }

  static String newId() => const Uuid().v4();
}
