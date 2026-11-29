import 'notices.dart';

/// "Thư cần chú ý": on-device importance scoring of Gmail notifications (sender, subject, snippet only).
/// Only important items are kept (subject + sender + time, 7-day TTL); OTP / security codes are never stored.
class MailItem {
  const MailItem({required this.id, required this.sender, required this.subject, required this.at, required this.score});

  factory MailItem.fromJson(Map<String, Object?> j) => MailItem(
    id: '${j['id']}',
    sender: '${j['sender']}',
    subject: '${j['subject']}',
    at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
    score: (j['score'] as num).toInt(),
  );

  final String id;
  final String sender;
  final String subject;
  final DateTime at;
  final int score;

  Map<String, Object?> toJson() => {'id': id, 'sender': sender, 'subject': subject, 'at': at.millisecondsSinceEpoch, 'score': score};
}

class MailDigest {
  MailDigest({Set<String>? contacts, Map<String, int>? senderWeights}) : contacts = contacts ?? {}, senderWeights = senderWeights ?? {};

  static const ttl = Duration(days: 7);
  static const threshold = 3;

  /// Normalized names of the owner's contacts / frequent people (from LiMa/MoMa contacts).
  final Set<String> contacts;

  /// Learned per-sender adjustments from the owner's taps "Quan trọng" (+2) / "Không quan trọng" (-3).
  final Map<String, int> senderWeights;

  static final _secret = RegExp(r'(\botp\b|mã\s*(xác\s*(thực|nhận|minh)|otp|bảo\s*mật|đăng\s*nhập)|verification\s*code|security\s*code|mật\s*khẩu|password)', caseSensitive: false);
  static final _important = RegExp(
    r'(hạn\s*(chót|nộp)|deadline|lịch\s*(học|thi|họp|phỏng\s*vấn)|phỏng\s*vấn|hợp\s*đồng|học\s*phí|thông\s*báo\s*từ\s*trường|kết\s*quả|bài\s*tập|nộp\s*bài|offer|interview|invoice|hóa\s*đơn|thanh\s*toán\s*(thành\s*công|thất\s*bại)|đơn\s*hàng|chuyến\s*bay|vé)',
    caseSensitive: false,
  );
  static final _marketing = RegExp(
    r'(khuyến\s*mãi|giảm\s*giá|sale|ưu\s*đãi|voucher|flash|newsletter|bản\s*tin|đăng\s*ký\s*ngay|unsubscribe|hủy\s*đăng\s*ký|quảng\s*cáo|%\s*off|free\s*ship)',
    caseSensitive: false,
  );
  static final _noReply = RegExp(r'(no-?reply|noreply|marketing|promo|news(letter)?|thongbao|notification)', caseSensitive: false);

  static String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Contains a one-time code or credential: excluded from storage entirely.
  static bool isSecret(String text) => _secret.hasMatch(text);

  int score(String sender, String subjectAndSnippet) {
    final s = norm(sender);
    var score = 0;
    if (contacts.any((c) => c.isNotEmpty && s.contains(c))) score += 3;
    if (_important.hasMatch(subjectAndSnippet)) score += 3;
    if (_marketing.hasMatch(subjectAndSnippet)) score -= 3;
    if (_noReply.hasMatch(s)) score -= 2;
    score += senderWeights[s] ?? 0;
    return score;
  }

  /// Returns the item to keep, or null (not important / secret / not Gmail).
  MailItem? consider(NoticeEvent e) {
    if (e.type != 'posted' || noticeAppOf(e.package) != NoticeApp.gmail) return null;
    final body = '${e.text} ${e.subText}';
    if (isSecret(body)) return null;
    final sc = score(e.title, body);
    if (sc < threshold) return null;
    final subject = e.text.split('\n').first.trim();
    return MailItem(id: shortHash('${e.key}|${e.at.millisecondsSinceEpoch}'), sender: e.title.trim(), subject: subject.length > 120 ? subject.substring(0, 120) : subject, at: e.at, score: sc);
  }

  void learn(String sender, {required bool important}) {
    final s = norm(sender);
    senderWeights[s] = ((senderWeights[s] ?? 0) + (important ? 2 : -3)).clamp(-9, 9);
  }

  static List<MailItem> prune(List<MailItem> items, DateTime now) =>
      items.where((i) => now.difference(i.at) < ttl).toList()..sort((a, b) => b.at.compareTo(a.at));
}
