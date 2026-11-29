import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/life_native.dart' show BioInvalidated;
import 'lock_services.dart';
import 'pin_hasher.dart';

/// How long LiMa may stay in the background before it asks for the PIN again (same choices as MoMa).
enum LockDelay {
  m15(15, 'Sau 15 phút'),
  m30(30, 'Sau 30 phút'),
  h1(60, 'Sau 1 giờ'),
  h2(120, 'Sau 2 giờ');

  const LockDelay(this.minutes, this.label);
  final int minutes;
  final String label;
  Duration get duration => Duration(minutes: minutes);

  static LockDelay fromMinutes(int? m) => values.firstWhere((d) => d.minutes == m, orElse: () => LockDelay.m30);
}

class LockConfig {
  const LockConfig({this.pinHash, this.bioCheck, this.delay = LockDelay.m30, this.hideRecents = false});
  final String? pinHash;

  /// SHA-256 of the random secret the biometric Keystore key wraps; set = fingerprint / face unlock is on.
  final String? bioCheck;
  final LockDelay delay;
  final bool hideRecents;

  bool get enabled => pinHash != null;
  bool get biometric => bioCheck != null;

  LockConfig copyWith({String? pinHash, bool clearPin = false, String? bioCheck, bool clearBio = false, LockDelay? delay, bool? hideRecents}) => LockConfig(
        pinHash: clearPin ? null : (pinHash ?? this.pinHash),
        bioCheck: clearBio ? null : (bioCheck ?? this.bioCheck),
        delay: delay ?? this.delay,
        hideRecents: hideRecents ?? this.hideRecents,
      );

  String encode() => jsonEncode({'pin': pinHash, 'bio': bioCheck, 'delay': delay.minutes, 'hide': hideRecents});

  static LockConfig decode(String? s) {
    if (s == null || s.isEmpty) return const LockConfig();
    final m = jsonDecode(s) as Map<String, dynamic>;
    final bio = m['bio'];
    return LockConfig(
      pinHash: m['pin'] as String?,
      bioCheck: bio is String && bio.isNotEmpty ? bio : null,
      delay: LockDelay.fromMinutes(m['delay'] as int?),
      hideRecents: m['hide'] == true,
    );
  }
}

class LockState {
  const LockState({this.loaded = false, this.config = const LockConfig(), this.locked = false, this.failures = 0, this.coolUntil});
  final bool loaded;
  final LockConfig config;
  final bool locked;

  /// Consecutive wrong PINs (reset by a correct PIN or biometric).
  final int failures;

  /// While set and in the future, PIN entry is disabled (display only; the real wait runs on the monotonic clock).
  final DateTime? coolUntil;

  bool get enabled => config.enabled;

  LockState copyWith({bool? loaded, LockConfig? config, bool? locked, int? failures, DateTime? coolUntil, bool clearCool = false}) => LockState(
        loaded: loaded ?? this.loaded,
        config: config ?? this.config,
        locked: locked ?? this.locked,
        failures: failures ?? this.failures,
        coolUntil: clearCool ? null : (coolUntil ?? this.coolUntil),
      );
}

/// Result of a PIN check.
class PinCheck {
  const PinCheck._(this.ok, this.remaining, this.waitUntil, {this.relogin = false});
  const PinCheck.ok() : this._(true, 0, null);
  const PinCheck.wrong(int remaining) : this._(false, remaining, null);
  const PinCheck.cooling(DateTime until) : this._(false, 0, until);

  /// Too many wrong PINs: the lock was cleared and the owner was signed out.
  const PinCheck.relogin() : this._(false, 0, null, relogin: true);
  final bool ok;
  final int remaining;
  final DateTime? waitUntil;
  final bool relogin;
}

enum BioResult { ok, cancelled, invalidated, off }

const kLockConfigKey = 'app_lock';
const kLockAttemptsKey = 'app_lock_attempts';
const kLockLastActiveKey = 'app_lock_last_active';
const kLockBioBlobKey = 'app_lock_bio';

final lockControllerProvider = NotifierProvider<LockController, LockState>(LockController.new);

/// App lock state machine (same rules as MoMa): cold start locks, coming back after the chosen delay locks, PIN or
/// biometric unlocks; 5 wrong PINs wait 10 s, every further one doubles up to 5 min, the 15th signs out.
class LockController extends Notifier<LockState> {
  late LockStorage _store;
  late PinHasher _hasher;
  late DateTime Function() _now;
  late Duration Function() _mono;
  late Future<void> _ready;

  Duration? _coolUntilMono;
  DateTime? _backgroundSince;
  bool _bioInProgress = false;

  Future<void> get ready => _ready;

  @override
  LockState build() {
    _store = ref.read(lockStorageProvider);
    _hasher = ref.read(pinHasherProvider);
    _now = ref.read(lockClockProvider);
    _mono = ref.read(lockMonoClockProvider);
    _ready = _load();
    return const LockState();
  }

  Future<void> _load() async {
    var cfg = const LockConfig();
    var failures = 0;
    Duration? wait;
    try {
      cfg = LockConfig.decode(await _store.read(kLockConfigKey));
    } on Object {
      // Fail closed: we cannot tell whether a PIN guards LiMa, so end the session; the password sign-in proves the owner.
      state = const LockState(loaded: true);
      if (ref.read(lockSignedInProvider)()) {
        try {
          await ref.read(lockSignOutProvider)();
        } on Object {
          // best effort
        }
      }
      return;
    }
    try {
      final a = await _store.read(kLockAttemptsKey);
      if (a != null) {
        final m = jsonDecode(a) as Map<String, dynamic>;
        failures = (m['n'] as int?) ?? 0;
        final ms = m['wait_ms'] as int?;
        if (ms != null && ms > 0) wait = Duration(milliseconds: ms);
      }
    } on Object {
      // Unreadable attempt counter: assume the first wait rather than a clean slate (fail closed).
      failures = AttemptPolicy.freeAttempts;
      wait = AttemptPolicy.cooldown;
    }
    // A restart never shortens a wait: the remaining time is counted again from now on the monotonic clock.
    _coolUntilMono = wait == null ? null : _mono() + wait;
    final locked = cfg.enabled && ref.read(lockSignedInProvider)();
    unawaited(ref.read(secureFlagProvider).set(cfg.hideRecents || cfg.enabled));
    state = LockState(loaded: true, config: cfg, locked: locked, failures: failures, coolUntil: wait == null ? null : _now().add(wait));
  }

  // ---- lifecycle -------------------------------------------------------------------------------

  void onLifecycle(AppLifecycleState s) {
    if (_bioInProgress) return;
    switch (s) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (_backgroundSince == null) {
          _backgroundSince = _now();
          if (state.enabled && !state.locked) unawaited(_markActive());
        }
      case AppLifecycleState.resumed:
        final since = _backgroundSince;
        _backgroundSince = null;
        if (since == null || !state.enabled || state.locked) return;
        if (!ref.read(lockSignedInProvider)()) return;
        if (_now().difference(since) >= state.config.delay.duration) state = state.copyWith(locked: true);
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// A fresh password sign-in proves identity; signing out leaves nothing to guard.
  void onAuthChanged() {
    _backgroundSince = null;
    if (state.locked) state = state.copyWith(locked: false);
  }

  Future<void> _markActive() => _store.write(kLockLastActiveKey, '${_now().millisecondsSinceEpoch}').catchError((Object _) {});

  /// LiMa was unlocked within the chosen delay (used by the home-screen quick-log overlay).
  Future<bool> recentlyActive() async {
    await _ready;
    if (!state.enabled) return true;
    try {
      final v = int.tryParse(await _store.read(kLockLastActiveKey) ?? '');
      if (v == null) return false;
      final age = _now().difference(DateTime.fromMillisecondsSinceEpoch(v));
      return !age.isNegative && age < state.config.delay.duration;
    } on Object {
      return false;
    }
  }

  // ---- unlocking -------------------------------------------------------------------------------

  /// Checks the PIN against the stored hash with throttling. Does not change [LockState.locked].
  Future<PinCheck> checkPin(String pin) async {
    await _ready;
    final hash = state.config.pinHash;
    if (hash == null) return const PinCheck.ok();
    final end = _coolUntilMono;
    if (end != null) {
      final left = end - _mono();
      if (left > Duration.zero) {
        final until = _now().add(left);
        state = state.copyWith(coolUntil: until);
        return PinCheck.cooling(until);
      }
      _coolUntilMono = null;
      state = state.copyWith(clearCool: true);
    }
    // This try is recorded as wrong BEFORE the (slow) check, so killing the app mid-check cannot give free tries.
    // A correct PIN clears it right after. If it cannot be recorded, nothing is checked.
    final n = state.failures + 1;
    final wait = AttemptPolicy.cooldownAfter(n);
    try {
      await _writeAttempts(n, wait);
    } on Object {
      final until = _now().add(AttemptPolicy.cooldown);
      _coolUntilMono = _mono() + AttemptPolicy.cooldown;
      state = state.copyWith(coolUntil: until);
      return PinCheck.cooling(until);
    }
    if (await _hasher.verify(pin, hash)) {
      await _resetAttempts();
      return const PinCheck.ok();
    }
    if (AttemptPolicy.mustRelogin(n)) {
      await forgotPin();
      return const PinCheck.relogin();
    }
    _coolUntilMono = wait == null ? null : _mono() + wait;
    final next = wait == null ? null : _now().add(wait);
    state = state.copyWith(failures: n, coolUntil: next);
    return next != null ? PinCheck.cooling(next) : PinCheck.wrong(AttemptPolicy.remaining(n));
  }

  Future<PinCheck> unlockWithPin(String pin) async {
    final r = await checkPin(pin);
    if (r.ok) _unlock();
    return r;
  }

  /// System fingerprint / face prompt; unlocks only when the Keystore secret comes back and matches.
  Future<BioResult> unlockWithBiometric() async {
    await _ready;
    final check = state.config.bioCheck;
    if (check == null) return BioResult.off;
    if (_bioInProgress) return BioResult.cancelled;
    _bioInProgress = true;
    List<int>? secret;
    try {
      final blob = await _store.read(kLockBioBlobKey);
      if (blob == null) {
        await _dropBiometric();
        return BioResult.invalidated;
      }
      secret = await ref.read(biometricProvider).unlock(blob, 'Mở khóa LiMa');
    } on BioInvalidated {
      await _dropBiometric();
      return BioResult.invalidated;
    } on Object {
      return BioResult.cancelled;
    } finally {
      _bioInProgress = false;
    }
    if (secret == null || !_sameHash(secret, check)) return BioResult.cancelled;
    await _resetAttempts();
    _unlock();
    return BioResult.ok;
  }

  static String _hashOf(List<int> b) => sha256.convert(b).toString();

  static bool _sameHash(List<int> secret, String expected) {
    final a = _hashOf(secret);
    if (a.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return diff == 0;
  }

  void _unlock() {
    _backgroundSince = null;
    state = state.copyWith(locked: false);
    unawaited(_markActive());
  }

  Future<void> _resetAttempts() async {
    _coolUntilMono = null;
    state = state.copyWith(failures: 0, clearCool: true);
    try {
      await _store.delete(kLockAttemptsKey);
    } on Object {
      // best effort
    }
  }

  /// Stores the failure count and the wait length (not a wall-clock time, which the owner could move).
  Future<void> _writeAttempts(int n, Duration? wait) => _store.write(kLockAttemptsKey, jsonEncode({'n': n, 'wait_ms': wait?.inMilliseconds ?? 0}));

  // ---- settings --------------------------------------------------------------------------------

  Future<void> _saveConfig(LockConfig c) async {
    await _store.write(kLockConfigKey, c.encode());
    state = state.copyWith(config: c);
  }

  /// Turns the lock on with a new PIN (already confirmed by the caller).
  Future<void> enable(String pin) async {
    await _ready;
    final h = await _hasher.hash(pin);
    await _saveConfig(state.config.copyWith(pinHash: h));
    await _resetAttempts();
    await ref.read(secureFlagProvider).set(true);
    _unlock();
  }

  /// Replaces the PIN (caller verified the old one with [checkPin]).
  Future<void> changePin(String pin) async {
    await _ready;
    final h = await _hasher.hash(pin);
    await _saveConfig(state.config.copyWith(pinHash: h));
  }

  /// Turns the lock off (caller verified the PIN). Keeps the "hide in recents" choice.
  Future<void> disable() async {
    await _ready;
    await _dropBiometric();
    await _saveConfig(state.config.copyWith(clearPin: true, clearBio: true));
    await _resetAttempts();
    await ref.read(secureFlagProvider).set(state.config.hideRecents);
    _unlock();
  }

  /// Turns fingerprint / face unlock on: a random secret is wrapped by a Keystore key behind a biometric prompt;
  /// only its hash is kept in the lock settings. False when unavailable or cancelled.
  Future<bool> enableBiometric() async {
    await _ready;
    if (!state.enabled) return false;
    final bio = ref.read(biometricProvider);
    if (!await bio.isAvailable()) return false;
    final r = Random.secure();
    final secret = List<int>.generate(32, (_) => r.nextInt(256));
    final String? blob;
    try {
      blob = await bio.enroll(secret, 'Bật mở khóa bằng vân tay hoặc khuôn mặt');
    } on Object {
      return false;
    }
    if (blob == null) return false;
    await _store.write(kLockBioBlobKey, blob);
    await _saveConfig(state.config.copyWith(bioCheck: _hashOf(secret)));
    return true;
  }

  Future<void> disableBiometric() async {
    await _ready;
    await _dropBiometric();
  }

  Future<void> _dropBiometric() async {
    try {
      await _store.delete(kLockBioBlobKey);
      await ref.read(biometricProvider).remove();
    } on Object {
      // best effort
    }
    if (state.config.biometric) {
      try {
        await _saveConfig(state.config.copyWith(clearBio: true));
      } on Object {
        state = state.copyWith(config: state.config.copyWith(clearBio: true));
      }
    }
  }

  Future<void> setDelay(LockDelay d) async => _saveConfig(state.config.copyWith(delay: d));

  Future<void> setHideRecents(bool on) async {
    await _saveConfig(state.config.copyWith(hideRecents: on));
    await ref.read(secureFlagProvider).set(on || state.config.enabled);
  }

  /// "Quên mã PIN?": clears the lock and signs out; the owner signs in again with the password.
  Future<void> forgotPin() async {
    await _ready;
    final keep = LockConfig(hideRecents: state.config.hideRecents);
    try {
      await _store.write(kLockConfigKey, keep.encode());
      await _store.delete(kLockAttemptsKey);
      await _store.delete(kLockLastActiveKey);
      await _store.delete(kLockBioBlobKey);
      await ref.read(biometricProvider).remove();
    } on Object {
      // best effort
    }
    state = state.copyWith(config: keep, locked: false, failures: 0, clearCool: true);
    _coolUntilMono = null;
    unawaited(ref.read(secureFlagProvider).set(keep.hideRecents));
    await ref.read(lockSignOutProvider)();
  }
}
