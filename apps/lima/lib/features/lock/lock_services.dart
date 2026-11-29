import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../core/secure_window.dart';
import '../auth/auth_service.dart';
import 'pin_hasher.dart';

/// Key-value store for LiMa's lock settings (Android Keystore in the app, in memory in tests). LiMa's own keys,
/// separate from MoMa's lock (a different app with its own settings, same rules).
abstract class LockStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureLockStorage implements LockStorage {
  SecureLockStorage([FlutterSecureStorage? s]) : _s = s ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;
  @override
  Future<String?> read(String key) => _s.read(key: 'lima_$key');
  @override
  Future<void> write(String key, String value) => _s.write(key: 'lima_$key', value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: 'lima_$key');
}

/// Fingerprint / face unlock. Unlike a plain yes/no prompt, a success has to unwrap a random secret with a Keystore
/// key that only a strong biometric can use (and that is destroyed when fingerprints / faces change). Behind an
/// interface so tests can fake it.
abstract class BiometricAuth {
  /// Hardware present and at least one strong biometric enrolled.
  Future<bool> isAvailable();

  /// Wraps [secret] after a biometric prompt. The wrapped blob, or null when cancelled.
  Future<String?> enroll(List<int> secret, String title);

  /// Unwraps [blob] after a biometric prompt. Null when cancelled; throws [BioInvalidated] when biometrics changed.
  Future<List<int>?> unlock(String blob, String title);

  /// Deletes the Keystore key.
  Future<void> remove();
}

class KeystoreBiometric implements BiometricAuth {
  KeystoreBiometric(this._native);
  final LifeNative _native;
  static const name = 'applock';

  @override
  Future<bool> isAvailable() => _native.biometricAvailable();
  @override
  Future<String?> enroll(List<int> secret, String title) => _native.bioEnroll(name, secret, title: title);
  @override
  Future<List<int>?> unlock(String blob, String title) => _native.bioUnlock(name, blob, title: title);
  @override
  Future<void> remove() => _native.bioRemove(name);
}

/// FLAG_SECURE for the lock (reason "lock"). An interface so tests can watch it.
abstract class SecureFlag {
  Future<void> set(bool on);
}

class LockSecureFlag implements SecureFlag {
  const LockSecureFlag();
  @override
  Future<void> set(bool on) => SecureWindow.set('lock', on);
}

final lockStorageProvider = Provider<LockStorage>((_) => SecureLockStorage());
final biometricProvider = Provider<BiometricAuth>((ref) => KeystoreBiometric(ref.read(lifeNativeProvider)));
final pinHasherProvider = Provider<PinHasher>((_) => const PinHasher());
final secureFlagProvider = Provider<SecureFlag>((_) => const LockSecureFlag());
final lockClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// Monotonic time for PIN waits: changing the phone's clock cannot shorten a wait.
final _monoWatch = Stopwatch()..start();
final lockMonoClockProvider = Provider<Duration Function()>((_) => () => _monoWatch.elapsed);

/// Whether someone is signed in (the lock only guards a signed-in app).
final lockSignedInProvider = Provider<bool Function()>(
  (_) => () {
    try {
      return Supabase.instance.client.auth.currentSession != null;
    } catch (_) {
      return false;
    }
  },
);

/// Sign-out used by "Quên mã PIN?" and the 15th wrong PIN (wipes LiMa's local copies, like Đăng xuất).
final lockSignOutProvider = Provider<Future<void> Function()>((ref) => () => LimaAccount(ref.read(limaApiProvider)).signOut());
