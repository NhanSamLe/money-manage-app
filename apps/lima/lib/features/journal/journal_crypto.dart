import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// End-to-end encryption of the private journal (vetted primitives from package:cryptography, no custom crypto).
///
/// - A random 256-bit data key encrypts every entry with AES-256-GCM (random 96-bit nonce per entry).
/// - The data key is stored on the server only WRAPPED: once by a key derived from the owner's "Mã nhật ký" with
///   Argon2id (default m = 19 MiB, t = 2, p = 1: OWASP minimum for Argon2id), once by a key derived from a one-time
///   random recovery key (HKDF-SHA256: the recovery key already has 160 bits of entropy).
/// - A verifier ([verifierText] sealed with the data key) proves a passcode is right without
///   decrypting entries. Wrong passcode → GCM authentication fails → [JournalLockedException].
/// - Nothing derived from the passcode, the recovery key or the data key ever leaves the device in the clear.
class JournalCrypto {
  JournalCrypto({this.argonMemoryKiB = 19456, this.argonIterations = 2, this.argonParallelism = 1, this.verifierText = 'lima-journal-v1', this.recoveryInfo = 'lima-journal-recovery'});
  final int argonMemoryKiB;
  final int argonIterations;
  final int argonParallelism;

  static const kdfName = 'ARGON2ID';
  static const alg = 'AES-256-GCM';
  /// Sealed with the data key as a cheap "is this key right" check (domain-separated per store: journal / vault).
  final String verifierText;
  final String recoveryInfo;
  final _aes = AesGcm.with256bits();
  final _rng = Random.secure();

  Uint8List _random(int n) => Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

  Future<SecretKey> _passKey(String passcode, List<int> salt, Map<String, Object?> params) async {
    final argon = Argon2id(
      memory: (params['m'] as num?)?.toInt() ?? argonMemoryKiB,
      iterations: (params['t'] as num?)?.toInt() ?? argonIterations,
      parallelism: (params['p'] as num?)?.toInt() ?? argonParallelism,
      hashLength: 32,
    );
    return argon.deriveKeyFromPassword(password: passcode, nonce: salt);
  }

  Future<SecretKey> _recoveryKey(String recovery, List<int> salt) => Hkdf(hmac: Hmac.sha256(), outputLength: 32)
      .deriveKey(secretKey: SecretKey(utf8.encode(normalizeRecovery(recovery))), nonce: salt, info: utf8.encode(recoveryInfo));

  /// base64(nonce || ciphertext || mac)
  Future<String> _seal(SecretKey key, List<int> plain) async {
    final box = await _aes.encrypt(plain, secretKey: key, nonce: _aes.newNonce());
    return base64Encode(box.concatenation());
  }

  Future<List<int>> _open(SecretKey key, String sealed) async {
    try {
      final box = SecretBox.fromConcatenation(base64Decode(sealed), nonceLength: _aes.nonceLength, macLength: _aes.macAlgorithm.macLength);
      return await _aes.decrypt(box, secretKey: key);
    } on SecretBoxAuthenticationError {
      throw JournalLockedException();
    } on FormatException {
      throw JournalLockedException();
    }
  }

  /// "ABCD-EFGH-..." (32 symbols of base32 = 160 bits). Shown once; the owner keeps it.
  String newRecoveryKey() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final s = List.generate(32, (_) => alphabet[_rng.nextInt(alphabet.length)]).join();
    return [for (var i = 0; i < 32; i += 4) s.substring(i, i + 4)].join('-');
  }

  static String normalizeRecovery(String s) => s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// First-time setup. Returns the envelope to store on the server (ciphertext only) and the unlocked data key.
  Future<({Map<String, Object?> envelope, SecretKey dataKey, String recoveryKey})> setup(String passcode) async {
    final dataKeyBytes = _random(32);
    final dataKey = SecretKey(dataKeyBytes);
    final salt = _random(16);
    final recSalt = _random(16);
    final recovery = newRecoveryKey();
    final params = {'m': argonMemoryKiB, 't': argonIterations, 'p': argonParallelism};
    final envelope = <String, Object?>{
      'kdf': kdfName,
      'kdf_params': params,
      'salt': base64Encode(salt),
      'wrapped_key': await _seal(await _passKey(passcode, salt, params), dataKeyBytes),
      'wrapped_key_recovery': await _seal(await _recoveryKey(recovery, recSalt), dataKeyBytes),
      'recovery_salt': base64Encode(recSalt),
      'verifier': await _seal(dataKey, utf8.encode(verifierText)),
      'alg': alg,
    };
    return (envelope: envelope, dataKey: dataKey, recoveryKey: recovery);
  }

  Future<SecretKey> _checked(List<int> keyBytes, Map<String, Object?> env) async {
    final k = SecretKey(keyBytes);
    if (utf8.decode(await _open(k, '${env['verifier']}')) != verifierText) throw JournalLockedException();
    return k;
  }

  /// Unlock with the passcode. Throws [JournalLockedException] when wrong.
  Future<SecretKey> unlock(String passcode, Map<String, Object?> env) async {
    final params = (env['kdf_params'] as Map?)?.cast<String, Object?>() ?? const {};
    final kek = await _passKey(passcode, base64Decode('${env['salt']}'), params);
    return _checked(await _open(kek, '${env['wrapped_key']}'), env);
  }

  /// Unlock with raw data-key bytes (biometric unlock: the Keystore returned them); still checked against the verifier.
  Future<SecretKey> unlockWithKeyBytes(List<int> keyBytes, Map<String, Object?> env) => _checked(keyBytes, env);

  /// Unlock with the recovery key (forgotten passcode).
  Future<SecretKey> recover(String recoveryKey, Map<String, Object?> env) async {
    final kek = await _recoveryKey(recoveryKey, base64Decode('${env['recovery_salt']}'));
    return _checked(await _open(kek, '${env['wrapped_key_recovery']}'), env);
  }

  /// New passcode for the same data key (entries are not re-encrypted).
  Future<Map<String, Object?>> rewrap(SecretKey dataKey, String newPasscode, Map<String, Object?> env) async {
    final salt = _random(16);
    final params = {'m': argonMemoryKiB, 't': argonIterations, 'p': argonParallelism};
    return {
      ...env,
      'kdf': kdfName,
      'kdf_params': params,
      'salt': base64Encode(salt),
      'wrapped_key': await _seal(await _passKey(newPasscode, salt, params), await dataKey.extractBytes()),
    };
  }

  /// Any UTF-8 text → base64(nonce || ciphertext || mac) with the data key (vault items).
  Future<String> sealString(SecretKey dataKey, String plain) => _seal(dataKey, utf8.encode(plain));
  Future<String> openString(SecretKey dataKey, String sealed) async => utf8.decode(await _open(dataKey, sealed));

  /// One entry → ciphertext (text, mood, place, tags, photo descriptions all inside).
  Future<String> encryptEntry(SecretKey dataKey, JournalEntry e) => _seal(dataKey, utf8.encode(jsonEncode(e.toJson())));

  Future<JournalEntry> decryptEntry(SecretKey dataKey, String ciphertext) async =>
      JournalEntry.fromJson((jsonDecode(utf8.decode(await _open(dataKey, ciphertext))) as Map).cast<String, Object?>());

  /// Photo bytes → sealed bytes (nonce || ct || mac).
  Future<Uint8List> sealBytes(SecretKey dataKey, List<int> bytes) async {
    final box = await _aes.encrypt(bytes, secretKey: dataKey, nonce: _aes.newNonce());
    return Uint8List.fromList(box.concatenation());
  }

  Future<List<int>> openBytes(SecretKey dataKey, List<int> sealed) async {
    try {
      return await _aes.decrypt(
        SecretBox.fromConcatenation(sealed, nonceLength: _aes.nonceLength, macLength: _aes.macAlgorithm.macLength),
        secretKey: dataKey,
      );
    } on SecretBoxAuthenticationError {
      throw JournalLockedException();
    }
  }
}

class JournalLockedException implements Exception {
  @override
  String toString() => 'Mã nhật ký không đúng';
}

/// Plain entry (only ever in memory while the journal is unlocked).
class JournalEntry {
  const JournalEntry({required this.text, required this.mood, required this.at, this.place, this.tags = const [], this.kind = 'NOTE', this.extra = const {}});
  factory JournalEntry.fromJson(Map<String, Object?> j) => JournalEntry(
        text: '${j['text'] ?? ''}',
        mood: (j['mood'] as num?)?.toInt() ?? 3,
        at: DateTime.tryParse('${j['at']}') ?? DateTime.now(),
        place: j['place'] as String?,
        tags: [for (final t in (j['tags'] as List? ?? const [])) '$t'],
        kind: '${j['kind'] ?? 'NOTE'}',
        extra: (j['extra'] as Map?)?.cast<String, Object?>() ?? const {},
      );
  final String text;

  /// 1 (rất buồn) .. 5 (rất vui)
  final int mood;
  final DateTime at;
  final String? place;
  final List<String> tags;

  /// NOTE (journal page) or a mindset tool: GRATITUDE, REFRAME, DECISION, LEARNED, FOCUS_NOTE. All end-to-end encrypted.
  final String kind;

  /// Tool fields (e.g. reframe: thought / evidence / kinder; decision: options / choice / review_on / outcome).
  final Map<String, Object?> extra;
  Map<String, Object?> toJson() => {
        'text': text,
        'mood': mood,
        'at': at.toIso8601String(),
        if (place != null) 'place': place,
        'tags': tags,
        if (kind != 'NOTE') 'kind': kind,
        if (extra.isNotEmpty) 'extra': extra,
      };
}
