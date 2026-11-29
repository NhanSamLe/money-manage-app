import 'integrations_api.dart';
import 'native_bridge.dart';
import 'notices.dart';
import 'reply_tracker.dart';

/// Owner's reply style, learned ONLY from replies the owner chose / edited and sent (kept on device).
class StyleProfile {
  const StyleProfile({this.formal = false, this.emoji = false, this.avgLen = 40, this.samples = 0});
  factory StyleProfile.fromJson(Map<String, Object?> j) => StyleProfile(
    formal: j['formal'] == true,
    emoji: j['emoji'] == true,
    avgLen: (j['avgLen'] as num?)?.toInt() ?? 40,
    samples: (j['samples'] as num?)?.toInt() ?? 0,
  );
  final bool formal;
  final bool emoji;
  final int avgLen;
  final int samples;

  static final _formal = RegExp(r'(^|\s)(ạ|anh|chị|dạ|vâng)(\s|$|[.,!?])', caseSensitive: false);
  static final _emoji = RegExp(r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]', unicode: true);

  /// Same rule as the server's updateStyle (moving average over at most 50 samples).
  StyleProfile learn(String chosen) {
    final n = samples.clamp(0, 50);
    final w = 1 / (n + 1);
    return StyleProfile(
      formal: (formal ? 1 : 0) * (1 - w) + (_formal.hasMatch(chosen) ? 1 : 0) * w >= 0.5,
      emoji: (emoji ? 1 : 0) * (1 - w) + (_emoji.hasMatch(chosen) ? 1 : 0) * w >= 0.5,
      avgLen: (avgLen * (1 - w) + chosen.length * w).round().clamp(5, 300),
      samples: samples + 1,
    );
  }

  Map<String, Object?> toWire() => {'formal': formal, 'emoji': emoji, 'avgLen': avgLen.clamp(5, 300)};
  Map<String, Object?> toJson() => {...toWire(), 'samples': samples};
}

/// Context the suggestions may use (calendar busy block now, a MoMa transfer to this person).
class ReplyContext {
  const ReplyContext({this.busyUntil, this.busyWhat, this.transferAmount, this.transferTo});
  final DateTime? busyUntil;
  final String? busyWhat;
  final String? transferAmount; // "1.020.000 ₫" (MoMa hook: an outgoing transfer to this sender matching the ask)
  final String? transferTo;

  /// The calendar block happening at [now], from /integrations/calendar/events or LiMa events ({start, end, title}).
  static ReplyContext fromCalendar(List<Map<String, dynamic>> events, DateTime now) {
    for (final e in events) {
      final s = DateTime.tryParse('${e['start']}')?.toLocal();
      final en = DateTime.tryParse('${e['end']}')?.toLocal();
      if (s != null && en != null && !now.isBefore(s) && now.isBefore(en)) {
        final t = '${e['title'] ?? ''}'.trim();
        return ReplyContext(busyUntil: en, busyWhat: t.length > 40 ? t.substring(0, 40) : t);
      }
    }
    return const ReplyContext();
  }

  ReplyContext withTransfer(String amount, String to) => ReplyContext(busyUntil: busyUntil, busyWhat: busyWhat, transferAmount: amount, transferTo: to);

  Map<String, Object?> toWire() {
    String two(int v) => v.toString().padLeft(2, '0');
    return {
      if (busyUntil != null) 'busy_until': '${two(busyUntil!.hour)}:${two(busyUntil!.minute)}',
      if (busyWhat != null && busyWhat!.isNotEmpty) 'busy_what': busyWhat,
      if (transferAmount != null && transferTo != null) 'transfer': {'amount': transferAmount, 'to': transferTo},
    };
  }
}

enum SuggestStatus { ok, consentOff, excluded, sensitive, noMessages, unavailable }

class SuggestResult {
  const SuggestResult(this.status, [this.replies = const []]);
  final SuggestStatus status;
  final List<String> replies;
}

enum SendOutcome { sent, copiedAndOpened }

/// Same patterns as the server's isSensitiveMessage: OTP, banking and security text never gets suggestions and is
/// never sent anywhere.
bool isSensitiveMessage(String text) => _sensitive.any((r) => r.hasMatch(text));
final _sensitive = [
  RegExp(r'\botp\b', caseSensitive: false),
  RegExp(r'mã\s*(xác\s*(thực|nhận|minh)|otp|bảo\s*mật|đăng\s*nhập)', caseSensitive: false),
  RegExp(r'\b\d{4,8}\b.*(mã|code)', caseSensitive: false),
  RegExp(r'(code|mã)\b.*\b\d{4,8}\b', caseSensitive: false),
  RegExp(r'mật\s*khẩu|password|pin\b', caseSensitive: false),
  RegExp(r'tài\s*khoản\s*ngân\s*hàng|chuyển\s*khoản\s*ngay|số\s*thẻ|cvv', caseSensitive: false),
  RegExp(r'verification|security\s*code', caseSensitive: false),
];

/// "Gợi ý trả lời" (opt-in, default off). Order of guards, all before any network call:
/// consent → 1:1 only (not a group / work group) → live texts available → not sensitive. Then ONE server call.
/// Sending happens only in [send], which the UI calls from an explicit tap on a suggestion; there is no other path.
class ReplySuggester {
  ReplySuggester({required this.api, required this.native, required this.consent, this.style = const StyleProfile(), this.workGroups = const {}});

  final IntegrationsApi api;
  final IntegrationsNative native;

  /// Reads the current consent ("Gợi ý trả lời" switched on after accepting the consent text).
  final bool Function() consent;
  StyleProfile style;
  final Set<String> workGroups;

  bool _isWorkGroup(String name) {
    final n = name.toLowerCase().trim();
    return workGroups.any((g) => g.trim().isNotEmpty && n.contains(g.toLowerCase().trim()));
  }

  Future<SuggestResult> suggest(PendingChat chat, {ReplyContext context = const ReplyContext()}) async {
    if (!consent()) return const SuggestResult(SuggestStatus.consentOff);
    if (chat.app == NoticeApp.gmail || _isWorkGroup(chat.sender)) return const SuggestResult(SuggestStatus.excluded);
    final texts = await native.recentMessages(chat.notificationKey);
    if (texts.isEmpty) return const SuggestResult(SuggestStatus.noMessages);
    final last = texts.length > 6 ? texts.sublist(texts.length - 6) : texts;
    if (last.any(isSensitiveMessage)) return const SuggestResult(SuggestStatus.sensitive);
    try {
      final r = await api.suggestReplies(
        app: chat.app.name,
        sender: chat.sender.length > 80 ? chat.sender.substring(0, 80) : chat.sender,
        messages: [for (final t in last) t.length > 1000 ? t.substring(0, 1000) : t],
        style: style.toWire(),
        context: context.toWire(),
      );
      if (r.reason == 'SENSITIVE') return const SuggestResult(SuggestStatus.sensitive);
      return SuggestResult(SuggestStatus.ok, r.replies.take(3).toList());
    } catch (_) {
      return const SuggestResult(SuggestStatus.unavailable);
    }
  }

  /// Called ONLY from the owner's tap on a (possibly edited) suggestion. Uses the notification's own RemoteInput
  /// reply; when that notification is gone, copies the text and opens the chat app instead.
  Future<SendOutcome> send(PendingChat chat, String text) async {
    final t = text.trim();
    if (t.isEmpty) throw ArgumentError('empty reply');
    style = style.learn(t);
    final sent = chat.canReply && await native.reply(chat.notificationKey, t);
    if (sent) {
      await native.dismissChat(chat.conversationKey);
      return SendOutcome.sent;
    }
    await native.copyAndOpen(_package(chat.app), t);
    return SendOutcome.copiedAndOpened;
  }

  static String _package(NoticeApp a) => switch (a) {
    NoticeApp.messenger => 'com.facebook.orca',
    NoticeApp.zalo => 'com.zing.zalo',
    NoticeApp.gmail => 'com.google.android.gm',
  };
}
