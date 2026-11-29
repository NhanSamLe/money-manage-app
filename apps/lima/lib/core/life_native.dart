import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Phase-2 bridge to Android (kotlin/vn/lima/app/life + widgets). An interface so tests use [FakeLifeNative]-style
/// fakes. Payloads are never logged on either side.
abstract class LifeNative {
  // ---- voice (system recognizer; LiMa never records audio itself)
  Future<String?> listen({String prompt = 'Nói với LiMa'});

  // ---- sensitive clipboard (vault)
  Future<bool> copySensitive(String text, {Duration clearAfter = const Duration(seconds: 30)});
  Future<bool> clearClipboard();

  // ---- biometric key (Keystore, invalidated when biometrics change)
  Future<bool> biometricAvailable();

  /// Wraps [secret] with a fresh Keystore key after a biometric prompt. Returns the wrapped blob (base64) or null.
  Future<String?> bioEnroll(String name, List<int> secret, {String title});

  /// Unwraps after a biometric prompt. Throws [BioInvalidated] when biometrics changed since enrolment.
  Future<List<int>?> bioUnlock(String name, String blob, {String title});
  Future<void> bioRemove(String name);

  // ---- usage access
  Future<bool> usageAccess();
  Future<void> openUsageSettings();

  /// Foreground sessions and unlock times in [from, to) (max 8 days), read live; nothing is kept natively.
  Future<({List<({String pkg, int start, int end})> sessions, List<int> unlocks})?> usageRead(DateTime from, DateTime to);

  // ---- Health Connect
  /// "ok" | "needs_update" | "unavailable"
  Future<String> healthStatus();
  Future<void> healthInstall();
  Future<Set<String>> healthGranted();
  Future<Set<String>> healthRequest(Set<String> kinds);
  Future<Map<String, Object?>?> healthRead(DateTime from, DateTime to);

  // ---- widgets / launch
  Future<void> widgetsUpdate(Map<String, Object?> payload);
  Future<void> widgetsClear();
  Future<List<Map<String, Object?>>> widgetsDrainActions();
  Future<String?> launchRoute();
  Future<bool> launchMic();
  Future<void> finishActivity();
  Future<void> syncLater();
}

class BioInvalidated implements Exception {
  @override
  String toString() => 'Sinh trắc học trên máy đã thay đổi';
}

class ChannelLifeNative implements LifeNative {
  const ChannelLifeNative();
  static const _speech = MethodChannel('lima/speech');
  static const _clip = MethodChannel('lima/clip');
  static const _bio = MethodChannel('lima/biokey');
  static const _usage = MethodChannel('lima/usage');
  static const _health = MethodChannel('lima/health');
  static const _widgets = MethodChannel('lima/widgets');

  Future<T?> _call<T>(MethodChannel ch, String m, [Object? args]) async {
    try {
      return await ch.invokeMethod<T>(m, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> listen({String prompt = 'Nói với LiMa'}) => _call<String>(_speech, 'listen', {'prompt': prompt});

  @override
  Future<bool> copySensitive(String text, {Duration clearAfter = const Duration(seconds: 30)}) async =>
      await _call<bool>(_clip, 'copySensitive', {'text': text, 'clearAfterMs': clearAfter.inMilliseconds}) ?? false;
  @override
  Future<bool> clearClipboard() async => await _call<bool>(_clip, 'clear') ?? false;

  @override
  Future<bool> biometricAvailable() async => await _call<bool>(_bio, 'available') ?? false;
  @override
  Future<String?> bioEnroll(String name, List<int> secret, {String title = 'Bật mở khóa sinh trắc'}) =>
      _call<String>(_bio, 'enroll', {'name': name, 'secret': base64Encode(secret), 'title': title});
  @override
  Future<List<int>?> bioUnlock(String name, String blob, {String title = 'Mở khóa'}) async {
    try {
      final r = await _bio.invokeMethod<String>('unlock', {'name': name, 'blob': blob, 'title': title});
      return r == null ? null : base64Decode(r);
    } on PlatformException catch (e) {
      if (e.code == 'INVALIDATED' || e.code == 'NO_KEY') throw BioInvalidated();
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> bioRemove(String name) => _call<void>(_bio, 'remove', {'name': name});

  @override
  Future<bool> usageAccess() async => await _call<bool>(_usage, 'hasAccess') ?? false;
  @override
  Future<void> openUsageSettings() => _call<void>(_usage, 'openSettings');
  @override
  Future<({List<({String pkg, int start, int end})> sessions, List<int> unlocks})?> usageRead(DateTime from, DateTime to) async {
    final r = await _call<Map<Object?, Object?>>(_usage, 'read', {'from': from.millisecondsSinceEpoch, 'to': to.millisecondsSinceEpoch});
    if (r == null) return null;
    return (
      sessions: [
        for (final s in (r['sessions'] as List? ?? const []))
          if (s is Map) (pkg: '${s['pkg']}', start: (s['start'] as num).toInt(), end: (s['end'] as num).toInt()),
      ],
      unlocks: [for (final u in (r['unlocks'] as List? ?? const [])) (u as num).toInt()],
    );
  }

  @override
  Future<String> healthStatus() async => await _call<String>(_health, 'status') ?? 'unavailable';
  @override
  Future<void> healthInstall() => _call<void>(_health, 'install');
  @override
  Future<Set<String>> healthGranted() async => {for (final x in await _call<List<Object?>>(_health, 'granted') ?? const []) '$x'};
  @override
  Future<Set<String>> healthRequest(Set<String> kinds) async =>
      {for (final x in await _call<List<Object?>>(_health, 'request', {'kinds': kinds.toList()}) ?? const []) '$x'};
  @override
  Future<Map<String, Object?>?> healthRead(DateTime from, DateTime to) async =>
      (await _call<Map<Object?, Object?>>(_health, 'read', {'from': from.millisecondsSinceEpoch, 'to': to.millisecondsSinceEpoch}))?.cast<String, Object?>();

  @override
  Future<void> widgetsUpdate(Map<String, Object?> payload) => _call<void>(_widgets, 'update', {'payload': jsonEncode(payload)});
  @override
  Future<void> widgetsClear() => _call<void>(_widgets, 'clear');
  @override
  Future<List<Map<String, Object?>>> widgetsDrainActions() async =>
      [for (final x in await _call<List<Object?>>(_widgets, 'drainActions') ?? const []) if (x is Map) x.cast<String, Object?>()];
  @override
  Future<String?> launchRoute() => _call<String>(_widgets, 'launchRoute');
  @override
  Future<bool> launchMic() async => await _call<bool>(_widgets, 'launchMic') ?? false;
  @override
  Future<void> finishActivity() => _call<void>(_widgets, 'finish');
  @override
  Future<void> syncLater() => _call<void>(_widgets, 'syncLater');
}

final lifeNativeProvider = Provider<LifeNative>((ref) => const ChannelLifeNative());
