import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/api.dart';
import '../../core/providers.dart';

/// First-run setup completion, remembered on this phone per account (Supabase user id, never the email), so the
/// setup shows once per account. Kept across sign-out on purpose.
class OnboardingStore {
  OnboardingStore(this._store);
  final LimaStore _store;

  static String _key(String userId) => 'onboarded_${userId.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '')}';

  Future<bool> done(String? userId) async {
    if (userId == null || userId.isEmpty) return true; // signed out: nothing to set up
    try {
      return await _store.read(_key(userId)) == '1';
    } catch (_) {
      return true; // storage trouble: never trap the owner in the setup
    }
  }

  Future<void> markDone(String? userId) async {
    if (userId == null || userId.isEmpty) return;
    await _store.write(_key(userId), '1');
  }
}

final onboardingStoreProvider = Provider<OnboardingStore>((ref) => OnboardingStore(ref.read(limaApiProvider).store));

/// The signed-in Supabase user id (null when signed out or in tests without Supabase).
final currentUserIdProvider = Provider<String? Function()>(
  (_) => () {
    try {
      return Supabase.instance.client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  },
);

/// Where to go after sign-in / splash: the first-run setup once, otherwise Hôm nay.
Future<String> homeOrSetup(WidgetRef ref) async {
  final done = await ref.read(onboardingStoreProvider).done(ref.read(currentUserIdProvider)());
  return done ? '/' : '/setup';
}
