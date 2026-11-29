import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/core/api.dart';

class MemCache implements LimaCache {
  final kv = <String, Object?>{};
  final queue = <({int id, String method, String path, Object body})>[];
  var _n = 0;
  @override
  Future<void> clear() async {
    kv.clear();
    queue.clear();
  }

  @override
  Future<void> done(int id) async => queue.removeWhere((e) => e.id == id);
  @override
  Future<void> enqueue(String method, String path, Object body) async => queue.add((id: ++_n, method: method, path: path, body: body));
  @override
  Future<Object?> get(String key) async => kv[key];
  final at = <String, DateTime>{};
  @override
  Future<DateTime?> savedAt(String key) async => at[key];
  @override
  Future<List<({Object body, int id, String method, String path})>> pending() async => List.of(queue);
  @override
  Future<void> put(String key, Object? data) async {
    kv[key] = data;
    at[key] = DateTime(2026, 11, 30, 7, 30);
  }
}

class FakeStore extends LimaStore {
  FakeStore() : super();
  final m = <String, String>{};
  @override
  Future<String?> read(String k) async => m[k];
  @override
  Future<void> write(String k, String? v) async => v == null ? m.remove(k) : m[k] = v;
  @override
  Future<String> deviceId() async => '44444444-4444-4444-4444-444444444444';
}

/// A fake /v1 server: `routes['GET /life/day']` → JSON data (wrapped like the API: {"data": ...}).
class FakeServer {
  final routes = <String, Object? Function(http.Request)>{};
  final requests = <http.Request>[];
  bool offline = false;
  late final client = MockClient((req) async {
    requests.add(req);
    if (offline) throw http.ClientException('offline');
    final key = '${req.method} ${req.url.path.replaceFirst('/v1', '')}';
    final h = routes[key];
    if (h == null) return http.Response.bytes(utf8.encode(jsonEncode({'error': {'code': 'NOT_FOUND', 'message': 'Không tìm thấy'}})), 404);
    return http.Response.bytes(utf8.encode(jsonEncode({'data': h(req)})), 200, headers: {'content-type': 'application/json'});
  });
  LimaApi api({LimaCache? cache}) => LimaApi(FakeStore(), client: client, cache: cache, base: 'https://api.test/v1', token: () => 't');
}
