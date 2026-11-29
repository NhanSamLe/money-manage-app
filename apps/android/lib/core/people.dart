// Who is who: a person can be called by the saved name or by nicknames kept as one line of the contact's note
// ("Biệt danh: Duy béo, anh Hai"). Same rules as the server (apps/api/src/shared/people.ts).

import 'planning_models.dart';
import 'quick_parse.dart' show foldVietnamese;

const nicknamePrefix = 'Biệt danh:';

String foldName(String s) =>
    foldVietnamese(s)
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .trim();

List<String> nicknamesOf(String? note) {
  for (final line in (note ?? '').split('\n')) {
    final l = line.trim();
    if (!l.startsWith(nicknamePrefix)) continue;
    return [
      for (final n in l.substring(nicknamePrefix.length).split(','))
        if (n.trim().isNotEmpty) n.trim(),
    ];
  }
  return const [];
}

/// [note] with its nickname line replaced by [nicknames] (duplicates dropped), other lines kept, at most 500.
String noteWithNicknames(String? note, List<String> nicknames) {
  final seen = <String>{};
  final names = [
    for (final n in nicknames)
      if (n.trim().isNotEmpty && seen.add(foldName(n)))
        n.trim().replaceAll(',', ' '),
  ];
  final other = [
    for (final line in (note ?? '').split('\n'))
      if (line.trim().isNotEmpty && !line.trim().startsWith(nicknamePrefix))
        line,
  ];
  final out = [
    if (names.isNotEmpty) '$nicknamePrefix ${names.join(', ')}',
    ...other,
  ].join('\n');
  return out.length > 500 ? out.substring(0, 500) : out;
}

/// [exact]: the one person saved under exactly this name or nickname. Otherwise [candidates] are the people it might
/// mean; the owner is asked instead of the app guessing.
({Contact? exact, List<Contact> candidates}) findPeople(
  String name,
  List<Contact> people,
) {
  final n = foldName(name);
  if (n.isEmpty) return (exact: null, candidates: const []);
  List<String> names(Contact c) => [
    for (final a in [c.alias, ...nicknamesOf(c.note)])
      if (foldName(a).isNotEmpty) foldName(a),
  ];
  final exact = [
    for (final c in people)
      if (names(c).contains(n)) c,
  ];
  if (exact.length == 1) return (exact: exact.first, candidates: const []);
  if (exact.length > 1) return (exact: null, candidates: exact);
  final words = n.split(' ');
  return (
    exact: null,
    candidates: [
      for (final c in people)
        if (names(c).any((a) {
          final own = a.split(' ');
          return words.every(own.contains) ||
              own.every(words.contains) ||
              // A misread photo or a typo ("Trần Gia Thiên" for "Trần Gia Thân"): offered, never picked.
              (n.length >= 8 && a.length >= 8 && _distance(a, n) <= 2);
        }))
          c,
    ],
  );
}

/// Letters to change to turn [a] into [b].
int _distance(String a, String b) {
  var row = List<int>.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(b.length + 1, i);
    for (var j = 1; j <= b.length; j++) {
      final change = row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
      final add = next[j - 1] + 1;
      final drop = row[j] + 1;
      next[j] = [change, add, drop].reduce((x, y) => x < y ? x : y);
    }
    row = next;
  }
  return row[b.length];
}

/// What one person owes the owner and what the owner owes them (open debts only).
class PersonBalance {
  PersonBalance(this.contact);
  final Contact contact;
  int owesMe = 0;
  int iOwe = 0;
  final debts = <Debt>[];
  int get net => owesMe - iOwe;
}

/// Every person with their totals, the largest open amounts first.
List<PersonBalance> balancesOf(List<Contact> contacts, List<Debt> debts) {
  final byId = {for (final c in contacts) c.id: PersonBalance(c)};
  for (final d in debts) {
    final p = byId[d.contactId];
    if (p == null) continue;
    p.debts.add(d);
    if (!d.isOpen) continue;
    if (d.isReceivable) {
      p.owesMe += d.remaining;
    } else {
      p.iOwe += d.remaining;
    }
  }
  return byId.values.toList()..sort((a, b) {
    final size = (b.owesMe + b.iOwe).compareTo(a.owesMe + a.iOwe);
    return size != 0 ? size : a.contact.alias.compareTo(b.contact.alias);
  });
}
