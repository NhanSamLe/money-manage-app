import 'models.dart';

/// QE-01 (D-034): what quick entry can fill in before the owner types anything, learned from recent transactions.
/// The account is the one used most at this time of day (cash in the morning, the bank card at night...), else the
/// most used overall. The category is only proposed when the same one was used at least twice at this time of day,
/// so a new habit never gets a confident wrong guess.
class QuickDefaults {
  const QuickDefaults({this.accountId, this.categoryId});
  final String? accountId;
  final String? categoryId;
}

/// 0 morning (05:00-09:59), 1 midday (10:00-13:59), 2 afternoon (14:00-17:59), 3 evening and night.
int dayPart(DateTime t) {
  final h = t.hour;
  if (h >= 5 && h < 10) return 0;
  if (h >= 10 && h < 14) return 1;
  if (h >= 14 && h < 18) return 2;
  return 3;
}

QuickDefaults quickDefaults({
  required List<MomaTx> recent,
  required List<Account> accounts,
  required bool income,
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  final part = dayPart(at);
  final usable = {
    for (final a in accounts)
      if (!a.isCard) a.id,
  };
  final accScore = <String, int>{};
  final catCount = <String, int>{};
  for (final t in recent) {
    if (t.isVoid || (income ? !t.isIncome : !t.isExpense)) continue;
    final same = dayPart(t.effectiveAt.toLocal()) == part;
    final acc = t.accountId;
    if (acc != null && usable.contains(acc)) {
      accScore[acc] = (accScore[acc] ?? 0) + (same ? 3 : 1);
    }
    final cat = t.categoryId;
    if (same && cat != null) catCount[cat] = (catCount[cat] ?? 0) + 1;
  }
  String? best(Map<String, int> m, {int min = 1}) {
    String? id;
    var n = 0;
    for (final e in m.entries) {
      if (e.value > n) {
        id = e.key;
        n = e.value;
      }
    }
    return n >= min ? id : null;
  }

  final account =
      best(accScore) ??
      accounts.where((a) => !a.isCard && a.kind == 'CASH').firstOrNull?.id ??
      accounts.where((a) => !a.isCard).firstOrNull?.id;
  return QuickDefaults(accountId: account, categoryId: best(catCount, min: 2));
}
