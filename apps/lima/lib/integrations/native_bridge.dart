import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

/// Bridge to the Android side (kotlin/vn/lima/app/integrations). An interface so tests use a fake.
/// Nothing here sends a chat message on its own: [reply] is only called from an explicit tap in the UI.
abstract class IntegrationsNative {
  /// Notification access ("Quyền đọc thông báo") granted to LiMa.
  Future<bool> notificationAccess();
  Future<void> openNotificationAccess();

  /// What the native listener should do. Packages not listed are ignored at the source.
  Future<void> configure({required bool mail, required bool replies, required bool voice, required Set<String> workGroups, required int delayMinutes});

  /// Important-mail candidates queued (encrypted) while LiMa was closed; OTP/security mails are dropped natively.
  Future<List<Map<Object?, Object?>>> drainMail();

  /// Unanswered 1:1 chats tracked natively (sender, time, hash; no message text).
  Future<List<Map<Object?, Object?>>> pendingChats();
  Future<void> dismissChat(String conversationKey);

  /// The latest incoming texts of a chat, read live from its still-active notification (kept only in memory).
  Future<List<String>> recentMessages(String notificationKey);

  /// Sends [text] through the notification's own reply action (RemoteInput). False when that notification is gone.
  Future<bool> reply(String notificationKey, String text);

  /// Fallback when there is no reply action: copy [text] and open the chat app (the owner sends it themselves).
  Future<void> copyAndOpen(String package, String text);

  Future<bool> locationAlways();
  Future<void> requestLocationAlways();
  Future<void> setGeofences(List<Map<String, Object?>> places);
  Future<void> clearGeofences();
  Future<List<Map<Object?, Object?>>> drainGeofence();

  /// Removes everything native stored for a feature ("mail", "replies", "geofence").
  Future<void> wipe(String feature);

  /// "voice" when LiMa was opened from the Quick Settings tile or the voice shortcut (consumed once).
  Future<String?> launchAction();

  /// FLAG_SECURE (no screenshots / recents preview) for screens that show message previews.
  Future<void> secure(bool on);
}

class ChannelNative implements IntegrationsNative {
  const ChannelNative();
  static const _ch = MethodChannel('lima/integrations');
  static const _secure = MethodChannel('lima/secure');

  Future<T?> _call<T>(String m, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on MissingPluginException {
      return null; // not on Android (tests, desktop)
    } on PlatformException {
      return null;
    }
  }

  List<Map<Object?, Object?>> _maps(List<Object?>? l) => [for (final x in l ?? const []) if (x is Map) x];

  @override
  Future<bool> notificationAccess() async => await _call<bool>('notificationAccess') ?? false;
  @override
  Future<void> openNotificationAccess() => _call<void>('openNotificationAccess');
  @override
  Future<void> configure({required bool mail, required bool replies, required bool voice, required Set<String> workGroups, required int delayMinutes}) =>
      _call<void>('configure', {'mail': mail, 'replies': replies, 'voice': voice, 'workGroups': workGroups.toList(), 'delayMinutes': delayMinutes});
  @override
  Future<List<Map<Object?, Object?>>> drainMail() async => _maps(await _call<List<Object?>>('drainMail'));
  @override
  Future<List<Map<Object?, Object?>>> pendingChats() async => _maps(await _call<List<Object?>>('pendingChats'));
  @override
  Future<void> dismissChat(String conversationKey) => _call<void>('dismissChat', {'key': conversationKey});
  @override
  Future<List<String>> recentMessages(String notificationKey) async =>
      [for (final x in await _call<List<Object?>>('recentMessages', {'key': notificationKey}) ?? const []) '$x'];
  @override
  Future<bool> reply(String notificationKey, String text) async => await _call<bool>('reply', {'key': notificationKey, 'text': text}) ?? false;
  @override
  Future<void> copyAndOpen(String package, String text) => _call<void>('copyAndOpen', {'package': package, 'text': text});
  @override
  Future<bool> locationAlways() async {
    try {
      return await Geolocator.checkPermission() == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  /// Android asks "while in use" first; a second request leads to "Luôn cho phép" (ACCESS_BACKGROUND_LOCATION).
  @override
  Future<void> requestLocationAlways() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.whileInUse) p = await Geolocator.requestPermission();
      if (p == LocationPermission.deniedForever || p == LocationPermission.whileInUse) await Geolocator.openAppSettings();
    } catch (_) {}
  }
  @override
  Future<void> setGeofences(List<Map<String, Object?>> places) => _call<void>('setGeofences', {'places': places});
  @override
  Future<void> clearGeofences() => _call<void>('clearGeofences');
  @override
  Future<List<Map<Object?, Object?>>> drainGeofence() async => _maps(await _call<List<Object?>>('drainGeofence'));
  @override
  Future<void> wipe(String feature) => _call<void>('wipe', {'feature': feature});
  @override
  Future<String?> launchAction() => _call<String>('launchAction');
  @override
  Future<void> secure(bool on) async {
    try {
      await _secure.invokeMethod<void>('secure', {'on': on});
    } catch (_) {}
  }
}
