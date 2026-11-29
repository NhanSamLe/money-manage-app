import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import '../../core/api.dart';
import '../../core/life_native.dart';
import '../journal/journal_crypto.dart';

/// "Két mật khẩu" (D-033). Zero-knowledge, same vetted envelope as the journal but its own key and stronger KDF:
/// - a separate master password ("Mật khẩu chính"), never stored and never sent;
/// - Argon2id m = 64 MiB, t = 3, p = 1 → key-encryption key; random 256-bit data key; AES-256-GCM per item;
/// - a one-time recovery key (160 bits) wraps the same data key;
/// - the server stores only the wrapped key, a verifier and one base64 ciphertext per item (titles included).
/// Nothing from here is ever sent to the AI, written to logs or analytics, or kept in plaintext on disk.
class VaultCrypto extends JournalCrypto {
  VaultCrypto({super.argonMemoryKiB = kdfMemoryKiB, super.argonIterations = kdfIterations, super.argonParallelism = 1})
      : super(verifierText: 'lima-vault-v1', recoveryInfo: 'lima-vault-recovery');
  static const kdfMemoryKiB = 65536;
  static const kdfIterations = 3;
}

class VaultLockedException implements Exception {
  @override
  String toString() => 'Mật khẩu chính không đúng';
}

/// One login (plaintext only in memory while the vault is open).
class VaultItem {
  const VaultItem({required this.id, required this.title, this.username = '', this.password = '', this.url = '', this.note = '', this.version = 0, this.updatedAt});
  factory VaultItem.fromJson(String id, int version, Map<String, Object?> j) => VaultItem(
        id: id,
        title: '${j['title'] ?? ''}',
        username: '${j['username'] ?? ''}',
        password: '${j['password'] ?? ''}',
        url: '${j['url'] ?? ''}',
        note: '${j['note'] ?? ''}',
        version: version,
        updatedAt: DateTime.tryParse('${j['updated'] ?? ''}'),
      );
  final String id;
  final String title;
  final String username;
  final String password;
  final String url;
  final String note;
  final int version;
  final DateTime? updatedAt;
  Map<String, Object?> toJson() => {'title': title, 'username': username, 'password': password, 'url': url, 'note': note, 'updated': (updatedAt ?? DateTime.now()).toIso8601String()};
  VaultItem copyWith({String? title, String? username, String? password, String? url, String? note, int? version}) => VaultItem(
        id: id,
        title: title ?? this.title,
        username: username ?? this.username,
        password: password ?? this.password,
        url: url ?? this.url,
        note: note ?? this.note,
        version: version ?? this.version,
        updatedAt: DateTime.now(),
      );
}

/// Server access for the vault: only envelopes and ciphertext cross this boundary.
class VaultRepository {
  VaultRepository(this.api, {VaultCrypto? crypto}) : crypto = crypto ?? VaultCrypto();
  final LimaApi api;
  final VaultCrypto crypto;

  Map<String, Object?>? envelope;
  int envelopeVersion = 0;

  Future<bool> exists() async {
    final r = await api.get('/life/vault/key');
    envelope = r == null ? null : (r as Map).cast<String, Object?>();
    envelopeVersion = (envelope?['version'] as num?)?.toInt() ?? 0;
    return envelope != null;
  }

  Map<String, Object?> _wire(Map<String, Object?> env) => {
        for (final k in const ['kdf', 'kdf_params', 'salt', 'wrapped_key', 'wrapped_key_recovery', 'recovery_salt', 'verifier', 'alg']) k: env[k],
      };

  /// First setup. Returns the data key and the recovery key (shown once).
  Future<({SecretKey key, String recoveryKey})> setup(String master) async {
    final r = await crypto.setup(master);
    final saved = await api.put('/life/vault/key', _wire(r.envelope));
    envelope = {...r.envelope, ...?(saved as Map?)?.cast<String, Object?>()};
    envelopeVersion = (envelope?['version'] as num?)?.toInt() ?? 1;
    return (key: r.dataKey, recoveryKey: r.recoveryKey);
  }

  Future<SecretKey> unlock(String master) async {
    try {
      return await crypto.unlock(master, envelope!);
    } on JournalLockedException {
      throw VaultLockedException();
    }
  }

  Future<SecretKey> recover(String recoveryKey) async {
    try {
      return await crypto.recover(recoveryKey, envelope!);
    } on JournalLockedException {
      throw VaultLockedException();
    }
  }

  Future<SecretKey> unlockWithKeyBytes(List<int> bytes) async {
    try {
      return await crypto.unlockWithKeyBytes(bytes, envelope!);
    } on JournalLockedException {
      throw VaultLockedException();
    }
  }

  /// New master password for the same data key (items are not re-encrypted).
  Future<void> changeMaster(SecretKey key, String newMaster) async {
    final env = await crypto.rewrap(key, newMaster, envelope!);
    final saved = await api.put('/life/vault/key', {..._wire(env), 'expected_version': envelopeVersion});
    envelope = {...env, ...?(saved as Map?)?.cast<String, Object?>()};
    envelopeVersion = (envelope?['version'] as num?)?.toInt() ?? envelopeVersion + 1;
  }

  Future<List<VaultItem>> items(SecretKey key) async {
    final rows = await api.get('/life/vault/items');
    final out = <VaultItem>[];
    for (final r in (rows as List? ?? const [])) {
      final m = (r as Map).cast<String, Object?>();
      if (m['deleted'] == true || m['ciphertext'] == null) continue;
      try {
        final plain = await crypto.openString(key, '${m['ciphertext']}');
        out.add(VaultItem.fromJson('${m['id']}', (m['version'] as num?)?.toInt() ?? 1, (jsonDecode(plain) as Map).cast<String, Object?>()));
      } on JournalLockedException {
        // an item sealed with another key (should never happen): skipped, never shown half-decrypted
      }
    }
    out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return out;
  }

  /// The payload that goes to the server for an item: id + ciphertext (+ version guard), nothing else.
  Future<Map<String, Object?>> wirePayload(SecretKey key, VaultItem item) async => {
        'id': item.id,
        'ciphertext': await crypto.sealString(key, jsonEncode(item.toJson())),
        if (item.version > 0) 'expected_version': item.version,
      };

  Future<int> save(SecretKey key, VaultItem item) async {
    final r = (await api.put('/life/vault/items', await wirePayload(key, item)) as Map?)?.cast<String, Object?>();
    return (r?['version'] as num?)?.toInt() ?? item.version + 1;
  }

  Future<void> delete(String id) => api.delete('/life/vault/items/$id');

  /// Password-protected export (own Argon2id key; for moving to another manager). JSON text, safe to store anywhere.
  Future<String> exportEncrypted(List<VaultItem> items, String exportPassword) async {
    final c = VaultCrypto(argonMemoryKiB: crypto.argonMemoryKiB, argonIterations: crypto.argonIterations);
    final r = await c.setup(exportPassword);
    final data = await c.sealString(r.dataKey, jsonEncode({'items': [for (final i in items) i.toJson()]}));
    return jsonEncode({'format': 'lima-vault-export-v1', 'envelope': _wire(r.envelope), 'data': data});
  }

  /// Reads an export made by [exportEncrypted]. Throws [VaultLockedException] on a wrong password.
  Future<List<Map<String, Object?>>> importEncrypted(String text, String exportPassword) async {
    final j = (jsonDecode(text) as Map).cast<String, Object?>();
    if (j['format'] != 'lima-vault-export-v1') throw const FormatException('Không phải tệp xuất của LiMa');
    final env = (j['envelope'] as Map).cast<String, Object?>();
    try {
      final key = await crypto.unlock(exportPassword, env);
      final items = (jsonDecode(await crypto.openString(key, '${j['data']}')) as Map)['items'] as List;
      return [for (final i in items) (i as Map).cast<String, Object?>()];
    } on JournalLockedException {
      throw VaultLockedException();
    }
  }
}

/// Auto-lock: the vault locks after [background] in the background (default 30 s) and after [idle] without a tap.
class VaultLockTimer {
  VaultLockTimer({this.background = const Duration(seconds: 30), this.idle = const Duration(minutes: 5), DateTime Function()? clock}) : _now = clock ?? DateTime.now;
  final Duration background;
  final Duration idle;
  final DateTime Function() _now;
  DateTime? _pausedAt;
  late DateTime _lastActive = _now();

  void touch() => _lastActive = _now();
  void paused() => _pausedAt = _now();

  /// True when the vault must lock now (call on resume and periodically).
  bool shouldLock() {
    final now = _now();
    if (_pausedAt != null && now.difference(_pausedAt!) >= background) return true;
    return now.difference(_lastActive) >= idle;
  }

  void resumed() {
    _pausedAt = null;
  }
}

/// Copies a secret with the sensitive flag and clears it after [clearAfter] (native timer + a Dart fallback).
class SecureClipboard {
  SecureClipboard(this.native, {this.clearAfter = const Duration(seconds: 30)});
  final LifeNative native;
  final Duration clearAfter;
  Timer? _t;

  Future<void> copy(String secret) async {
    await native.copySensitive(secret, clearAfter: clearAfter);
    _t?.cancel();
    _t = Timer(clearAfter, () => native.clearClipboard());
  }

  /// On lock / leaving the vault: clear right away.
  Future<void> clearNow() async {
    _t?.cancel();
    _t = null;
    await native.clearClipboard();
  }

  bool get pending => _t?.isActive ?? false;
}

/// Password generator (Random.secure; at least one of each chosen class; no look-alike characters by default).
class PasswordGenerator {
  PasswordGenerator([Random? rng]) : _rng = rng ?? Random.secure();
  final Random _rng;
  static const lower = 'abcdefghijkmnopqrstuvwxyz';
  static const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  static const digits = '23456789';
  static const symbols = '!@#\$%^&*-_=+?';

  String generate({int length = 20, bool useUpper = true, bool useDigits = true, bool useSymbols = true}) {
    final n = length.clamp(8, 64);
    final sets = [lower, if (useUpper) upper, if (useDigits) digits, if (useSymbols) symbols];
    final all = sets.join();
    final chars = [for (final s in sets) s[_rng.nextInt(s.length)]];
    while (chars.length < n) {
      chars.add(all[_rng.nextInt(all.length)]);
    }
    for (var i = chars.length - 1; i > 0; i--) {
      final j = _rng.nextInt(i + 1);
      final t = chars[i];
      chars[i] = chars[j];
      chars[j] = t;
    }
    return chars.join();
  }
}

/// Strength meter: 0 Rất yếu .. 4 Rất mạnh. Entropy from the character pool, minus common / sequence / repeat patterns.
class PasswordStrength {
  static const labels = ['Rất yếu', 'Yếu', 'Trung bình', 'Mạnh', 'Rất mạnh'];
  static const _common = {
    '123456', '12345678', '123456789', 'password', 'matkhau', 'qwerty', 'abc123', '111111', '000000', 'iloveyou', 'admin', 'anhyeuem', 'emyeuanh', '1234567890', 'zxcvbnm',
  };

  static ({int score, String label, double bits}) of(String p) {
    if (p.isEmpty) return (score: 0, label: labels[0], bits: 0);
    final lowerP = p.toLowerCase();
    var pool = 0;
    if (RegExp(r'[a-z]').hasMatch(p)) pool += 26;
    if (RegExp(r'[A-Z]').hasMatch(p)) pool += 26;
    if (RegExp(r'\d').hasMatch(p)) pool += 10;
    if (RegExp(r'[^A-Za-z0-9]').hasMatch(p)) pool += 33;
    var bits = p.length * (log(max(pool, 1)) / ln2);
    if (_common.any((c) => lowerP.contains(c))) bits = min(bits, 10);
    if (RegExp(r'(.)\1{2,}').hasMatch(p)) bits *= 0.7;
    if (_hasSequence(lowerP)) bits *= 0.75;
    if (RegExp(r'(19|20)\d\d').hasMatch(p)) bits *= 0.85;
    final score = bits < 28 ? 0 : bits < 40 ? 1 : bits < 60 ? 2 : bits < 80 ? 3 : 4;
    return (score: score, label: labels[score], bits: bits);
  }

  static bool _hasSequence(String s) {
    for (var i = 0; i + 3 < s.length; i++) {
      final a = s.codeUnitAt(i);
      if (s.codeUnitAt(i + 1) == a + 1 && s.codeUnitAt(i + 2) == a + 2 && s.codeUnitAt(i + 3) == a + 3) return true;
    }
    return false;
  }
}

/// Biometric unlock for the vault or the journal: the data key is wrapped by a Keystore key that needs a strong
/// biometric and is invalidated when biometrics change. Only the wrapped blob is kept (secure storage).
class BiometricUnlock {
  BiometricUnlock(this.native, this.store, this.name);
  final LifeNative native;
  final LimaStore store;
  final String name; // 'vault' | 'journal'

  String get _k => 'bio_$name';
  Future<bool> enabled() async => (await store.read(_k)) != null;

  Future<bool> enable(SecretKey key) async {
    if (!await native.biometricAvailable()) return false;
    final blob = await native.bioEnroll(name, await key.extractBytes());
    if (blob == null) return false;
    await store.write(_k, blob);
    return true;
  }

  Future<void> disable() async {
    await store.write(_k, null);
    await native.bioRemove(name);
  }

  /// The data-key bytes, or null when cancelled. Biometrics changed → the blob is deleted and null is returned with
  /// [invalidated] true (the owner types the password once and may re-enable).
  Future<({List<int>? bytes, bool invalidated})> unlock() async {
    final blob = await store.read(_k);
    if (blob == null) return (bytes: null, invalidated: false);
    try {
      return (bytes: await native.bioUnlock(name, blob), invalidated: false);
    } on BioInvalidated {
      await store.write(_k, null);
      return (bytes: null, invalidated: true);
    }
  }
}
