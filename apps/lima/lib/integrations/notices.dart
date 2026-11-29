/// Notification events forwarded by the native listener (LimaNotificationListener.kt).
/// Privacy (D-031): only Gmail, Messenger and Zalo are read, only while their toggle is on; message text never leaves
/// the phone except the one chat the owner opens for suggested replies (with consent). Everything here is on device.
library;

/// Short non-cryptographic hash for dedupe (FNV-1a 64 over UTF-16 code units): the text itself is never stored.
/// Identical to ChatTracker.shortHash in Kotlin so conversation keys match on both sides.
String shortHash(String s) {
  var h = 0xcbf29ce484222325; // wraps to a negative int64; multiplication wraps mod 2^64 like Kotlin's ULong
  for (final c in s.codeUnits) {
    h ^= c;
    h *= 0x100000001b3;
  }
  String half(int v) => (v & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  return half(h >> 32) + half(h);
}

enum NoticeApp { gmail, messenger, zalo }

NoticeApp? noticeAppOf(String package) => switch (package) {
  'com.google.android.gm' => NoticeApp.gmail,
  'com.facebook.orca' => NoticeApp.messenger,
  'com.zing.zalo' => NoticeApp.zalo,
  _ => null,
};

String noticeAppLabel(NoticeApp a) => switch (a) {
  NoticeApp.gmail => 'Gmail',
  NoticeApp.messenger => 'Messenger',
  NoticeApp.zalo => 'Zalo',
};

/// One posted / removed notification as the native side reports it.
class NoticeEvent {
  const NoticeEvent({
    required this.type,
    required this.package,
    required this.key,
    required this.at,
    this.title = '',
    this.text = '',
    this.subText = '',
    this.conversationTitle,
    this.isGroup = false,
    this.hasReplyAction = false,
    this.fromSelf = false,
    this.removalReason,
  });

  factory NoticeEvent.fromMap(Map<Object?, Object?> m) => NoticeEvent(
    type: '${m['type']}',
    package: '${m['package']}',
    key: '${m['key']}',
    at: DateTime.fromMillisecondsSinceEpoch((m['at'] as num?)?.toInt() ?? 0),
    title: '${m['title'] ?? ''}',
    text: '${m['text'] ?? ''}',
    subText: '${m['subText'] ?? ''}',
    conversationTitle: m['conversationTitle'] as String?,
    isGroup: m['isGroup'] == true,
    hasReplyAction: m['hasReplyAction'] == true,
    fromSelf: m['fromSelf'] == true,
    removalReason: (m['removalReason'] as num?)?.toInt(),
  );

  /// "posted" or "removed".
  final String type;
  final String package;

  /// Native notification key (used to send a reply through its RemoteInput while it is still active).
  final String key;
  final DateTime at;
  final String title; // Messenger/Zalo: sender; Gmail: sender
  final String text; // Messenger/Zalo: last message; Gmail: subject + snippet
  final String subText;
  final String? conversationTitle;
  final bool isGroup;
  final bool hasReplyAction;

  /// The newest MessagingStyle message was sent by the owner (they replied elsewhere).
  final bool fromSelf;
  final int? removalReason;
}
