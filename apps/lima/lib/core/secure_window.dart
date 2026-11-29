import 'package:flutter/services.dart';

/// FLAG_SECURE (no screenshots, blank recents thumbnail) shared by every screen that needs it: the app lock, password
/// screens, the journal, the vault and message previews. Each screen holds its own reason, so one screen closing
/// never clears the flag another still needs. Without the Android channel (tests, other activities) it is a no-op.
class SecureWindow {
  SecureWindow._();
  static const _ch = MethodChannel('lima/secure');
  static final _reasons = <String>{};
  static bool? _applied;

  static bool get on => _reasons.isNotEmpty;
  static Set<String> get reasons => Set.unmodifiable(_reasons);

  static Future<void> hold(String reason) => set(reason, true);
  static Future<void> release(String reason) => set(reason, false);

  static Future<void> set(String reason, bool wanted) async {
    wanted ? _reasons.add(reason) : _reasons.remove(reason);
    final want = _reasons.isNotEmpty;
    if (_applied == want) return;
    _applied = want;
    try {
      await _ch.invokeMethod<void>('secure', {'on': want});
    } catch (_) {
      // No channel here: nothing to do.
    }
  }
}
