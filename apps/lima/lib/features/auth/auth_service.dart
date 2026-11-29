import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api.dart';
import '../../core/life_native.dart';
import '../../core/providers.dart';
import '../../core/reminders.dart';
import '../../integrations/native_bridge.dart';
import '../profile/avatar.dart' show AvatarStore;

/// Auth glue between Supabase Auth (credentials) and the shared MoMa / LiMa API (owner binding + this device's row).
/// One account for both apps: signing up here creates the same owner account MoMa uses, and vice versa.
class LimaAccount {
  LimaAccount(this._api, {LifeNative? native, IntegrationsNative? integrations})
      : _native = native ?? const ChannelLifeNative(),
        _ints = integrations ?? const ChannelNative();
  final LimaApi _api;
  final LifeNative _native;
  final IntegrationsNative _ints;
  GoTrueClient get _auth => Supabase.instance.client.auth;

  static final _offline = ApiException('OFFLINE', 'Không kết nối được máy chủ. Vui lòng thử lại.');

  Future<void> signIn(String email, String password) async {
    try {
      await _auth.signInWithPassword(email: email.trim(), password: password);
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException catch (e) {
      throw _map(e, wrongCurrent: true, signIn: true);
    } on SocketException {
      throw _offline;
    }
    try {
      await registerDevice();
    } on ApiException {
      await _auth.signOut();
      rethrow;
    }
  }

  /// Sign-up step 1: the server mails a one-time code, only for the owner email the service is set up for.
  Future<void> startSignup(String email) async {
    try {
      await _api.post('/setup/start', {'email': email.trim()}, queueOffline: false);
    } on ApiException catch (e) {
      if (e.code == 'SETUP_ALREADY_BOUND') {
        throw ApiException('SETUP_ALREADY_BOUND', 'Tài khoản đã được tạo.\nHãy đăng nhập bằng tài khoản MoMa / LiMa của bạn.');
      }
      rethrow;
    }
  }

  /// Sign-up step 2: verify the emailed code, set the password, bind the owner and register this device.
  Future<void> completeSetup({required String email, required String code, required String password, required String displayName}) async {
    try {
      await _auth.verifyOTP(email: email.trim(), token: code.trim(), type: OtpType.invite);
      await _auth.updateUser(UserAttributes(password: password));
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException {
      throw ApiException('BAD_CODE', 'Mã xác nhận không đúng hoặc đã hết hạn.');
    }
    await _api.post('/setup/claim', {'display_name': displayName.trim()}, queueOffline: false);
    await registerDevice();
  }

  /// "Quên mật khẩu" step 1: Supabase mails a recovery code.
  Future<void> sendReset(String email) async {
    try {
      await _auth.resetPasswordForEmail(email.trim());
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException catch (e) {
      throw _map(e);
    }
  }

  /// "Quên mật khẩu" step 2: the code signs in, the new password is set, this device is registered.
  Future<void> resetWithCode({required String email, required String code, required String password}) async {
    try {
      await _auth.verifyOTP(email: email.trim(), token: code.trim(), type: OtpType.recovery);
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException {
      throw ApiException('BAD_CODE', 'Mã xác nhận không đúng hoặc đã hết hạn.');
    }
    try {
      await _auth.updateUser(UserAttributes(password: password));
    } on AuthException catch (e) {
      throw _map(e);
    }
    await registerDevice();
  }

  Future<void> registerDevice() async {
    await _api.post('/devices/register', {'device_id': await _api.store.deviceId(), 'label': 'LiMa'}, queueOffline: false);
  }

  /// Verifies [current] by signing in again, then sets [next]. Throws [ApiException] with a short message.
  Future<void> changePassword({required String current, required String next}) async {
    final mail = _auth.currentUser?.email;
    if (mail == null || mail.isEmpty) throw ApiException('NO_EMAIL', 'Không xác định được email đăng nhập.');
    try {
      await _auth.signInWithPassword(email: mail, password: current);
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException catch (e) {
      throw _map(e, wrongCurrent: true);
    } on SocketException {
      throw _offline;
    }
    // Signing in again starts a new session: bind it to this device like a normal sign-in does.
    await registerDevice();
    try {
      await _auth.updateUser(UserAttributes(password: next));
    } on AuthRetryableFetchException {
      throw _offline;
    } on AuthException catch (e) {
      throw _map(e);
    } on SocketException {
      throw _offline;
    }
  }

  /// Signs out and forgets LiMa's local copies: cached reads, the offline outbox, home-screen widget data, queued
  /// mail / chat metadata and scheduled reminders. The journal and vault keys never leave the phone and stay as
  /// they are (their data is end-to-end encrypted; the in-memory journal key is cleared by the auth listener).
  Future<void> signOut() async {
    try {
      await _auth.signOut();
    } catch (_) {
      // Local sign-out still happens inside supabase_flutter; continue wiping.
    }
    for (final job in <Future<void> Function()>[
      () async => _api.cache?.clear(),
      _native.widgetsClear,
      () => _ints.wipe('mail'),
      () => _ints.wipe('replies'),
      LimaReminders.clear,
      AvatarStore().clear, // the shared profile photo stays on the server only
    ]) {
      try {
        await job();
      } catch (_) {}
    }
  }

  static ApiException _map(AuthException e, {bool wrongCurrent = false, bool signIn = false}) {
    final code = e.code ?? '';
    if (code == 'same_password') return ApiException(code, 'Mật khẩu mới cần khác mật khẩu hiện tại.');
    if (code == 'weak_password') return ApiException(code, 'Mật khẩu mới chưa đủ mạnh.');
    if (code == 'over_request_rate_limit' || code == 'over_email_send_rate_limit' || e.statusCode == '429') {
      return ApiException('RATE_LIMIT', 'Bạn thử quá nhiều lần. Vui lòng đợi ít phút.');
    }
    if (signIn) return ApiException('BAD_CREDENTIALS', 'Email hoặc mật khẩu không đúng.');
    if (wrongCurrent) return ApiException('BAD_CREDENTIALS', 'Mật khẩu hiện tại không đúng.');
    return ApiException('AUTH_FAILED', 'Không thực hiện được. Vui lòng thử lại.');
  }
}

/// Sign-in facts and credential actions the profile page needs, behind a seam so widget tests can fake them.
abstract class OwnerAccount {
  String? get email;
  String? get userId;
  String? get createdAt;
  Future<void> changePassword({required String current, required String next});
  Future<void> signOut();
}

class SupabaseOwnerAccount implements OwnerAccount {
  SupabaseOwnerAccount(this._api);
  final LimaApi _api;
  User? get _user {
    try {
      return Supabase.instance.client.auth.currentUser;
    } catch (_) {
      return null;
    }
  }

  @override
  String? get email => _user?.email;
  @override
  String? get userId => _user?.id;
  @override
  String? get createdAt => _user?.createdAt;
  @override
  Future<void> changePassword({required String current, required String next}) => LimaAccount(_api).changePassword(current: current, next: next);
  @override
  Future<void> signOut() => LimaAccount(_api).signOut();
}

final ownerAccountProvider = Provider<OwnerAccount>((ref) => SupabaseOwnerAccount(ref.watch(limaApiProvider)));

/// GET /v1/profile (shared with MoMa: display name, version, created_at).
final profileProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  final data = await ref.watch(limaApiProvider).get('/profile');
  return (data as Map).cast<String, dynamic>();
});
