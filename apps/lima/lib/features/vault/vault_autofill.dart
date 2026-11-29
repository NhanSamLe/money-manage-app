import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api.dart';
import 'vault.dart';

/// Android autofill for "Két mật khẩu" (docs/security/vault-autofill.md). The native side (kotlin/.../autofill)
/// fills and saves logins; this file is the app's half: offline copy sync, upload of logins saved by autofill,
/// local password checks and the CSV import. Only ciphertext and the wrapped envelope cross the channel, plus the
/// data key when the owner unlocks the vault in the app (native memory only, auto-lock window).

/// Local checks, never sent anywhere: weak passwords and the same password used by more than one login.
class PasswordAudit {
  const PasswordAudit(this.weak, this.reused);
  final Set<String> weak;
  final Set<String> reused;

  static PasswordAudit of(List<VaultItem> items) {
    final weak = <String>{};
    final byPassword = <String, List<String>>{};
    for (final i in items) {
      if (i.password.isEmpty) continue;
      if (PasswordStrength.of(i.password).score <= 1) weak.add(i.id);
      byPassword.putIfAbsent(i.password, () => []).add(i.id);
    }
    return PasswordAudit(weak, {for (final ids in byPassword.values) if (ids.length > 1) ...ids});
  }
}

/// `android://BASE64_CERT_SHA256@PACKAGE/` (Chrome / Google Password Manager export of app logins).
VaultApp? androidAppFromUrl(String url) {
  final m = RegExp(r'^android://([A-Za-z0-9+/_=-]+)@([A-Za-z0-9_.]+)/?$').firstMatch(url.trim());
  if (m == null) return null;
  try {
    var b = m.group(1)!.replaceAll('-', '+').replaceAll('_', '/');
    while (b.length % 4 != 0) {
      b += '=';
    }
    final bytes = base64Decode(b);
    if (bytes.length != 32) return null;
    return VaultApp.fromJson({'package': m.group(2), 'cert_sha256': [for (final x in bytes) x.toRadixString(16).padLeft(2, '0')].join()});
  } on FormatException {
    return null;
  }
}

/// Google Password Manager / Chrome CSV export: name,url,username,password[,note]. Parsed in memory only.
class CsvImport {
  /// RFC 4180: quoted fields, "" escapes, commas and line breaks inside quotes, CRLF or LF.
  static List<List<String>> rows(String text) {
    final s = text.startsWith('﻿') ? text.substring(1) : text;
    final out = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var quoted = false;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quoted) {
        if (c == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          field.write(c);
        }
      } else if (c == '"') {
        quoted = true;
      } else if (c == ',') {
        row.add(field.toString());
        field.clear();
      } else if (c == '\n' || c == '\r') {
        if (c == '\r' && i + 1 < s.length && s[i + 1] == '\n') i++;
        row.add(field.toString());
        field.clear();
        if (row.any((x) => x.isNotEmpty)) out.add(row);
        row = <String>[];
      } else {
        field.write(c);
      }
    }
    row.add(field.toString());
    if (row.any((x) => x.isNotEmpty)) out.add(row);
    return out;
  }

  /// Logins from the CSV (duplicates inside the file removed). [newId] makes item ids (client ids, as everywhere).
  static List<VaultItem> parse(String text, {required String Function() newId}) {
    final all = rows(text);
    if (all.isEmpty) return const [];
    final head = [for (final h in all.first) h.trim().toLowerCase()];
    int col(List<String> names, int fallback) {
      for (final n in names) {
        final i = head.indexOf(n);
        if (i >= 0) return i;
      }
      return fallback;
    }

    final hasHeader = head.contains('password') || head.contains('login_password');
    final cName = col(['name', 'title'], 0);
    final cUrl = col(['url', 'login_uri', 'website'], 1);
    final cUser = col(['username', 'login_username', 'login', 'email'], 2);
    final cPass = col(['password', 'login_password'], 3);
    final cNote = hasHeader ? col(['note', 'notes', 'extra', 'comment'], -1) : -1;
    final seen = <String>{};
    final out = <VaultItem>[];
    for (final r in hasHeader ? all.skip(1) : all) {
      String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
      final pass = i(r, cPass);
      final user = at(cUser);
      if (pass.isEmpty) continue;
      final url = at(cUrl);
      final app = androidAppFromUrl(url);
      final host = app == null ? VaultDomains.normalizeHost(url) : null;
      final key = '${app?.package ?? VaultDomains.registrable(host) ?? url}|$user|$pass';
      if (!seen.add(key)) continue;
      final reg = VaultDomains.registrable(host);
      final title = at(cName).isNotEmpty ? at(cName) : (reg ?? app?.package ?? 'Mật khẩu');
      out.add(VaultItem(
        id: newId(),
        title: title,
        username: user,
        password: pass,
        url: app == null && host != null ? url : '',
        note: at(cNote),
        apps: [?app],
        domains: [?host],
      ));
    }
    return out;
  }

  // Passwords keep their spaces exactly as exported.
  static String i(List<String> r, int c) => c >= 0 && c < r.length ? r[c] : '';
}

/// Same login already in the vault (same site or app, same username and password)?
bool vaultHasLogin(List<VaultItem> items, VaultItem x) => items.any((i) =>
    i.username == x.username &&
    i.password == x.password &&
    (i.apps.any(x.apps.contains) || i.domains.any((d) => x.domains.any((e) => VaultDomains.sameSite(d, e))) || (x.apps.isEmpty && x.domains.isEmpty && i.title == x.title)));

class AutofillStatus {
  const AutofillStatus({this.supported = false, this.enabled = false, this.lockMinutes = 5, this.never = 0, this.pending = 0});
  final bool supported;
  final bool enabled;
  final int lockMinutes;
  final int never;
  final int pending;
}

typedef PendingRow = ({String id, int version, String ciphertext});

/// Bridge to the native autofill side ("lima/autofill"). An interface so tests use fakes.
abstract class AutofillBridge {
  Future<AutofillStatus> status();
  Future<void> openSettings();

  /// Replaces the offline copy (ciphertext rows + wrapped envelope); rows saved by autofill and not uploaded stay.
  Future<void> sync({Map<String, Object?>? envelope, required List<Object?> rows});
  Future<List<PendingRow>> pending();
  Future<void> ack(String id, int version, String ciphertext);

  /// Adds an already-sealed row to the offline copy for a later upload (import while offline / rate limited).
  Future<void> queue(String id, String ciphertext);

  /// The owner unlocked the vault in the app: autofill may use the key until the auto-lock window ends.
  Future<void> unlocked(List<int> key);
  Future<void> lock();
  Future<void> setBioBlob(String? blob);
  Future<void> setLockMinutes(int minutes);
  Future<void> clearNever();
  Future<Map<String, ({String name, Uint8List? icon})>> appInfo(List<String> packages);
  Future<({String uri, String text})?> pickCsv();
  Future<bool> deleteDocument(String uri);
}

class ChannelAutofillBridge implements AutofillBridge {
  const ChannelAutofillBridge();
  static const _ch = MethodChannel('lima/autofill');

  Future<T?> _call<T>(String m, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<AutofillStatus> status() async {
    final r = await _call<Map<Object?, Object?>>('status');
    if (r == null) return const AutofillStatus();
    return AutofillStatus(
      supported: r['supported'] == true,
      enabled: r['enabled'] == true,
      lockMinutes: (r['lockMinutes'] as num?)?.toInt() ?? 5,
      never: (r['never'] as num?)?.toInt() ?? 0,
      pending: (r['pending'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<void> openSettings() => _call<void>('openSettings');
  @override
  Future<void> sync({Map<String, Object?>? envelope, required List<Object?> rows}) =>
      _call<void>('sync', {'envelope': envelope == null ? null : jsonEncode(envelope), 'rows': jsonEncode(rows)});
  @override
  Future<List<PendingRow>> pending() async => [
        for (final x in await _call<List<Object?>>('pending') ?? const [])
          if (x is Map) (id: '${x['id']}', version: (x['version'] as num?)?.toInt() ?? 0, ciphertext: '${x['ciphertext']}'),
      ];
  @override
  Future<void> ack(String id, int version, String ciphertext) => _call<void>('ack', {'id': id, 'version': version, 'ciphertext': ciphertext});
  @override
  Future<void> queue(String id, String ciphertext) => _call<void>('queue', {'id': id, 'ciphertext': ciphertext});
  @override
  Future<void> unlocked(List<int> key) => _call<bool>('unlocked', {'key': base64Encode(key)});
  @override
  Future<void> lock() => _call<void>('lock');
  @override
  Future<void> setBioBlob(String? blob) => _call<void>('setBioBlob', {'blob': blob});
  @override
  Future<void> setLockMinutes(int minutes) => _call<void>('setLockMinutes', {'minutes': minutes});
  @override
  Future<void> clearNever() => _call<void>('clearNever');
  @override
  Future<Map<String, ({String name, Uint8List? icon})>> appInfo(List<String> packages) async {
    if (packages.isEmpty) return const {};
    final r = await _call<Map<Object?, Object?>>('appInfo', {'packages': packages});
    return {
      for (final e in (r ?? const {}).entries)
        if (e.value is Map) '${e.key}': (name: '${(e.value as Map)['name']}', icon: _png((e.value as Map)['icon'])),
    };
  }

  static Uint8List? _png(Object? b64) {
    if (b64 is! String) return null;
    try {
      return base64Decode(b64);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<({String uri, String text})?> pickCsv() async {
    final r = await _call<Map<Object?, Object?>>('pickCsv');
    if (r == null || r['text'] == null) return null;
    return (uri: '${r['uri']}', text: '${r['text']}');
  }

  @override
  Future<bool> deleteDocument(String uri) async => await _call<bool>('deleteDocument', {'uri': uri}) ?? false;
}

final autofillBridgeProvider = Provider<AutofillBridge>((ref) => const ChannelAutofillBridge());

/// Uploads logins saved by autofill (already ciphertext) and refreshes the native offline copy. Last write wins by
/// version, as the API does: a version conflict is retried without the guard (the autofill save is the newest
/// write on this phone). Offline / server trouble → stops quietly; the rows stay pending for the next run.
class VaultAutofillSync {
  VaultAutofillSync(this.repo, this.bridge);
  final VaultRepository repo;
  final AutofillBridge bridge;

  Future<int> run() async {
    var uploaded = 0;
    try {
      for (final p in await bridge.pending()) {
        try {
          int v;
          try {
            v = await repo.putCiphertext(p.id, p.ciphertext, expectedVersion: p.version);
          } on ApiException catch (e) {
            if (e.code != 'VERSION_CONFLICT' && e.code != 'NOT_FOUND') rethrow;
            v = await repo.putCiphertext(p.id, p.ciphertext);
          }
          await bridge.ack(p.id, v, p.ciphertext);
          uploaded++;
        } on ApiException catch (e) {
          if (e.offline || e.serverTrouble || e.code == 'RATE_LIMITED') break;
        }
      }
      await bridge.sync(envelope: repo.envelope, rows: await repo.rows());
    } on ApiException {
      // offline with no saved copy: the native copy stays as it is
    }
    return uploaded;
  }
}
