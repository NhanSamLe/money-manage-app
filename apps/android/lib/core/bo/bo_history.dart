// "Bơ điền giúp", layers 1 and 3: smart defaults when a form opens and one-tap suggestion chips under fields, from
// the owner's own history only (recent transactions, debts, contacts). Rules, no AI, no network: works offline.

import '../models.dart';
import '../planning_models.dart';
import '../quick_defaults.dart' show dayPart;
import '../quick_parse.dart' show foldVietnamese;

/// One pre-filled value with the reason shown in the "Bơ đoán" tooltip.
class BoGuess<T> {
  const BoGuess(this.value, this.reason);
  final T value;
  final String reason;
}

class BoHistory {
  BoHistory({
    List<MomaTx> txs = const [],
    this.debts = const [],
    this.contacts = const [],
    DateTime? now,
  }) : _txs = [
         for (final t in txs)
           if (!t.isVoid) t,
       ],
       now = now ?? DateTime.now();

  final List<MomaTx> _txs;
  final List<Debt> debts;
  final List<Contact> contacts;
  final DateTime now;

  Iterable<MomaTx> _kind(bool income) =>
      _txs.where((t) => income ? t.isIncome : t.isExpense);

  static List<K> _top<K>(Map<K, int> counts, int n) {
    final e = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return [for (final x in e.take(n)) x.key];
  }

  /// Most used merchants (newest spelling kept), for chips and for the rules' merchant matching.
  List<String> merchants({bool income = false, int n = 5}) {
    final counts = <String, int>{};
    final spelling = <String, String>{};
    for (final t in _kind(income)) {
      final m = (t.merchant ?? '').trim();
      if (m.length < 2) continue;
      final k = foldVietnamese(m);
      spelling.putIfAbsent(k, () => m);
      counts[k] = (counts[k] ?? 0) + 1;
    }
    return [for (final k in _top(counts, n)) spelling[k]!];
  }

  /// Notes the owner types often ("Ăn trưa", "Gửi xe"), most used first.
  List<String> notes({bool income = false, int n = 5}) {
    final counts = <String, int>{};
    final spelling = <String, String>{};
    for (final t in _kind(income)) {
      final m = (t.note ?? '').trim();
      if (m.length < 2 || m.length > 40) continue;
      final k = foldVietnamese(m);
      spelling.putIfAbsent(k, () => m);
      counts[k] = (counts[k] ?? 0) + 1;
    }
    return [for (final k in _top(counts, n)) spelling[k]!];
  }

  /// Categories most used at this time of day, then overall.
  List<String> categories({bool income = false, int n = 5}) {
    final part = dayPart(now);
    final counts = <String, int>{};
    for (final t in _kind(income)) {
      final c = t.categoryId;
      if (c == null) continue;
      counts[c] = (counts[c] ?? 0) + (dayPart(t.effectiveAt.toLocal()) == part ? 3 : 1);
    }
    return _top(counts, n);
  }

  /// Amounts paid most often, for this merchant / category / note when given (3-5 chips).
  List<int> amounts({
    bool income = false,
    String? merchant,
    String? categoryId,
    String? note,
    int n = 4,
  }) {
    bool match(MomaTx t) {
      if (merchant != null && merchant.trim().isNotEmpty) {
        return foldVietnamese(t.merchant ?? '') == foldVietnamese(merchant.trim());
      }
      if (note != null && note.trim().isNotEmpty) {
        return foldVietnamese(t.note ?? '') == foldVietnamese(note.trim());
      }
      if (categoryId != null) return t.categoryId == categoryId;
      return true;
    }

    final counts = <int, int>{};
    for (final t in _kind(income).where(match)) {
      if (t.amount <= 0) continue;
      counts[t.amount] = (counts[t.amount] ?? 0) + 1;
    }
    return _top(counts, n);
  }

  /// The usual amount: the same amount at least twice for this merchant / note / category.
  BoGuess<int>? usualAmount({
    bool income = false,
    String? merchant,
    String? categoryId,
    String? note,
  }) {
    final counts = <int, int>{};
    bool match(MomaTx t) {
      if (merchant != null && merchant.trim().isNotEmpty) {
        return foldVietnamese(t.merchant ?? '') == foldVietnamese(merchant.trim());
      }
      if (note != null && note.trim().isNotEmpty) {
        return foldVietnamese(t.note ?? '') == foldVietnamese(note.trim());
      }
      return categoryId != null && t.categoryId == categoryId;
    }

    for (final t in _kind(income).where(match)) {
      counts[t.amount] = (counts[t.amount] ?? 0) + 1;
    }
    final top = _top(counts, 1);
    if (top.isEmpty || (counts[top.first] ?? 0) < 2) return null;
    final what = merchant ?? note;
    return BoGuess(
      top.first,
      what != null && what.trim().isNotEmpty
          ? 'Số tiền bạn hay trả cho $what'
          : 'Số tiền bạn hay dùng cho loại này',
    );
  }

  /// Usual time for this note / category (the hour:minute seen most), e.g. lunch at 12:00.
  BoGuess<String>? usualTime({String? categoryId, String? note}) {
    final counts = <String, int>{};
    for (final t in _txs) {
      final same = (note != null && note.isNotEmpty && foldVietnamese(t.note ?? '') == foldVietnamese(note)) ||
          (categoryId != null && t.categoryId == categoryId);
      if (!same) continue;
      final l = t.effectiveAt.toLocal();
      final k = '${l.hour.toString().padLeft(2, '0')}:${(l.minute ~/ 15 * 15).toString().padLeft(2, '0')}';
      counts[k] = (counts[k] ?? 0) + 1;
    }
    final top = _top(counts, 1);
    if (top.isEmpty || (counts[top.first] ?? 0) < 3) return null;
    return BoGuess(top.first, 'Giờ bạn hay ghi khoản này');
  }

  /// People the owner deals with: latest debt activity first, then the rest of the contacts.
  List<String> people({int n = 5}) {
    final seen = <String>[];
    final recent = [...debts]
      ..sort((a, b) => (b.originatedAt ?? DateTime(2000)).compareTo(a.originatedAt ?? DateTime(2000)));
    for (final d in recent) {
      if (!seen.contains(d.contactAlias)) seen.add(d.contactAlias);
    }
    for (final c in contacts) {
      if (!seen.contains(c.alias)) seen.add(c.alias);
    }
    return seen.take(n).toList();
  }

  /// Usual loan with this person (the last principal, when there was one).
  BoGuess<int>? usualDebtAmount(String person) {
    final key = foldVietnamese(person);
    for (final d in debts) {
      if (foldVietnamese(d.contactAlias) == key && d.principal > 0) {
        return BoGuess(d.principal, 'Lần trước với $person');
      }
    }
    return null;
  }

  /// Usual due date: the owner's typical number of days between lending and the due date, else the end of the
  /// month (or the next one when this month ends within a week).
  BoGuess<DateTime> dueDate() {
    final gaps = <int>[];
    for (final d in debts) {
      final due = DateTime.tryParse(d.dueDate ?? '');
      final from = d.originatedAt;
      if (due == null || from == null) continue;
      final g = DateTime(due.year, due.month, due.day).difference(DateTime(from.year, from.month, from.day)).inDays;
      if (g > 0 && g < 400) gaps.add(g);
    }
    final today = DateTime(now.year, now.month, now.day);
    if (gaps.length >= 2) {
      gaps.sort();
      final g = gaps[gaps.length ~/ 2];
      return BoGuess(today.add(Duration(days: g)), 'Bạn thường hẹn trả sau $g ngày');
    }
    final end = DateTime(now.year, now.month + 1, 0);
    final pick = end.difference(today).inDays >= 7 ? end : DateTime(now.year, now.month + 2, 0);
    return BoGuess(pick, 'Hạn hay dùng: cuối tháng');
  }

  /// What was spent in the last 30 days (one category, or all spending when null), rounded up to 100.000 ₫.
  /// A budget suggestion; 0 when nothing is known.
  int spentLast30({String? categoryId}) {
    final from = now.subtract(const Duration(days: 30));
    var sum = 0;
    for (final t in _kind(false)) {
      if (t.effectiveAt.isBefore(from)) continue;
      if (categoryId != null && t.categoryId != categoryId) continue;
      sum += t.amount;
    }
    return sum <= 0 ? 0 : ((sum + 99999) ~/ 100000) * 100000;
  }

  /// Most used account for this kind (cards excluded), with the reason.
  BoGuess<String>? account(List<Account> accounts, {bool income = false}) {
    final usable = {
      for (final a in accounts)
        if (!a.isCard) a.id,
    };
    final part = dayPart(now);
    final score = <String, int>{};
    for (final t in _kind(income)) {
      final a = t.accountId;
      if (a == null || !usable.contains(a)) continue;
      score[a] = (score[a] ?? 0) + (dayPart(t.effectiveAt.toLocal()) == part ? 3 : 1);
    }
    final top = _top(score, 1);
    if (top.isNotEmpty) return BoGuess(top.first, 'Tài khoản bạn hay dùng vào giờ này');
    final cash = accounts.where((a) => !a.isCard && a.kind == 'CASH').firstOrNull;
    if (cash != null) return BoGuess(cash.id, 'Tiền mặt là ví mặc định');
    return null;
  }
}
