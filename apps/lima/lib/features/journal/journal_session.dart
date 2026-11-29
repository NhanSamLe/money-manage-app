import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The unlocked journal data key, in memory only, shared by the journal and the mindset tools (all their entries are
/// end-to-end encrypted with it). Cleared when the journal locks (1 minute in the background) or on sign-out.
class JournalKey extends Notifier<SecretKey?> {
  @override
  SecretKey? build() => null;
  void set(SecretKey? k) => state = k;
}

final journalKeyProvider = NotifierProvider<JournalKey, SecretKey?>(JournalKey.new);
