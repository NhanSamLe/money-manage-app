import '../core/format.dart';
import 'notices.dart';

/// Messenger & Zalo reply reminders, entirely on device.
/// Tracks incoming 1:1 conversations (sender name + time + a short hash of the text; the text is not stored).
/// Group chats and the owner's work groups ("Nhóm công việc") are excluded. A conversation counts as answered when the
/// owner replies (MessagingStyle shows their own message) or its notification is dismissed after the owner opened the
/// app (removal reason "click" / "app cancel"). Limitation: only messages that arrive as notifications while the
/// listener is on; no history.
class PendingChat {
  const PendingChat({required this.app, required this.sender, required this.conversationKey, required this.since, required this.textHash, required this.notificationKey, required this.canReply});

  factory PendingChat.fromJson(Map<String, Object?> j) => PendingChat(
    app: NoticeApp.values.byName('${j['app']}'),
    sender: '${j['sender']}',
    conversationKey: '${j['conversationKey']}',
    since: DateTime.fromMillisecondsSinceEpoch((j['since'] as num).toInt()),
    textHash: '${j['textHash']}',
    notificationKey: '${j['notificationKey']}',
    canReply: j['canReply'] == true,
  );

  final NoticeApp app;
  final String sender;
  final String conversationKey;
  final DateTime since; // first unanswered message
  final String textHash;
  final String notificationKey;
  final bool canReply;

  PendingChat copyWith({String? textHash, String? notificationKey, bool? canReply}) => PendingChat(
    app: app,
    sender: sender,
    conversationKey: conversationKey,
    since: since,
    textHash: textHash ?? this.textHash,
    notificationKey: notificationKey ?? this.notificationKey,
    canReply: canReply ?? this.canReply,
  );

  Map<String, Object?> toJson() => {
    'app': app.name,
    'sender': sender,
    'conversationKey': conversationKey,
    'since': since.millisecondsSinceEpoch,
    'textHash': textHash,
    'notificationKey': notificationKey,
    'canReply': canReply,
  };
}

class ReplyTracker {
  ReplyTracker({this.delay = const Duration(hours: 3), Set<String>? workGroups, Map<String, PendingChat>? pending})
    : workGroups = workGroups ?? {},
      pending = pending ?? {};

  /// How long a message may stay unanswered before a reminder (configurable; default 3 hours).
  final Duration delay;

  /// Owner-managed group names excluded from reminders and suggestions.
  final Set<String> workGroups;
  final Map<String, PendingChat> pending;

  /// Android NotificationListenerService removal reasons that mean the owner acted on the chat.
  static const _reasonClick = 1;
  static const _reasonAppCancel = 8;

  static String _n(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// True for group conversations or any chat whose title matches an owner-listed work group.
  bool excluded(NoticeEvent e) {
    if (e.isGroup) return true;
    final title = _n(e.conversationTitle ?? '');
    final sender = _n(e.title);
    // Zalo / Messenger group notifications usually title them "Group: sender" or carry a conversation title that
    // differs from the sender.
    if (title.isNotEmpty && title != sender) return true;
    if (RegExp(r'^.+:\s').hasMatch(e.title) && e.package == 'com.zing.zalo') return true;
    return workGroups.any((g) {
      final x = _n(g);
      return x.isNotEmpty && (title.contains(x) || sender.contains(x));
    });
  }

  static String conversationKeyOf(NoticeEvent e) => shortHash('${e.package}|${_n(e.conversationTitle ?? e.title)}');

  void handle(NoticeEvent e) {
    final app = noticeAppOf(e.package);
    if (app == null || app == NoticeApp.gmail) return;
    final key = conversationKeyOf(e);
    if (e.type == 'removed') {
      if (e.removalReason == _reasonClick || e.removalReason == _reasonAppCancel) pending.remove(key);
      return;
    }
    if (excluded(e)) {
      pending.remove(key);
      return;
    }
    if (e.fromSelf) {
      pending.remove(key);
      return;
    }
    final prev = pending[key];
    pending[key] = prev == null
        ? PendingChat(app: app, sender: e.title.trim(), conversationKey: key, since: e.at, textHash: shortHash(e.text), notificationKey: e.key, canReply: e.hasReplyAction)
        : prev.copyWith(textHash: shortHash(e.text), notificationKey: e.key, canReply: e.hasReplyAction);
  }

  static bool isQuiet(DateTime t) => t.hour >= 23 || t.hour < 7;

  /// Next moment a reminder may be shown (quiet hours 23:00-06:59 move it to 07:00).
  static DateTime deferQuiet(DateTime t) {
    if (!isQuiet(t)) return t;
    final day = t.hour >= 23 ? DateTime(t.year, t.month, t.day + 1) : DateTime(t.year, t.month, t.day);
    return DateTime(day.year, day.month, day.day, 7);
  }

  /// Chats overdue at [now] (empty during quiet hours).
  List<PendingChat> due(DateTime now) {
    if (isQuiet(now)) return const [];
    return pending.values.where((p) => now.difference(p.since) >= delay).toList()..sort((a, b) => a.since.compareTo(b.since));
  }

  /// One batched reminder text, one line per chat (no "·" separators).
  static String? reminderText(List<PendingChat> chats) {
    if (chats.isEmpty) return null;
    final lines = chats.take(5).map((c) => 'Bạn chưa trả lời ${c.sender} (${noticeAppLabel(c.app)}) từ ${Fmt.time(c.since)}').toList();
    if (chats.length > 5) lines.add('Và ${chats.length - 5} cuộc trò chuyện khác');
    return lines.join('\n');
  }
}
