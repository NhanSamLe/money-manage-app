import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// What kind of network-layer failure a request hit (diagnostics and retry safety).
enum NetFailure {
  /// The host name did not resolve (SERVFAIL on some resolvers, "Failed host lookup").
  dns,

  /// The TCP connection was refused or the network/host is unreachable.
  connect,

  /// TLS handshake or certificate failure.
  tls,

  /// The connection was reset or closed while talking.
  reset,

  /// No answer within the time limit.
  timeout,

  /// Any other client-side failure.
  other;

  /// True when the request bytes certainly never reached the server, so even a non-idempotent write may be
  /// repeated elsewhere: name lookup, TCP connect and TLS handshake all happen before the request is written.
  bool get beforeSend => this == dns || this == connect || this == tls;
}

/// Classifies an exception thrown by an HTTP call (package:http, dart:io, a `.timeout`).
NetFailure classifyNetError(Object e) {
  if (e is TimeoutException) return NetFailure.timeout;
  // HandshakeException, CertificateException.
  if (e is TlsException) return NetFailure.tls;
  final text = e is SocketException
      ? '${e.message} ${e.osError?.message ?? ''}'
      : e is http.ClientException
      ? e.message
      : '$e';
  final t = text.toLowerCase();
  final code = e is SocketException ? e.osError?.errorCode : null;
  if (t.contains('host lookup') ||
      t.contains('no address associated') ||
      t.contains('name or service not known') ||
      t.contains('nodename nor servname')) {
    return NetFailure.dns;
  }
  // ECONNREFUSED / ENETUNREACH / EHOSTUNREACH on Linux-Android, macOS and Windows.
  const connectCodes = {111, 101, 113, 61, 51, 65, 10061, 10051, 10065};
  if ((code != null && connectCodes.contains(code)) ||
      t.contains('connection refused') ||
      t.contains('network is unreachable') ||
      t.contains('no route to host')) {
    return NetFailure.connect;
  }
  if (t.contains('handshake') || t.contains('certificate')) {
    return NetFailure.tls;
  }
  if (t.contains('reset') ||
      t.contains('broken pipe') ||
      t.contains('connection closed') ||
      t.contains('connection abort')) {
    return NetFailure.reset;
  }
  if (t.contains('timed out')) return NetFailure.timeout;
  return NetFailure.other;
}

/// Thrown by [ApiBases.send] when no server answered. [allTried] = every configured base failed (the phone is
/// offline as far as this app can tell); false = a write that failed after sending was not repeated elsewhere.
class BaseUnreachable implements Exception {
  const BaseUnreachable(this.kind, {required this.allTried});
  final NetFailure kind;
  final bool allTried;
  @override
  String toString() => 'BaseUnreachable(${kind.name}, allTried: $allTried)';
}

/// Snapshot for the diagnostics row: which server is in use, last contact, last network error. Never the URL.
@immutable
class NetDiag {
  const NetDiag({
    this.onFallback = false,
    this.lastOk,
    this.lastError,
    this.lastErrorAt,
  });
  final bool onFallback;
  final DateTime? lastOk;
  final NetFailure? lastError;
  final DateTime? lastErrorAt;

  NetDiag copyWith({
    bool? onFallback,
    DateTime? lastOk,
    NetFailure? lastError,
    DateTime? lastErrorAt,
  }) => NetDiag(
    onFallback: onFallback ?? this.onFallback,
    lastOk: lastOk ?? this.lastOk,
    lastError: lastError ?? this.lastError,
    lastErrorAt: lastErrorAt ?? this.lastErrorAt,
  );
}

/// Primary API base plus an optional fallback address of the same Worker (build-time value, never in source).
/// A request that fails at the network layer on one base is repeated once on the other when that is safe; the
/// base that answers becomes the active one and is remembered. While on the fallback the primary is checked again
/// every [primaryCheckEvery] (and on demand, e.g. app resume) and used again as soon as it answers.
class ApiBases {
  ApiBases({
    required this._primary,
    String fallback = '',
    this._load,
    this._save,
    DateTime Function()? clock,
  }) : _rawFallback = fallback,
       _now = clock ?? DateTime.now;

  final Future<String> Function() _primary;
  final String _rawFallback;
  final Future<String?> Function()? _load;
  final Future<void> Function(String? value)? _save;
  final DateTime Function() _now;

  static const primaryCheckEvery = Duration(minutes: 15);
  static const probeTimeout = Duration(seconds: 4);

  final diag = ValueNotifier<NetDiag>(const NetDiag());
  bool _onFallback = false;
  bool _loaded = false;
  DateTime? _lastPrimaryCheck;
  Future<bool>? _checking;

  bool get onFallback => _onFallback;

  /// The fallback to use, or null: must be `https`, have a host and no user info, query or fragment, and differ
  /// from the primary host. A missing path becomes `/v1` (the primary's form); trailing slashes are dropped.
  static String? cleanFallback(String raw, String primary) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return null;
    if (u.userInfo.isNotEmpty || u.hasQuery || u.hasFragment) return null;
    final p = Uri.tryParse(primary);
    // Both bases https, or no failover at all.
    if (p == null || p.scheme != 'https') return null;
    if (p.host.toLowerCase() == u.host.toLowerCase()) return null;
    var path = u.path.replaceAll(RegExp(r'/+$'), '');
    if (path.isEmpty) path = '/v1';
    return u.replace(path: path).toString();
  }

  Future<String?> _fallback() async =>
      cleanFallback(_rawFallback, await _primary());

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    if (await _fallback() == null) return;
    try {
      final v = await _load?.call();
      if (v != null && v.startsWith('fallback')) _setFallback(true);
    } catch (_) {}
  }

  void _setFallback(bool on) {
    _onFallback = on;
    if (diag.value.onFallback != on) {
      diag.value = diag.value.copyWith(onFallback: on);
    }
  }

  /// The base requests go to now.
  Future<String> active() async {
    await _ensureLoaded();
    if (_onFallback) {
      final f = await _fallback();
      if (f != null) return f;
      _setFallback(false); // fallback removed from this build
    }
    return _primary();
  }

  Future<String?> _other(String base) async {
    final primary = await _primary();
    if (base != primary) return primary;
    return _fallback();
  }

  Future<void> _reached(String base) async {
    final toFallback = base != await _primary();
    diag.value = diag.value.copyWith(lastOk: _now(), onFallback: toFallback);
    if (toFallback == _onFallback) return;
    _onFallback = toFallback;
    // Just switched: the primary failed a moment ago, so its next check is one period from now.
    _lastPrimaryCheck = toFallback ? _now() : null;
    try {
      await _save?.call(
        toFallback ? 'fallback:${_now().millisecondsSinceEpoch}' : null,
      );
    } catch (_) {}
  }

  void _failed(NetFailure kind) =>
      diag.value = diag.value.copyWith(lastError: kind, lastErrorAt: _now());

  /// Runs [call] against the active base; on a network-layer failure repeats it once against the other base when
  /// [retryAfterSend] is true (GET, or a write carrying an idempotency key) or when the failure happened before
  /// anything was sent. Any HTTP answer (5xx included) counts as "the server answered". Throws [BaseUnreachable].
  Future<http.Response> send(
    Future<http.Response> Function(String base) call, {
    required bool retryAfterSend,
    required Duration timeout,
    Future<http.Response> Function(Uri url)? health,
  }) async {
    final first = await active();
    if (_onFallback && health != null) unawaited(checkPrimary(health));
    try {
      final r = await call(first).timeout(timeout);
      await _reached(first);
      return r;
    } on Exception catch (e) {
      final kind = classifyNetError(e);
      _failed(kind);
      final second = await _other(first);
      if (second == null) throw BaseUnreachable(kind, allTried: true);
      if (!retryAfterSend && !kind.beforeSend) {
        throw BaseUnreachable(kind, allTried: false);
      }
      try {
        final r = await call(second).timeout(timeout);
        await _reached(second);
        return r;
      } on Exception catch (e2) {
        final k2 = classifyNetError(e2);
        _failed(k2);
        throw BaseUnreachable(k2, allTried: true);
      }
    }
  }

  /// While on the fallback: asks the primary's `/health` (short timeout) and switches back when it answers.
  /// Without [force] it runs at most once per [primaryCheckEvery]. [get] sends a plain GET to the given URL.
  /// Returns true when the primary is (again) the active base.
  Future<bool> checkPrimary(
    Future<http.Response> Function(Uri url) get, {
    bool force = false,
  }) async {
    await _ensureLoaded();
    if (!_onFallback) return true;
    final last = _lastPrimaryCheck;
    if (!force && last != null && _now().difference(last) < primaryCheckEvery) {
      return false;
    }
    final running = _checking;
    if (running != null) return running;
    _lastPrimaryCheck = _now();
    final f = _checking = () async {
      final primary = await _primary();
      try {
        final r = await get(Uri.parse('$primary/health')).timeout(probeTimeout);
        if (r.statusCode < 500) {
          await _reached(primary);
          return true;
        }
      } on Exception catch (_) {}
      return false;
    }();
    try {
      return await f;
    } finally {
      _checking = null;
    }
  }
}
