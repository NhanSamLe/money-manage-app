import 'dart:convert';

import '../core/api.dart';
import 'geofence.dart';
import 'integrations_api.dart';
import 'mail_digest.dart';
import 'native_bridge.dart';
import 'notices.dart';
import 'reply_suggest.dart';
import 'reply_tracker.dart';

/// On-device state for the notification-based integrations, in LiMa's Keystore-backed storage (LimaStore).
/// Nothing here is uploaded. Turning a feature off deletes its keys.
class IntegrationsLocal {
  IntegrationsLocal(this.store);
  final LimaStore store;

  Future<Map<String, dynamic>> _json(String k) async {
    final s = await store.read(k);
    if (s == null) return {};
    try {
      return (jsonDecode(s) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  Future<List<MailItem>> mail() async => [for (final m in ((await _json('int_mail'))['items'] as List?) ?? const []) MailItem.fromJson((m as Map).cast())];
  Future<void> saveMail(List<MailItem> items) => store.write('int_mail', jsonEncode({'items': [for (final i in items) i.toJson()]}));
  Future<Map<String, int>> senderWeights() async => (await _json('int_mail_w')).map((k, v) => MapEntry(k, (v as num).toInt()));
  Future<void> saveSenderWeights(Map<String, int> w) => store.write('int_mail_w', jsonEncode(w));

  Future<Set<String>> workGroups() async => {for (final g in ((await _json('int_work'))['groups'] as List?) ?? const []) '$g'};
  Future<void> saveWorkGroups(Set<String> g) => store.write('int_work', jsonEncode({'groups': g.toList()}));

  Future<StyleProfile> style() async => StyleProfile.fromJson((await _json('int_style')).cast());
  Future<void> saveStyle(StyleProfile s) => store.write('int_style', jsonEncode(s.toJson()));

  Future<int> delayMinutes() async => ((await _json('int_reply_cfg'))['delay'] as num?)?.toInt() ?? 180;
  Future<void> saveDelayMinutes(int m) => store.write('int_reply_cfg', jsonEncode({'delay': m}));

  Future<void> wipeMail() async {
    await store.write('int_mail', null);
    await store.write('int_mail_w', null);
  }

  Future<void> wipeReplies() async {
    await store.write('int_style', null);
    await store.write('int_reply_cfg', null);
  }
}

/// Wires the native listener, the on-device logic and the server toggles together.
class IntegrationsService {
  IntegrationsService({required this.api, required this.native, required this.local, Set<String>? contacts}) : contacts = contacts ?? {};

  final IntegrationsApi api;
  final IntegrationsNative native;
  final IntegrationsLocal local;

  /// Normalized names of known people (LiMa/MoMa contacts) - raise a mail's importance.
  final Set<String> contacts;

  IntSettings? settings;
  late final geofence = GeofenceSync(api, native);

  Future<IntSettings> load() async => settings = await api.settings();

  bool on(IntKind k) => settings?.on(k) ?? false;

  /// Pushes the current toggles to the native listener (packages not enabled are ignored at the source).
  Future<void> configureNative() async => native.configure(
    mail: on(IntKind.mailDigest),
    replies: on(IntKind.replyReminder),
    voice: on(IntKind.voice),
    workGroups: await local.workGroups(),
    delayMinutes: await local.delayMinutes(),
  );

  /// Server toggle + local cleanup. Permissions are asked by the UI (with a rationale) BEFORE calling this with on=true.
  Future<void> setEnabled(IntKind k, bool value, {Map<String, Object?>? config}) async {
    if (k == IntKind.geofence && !value) {
      await geofence.disable();
    } else {
      await api.setEnabled(k, value, config: config);
    }
    if (!value) {
      switch (k) {
        case IntKind.mailDigest:
          await local.wipeMail();
          await native.wipe('mail');
        case IntKind.replyReminder:
          await native.wipe('replies');
        case IntKind.replySuggest:
          await local.wipeReplies();
        default:
          break;
      }
    }
    await load();
    await configureNative();
    if (k == IntKind.geofence && value) await geofence.register();
  }

  /// "Thư cần chú ý": drains native candidates, scores them on device, keeps important ones for 7 days.
  Future<List<MailItem>> refreshMail(DateTime now) async {
    final digest = MailDigest(contacts: contacts, senderWeights: await local.senderWeights());
    final items = await local.mail();
    if (on(IntKind.mailDigest)) {
      for (final m in await native.drainMail()) {
        final item = digest.consider(NoticeEvent.fromMap({...m, 'type': 'posted', 'package': 'com.google.android.gm'}));
        if (item != null && !items.any((i) => i.id == item.id)) items.add(item);
      }
    }
    final kept = MailDigest.prune(items, now);
    await local.saveMail(kept);
    return kept;
  }

  Future<void> markMail(MailItem item, {required bool important}) async {
    final digest = MailDigest(contacts: contacts, senderWeights: await local.senderWeights())..learn(item.sender, important: important);
    await local.saveSenderWeights(digest.senderWeights);
    if (!important) await local.saveMail((await local.mail()).where((i) => i.id != item.id).toList());
  }

  /// Unanswered 1:1 chats (tracked natively; this applies the same delay / quiet-hour rules for the in-app list).
  Future<List<PendingChat>> pendingChats(DateTime now) async {
    if (!on(IntKind.replyReminder)) return const [];
    final tracker = ReplyTracker(delay: Duration(minutes: await local.delayMinutes()), workGroups: await local.workGroups());
    for (final m in await native.pendingChats()) {
      final c = PendingChat.fromJson(m.cast());
      tracker.pending[c.conversationKey] = c;
    }
    return tracker.pending.values.where((c) => now.difference(c.since) >= tracker.delay).toList()..sort((a, b) => a.since.compareTo(b.since));
  }

  Future<ReplySuggester> suggester() async => ReplySuggester(
    api: api,
    native: native,
    consent: () => on(IntKind.replySuggest) && settings?.config[IntKind.replySuggest]?['consent'] == true,
    style: await local.style(),
    workGroups: await local.workGroups(),
  );
}
