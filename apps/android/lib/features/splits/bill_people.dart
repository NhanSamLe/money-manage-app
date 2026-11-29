// Reads the people (and per-person amounts) out of the text of a bill photo, on the phone, with rules only.
// The photo text is someone else's words: it is data, never an instruction, and it never goes to the AI.

import '../../core/quick_parse.dart' show foldVietnamese;

class BillPerson {
  const BillPerson(this.name, [this.amount]);
  final String name;
  final int? amount;
}

class BillPeople {
  const BillPeople({
    this.people = const [],
    this.ownerNamed = false,
    this.useAmounts = false,
    this.mismatch = false,
  });

  /// Everyone named on the bill except the owner (the owner is never a debtor).
  final List<BillPerson> people;

  /// The owner's own name was on the bill, so the owner has a share.
  final bool ownerNamed;

  /// The bill's own amounts add up to the transaction total and are used as they are.
  final bool useAmounts;

  /// The bill listed an amount per person but they do not add up to the total: equal split instead.
  final bool mismatch;

  /// Named people including the owner.
  int get count => people.length + (ownerNamed ? 1 : 0);
  bool get isEmpty => count == 0;
}

// Words that mark a heading, a total or a fee line, never a person (with accents: "Tiến" is a name, "tiền" is not).
// A receipt is full of capitalised words ("Bia Tiger 100.000"), so a line only counts as a person when it starts
// with a Vietnamese family name, or is a saved contact, or is the owner.
const _surnames = {
  'nguyen',
  'tran',
  'le',
  'pham',
  'hoang',
  'huynh',
  'phan',
  'vu',
  'vo',
  'dang',
  'bui',
  'do',
  'ho',
  'ngo',
  'duong',
  'ly',
  'dao',
  'dinh',
  'trinh',
  'doan',
  'lam',
  'mai',
  'tang',
  'truong',
  'cao',
  'chau',
  'luong',
  'luu',
  'ta',
  'ha',
  'thai',
  'to',
  'phung',
  'vuong',
  'quach',
  'trieu',
  'kieu',
  'la',
  'chu',
  'cu',
  'giang',
  'luc',
  'mac',
  'nghiem',
  'ninh',
  'ong',
  'ton',
  'tu',
  'van',
  'diep',
  'kim',
  'thach',
  'lai',
  'au',
  'hua',
  'bach',
  'ma',
  'quan',
  'tieu',
  'vi',
  'nong',
  'son',
  'dong',
  'than',
  'khuc',
  'dam',
  'nhan',
  'uong',
};

// Words that mark a heading, a total or a fee line (with accents: "Tiến" is a name, "tiền" is not).
const _stopWords = {
  'tổng',
  'cộng',
  'tiền',
  'tháng',
  'số',
  'phí',
  'điện',
  'nước',
  'xe',
  'biển',
  'họ',
  'tên',
  'giá',
  'đơn',
  'phải',
  'trả',
  'bãi',
  'gửi',
  'hóa',
  'toán',
  'kỳ',
  'stt',
  'căn',
  'hộ',
  'ngày',
  'dịch',
  'vụ',
  'phòng',
  'kwh',
  'vnd',
  'total',
};

final _amountRe = RegExp(
  r'(?<![\w.,-])(\d{1,3}(?:[.,]\d{3})+|\d{4,})(?![\w-]|[.,]\d)',
);
final _leadingIndex = RegExp(r'^\s*\d{1,2}\s*[.)\-:]?\s+');

int? _toInt(String s) => int.tryParse(s.replaceAll(RegExp(r'[.,]'), ''));

String _titleCase(String s) {
  if (s != s.toUpperCase()) return s;
  return s
      .split(' ')
      .map(
        (w) =>
            w.isEmpty ? w : w[0].toUpperCase() + w.substring(1).toLowerCase(),
      )
      .join(' ');
}

String _key(String s) =>
    foldVietnamese(s).trim().replaceAll(RegExp(r'\s+'), ' ');

bool _isOwner(String name, String owner) {
  final a = _key(name);
  final b = _key(owner);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final at = a.split(' ');
  final bt = b.split(' ');
  // "Nhân Sâm" or just the name the owner is called by.
  return at.length >= 2 ? at.every(bt.contains) : a == bt.last;
}

/// A person's name from one line of the bill (without amounts, plate numbers, punctuation), or null.
String? _nameOf(String line, Set<String> contacts, String owner) {
  final s = line
      .replaceAll(_amountRe, ' ')
      .replaceFirst(_leadingIndex, '')
      .replaceAll(RegExp(r'[|:;,_=₫]'), ' ');
  final words = [
    for (final w in s.split(RegExp(r'\s+')))
      if (RegExp(r'^\p{L}+$', unicode: true).hasMatch(w) &&
          w != 'đ' &&
          w.toLowerCase() != 'vnd')
        w,
  ];
  if (words.isEmpty || words.length > 5) return null;
  final name = _titleCase(words.join(' '));
  if (contacts.contains(_key(name))) return name;
  for (final w in words) {
    if (w[0] == w[0].toLowerCase()) return null;
    if (_stopWords.contains(w.toLowerCase())) return null;
  }
  if (_isOwner(name, owner)) return name;
  if (words.length < 2 || !_surnames.contains(_key(words.first))) return null;
  return name;
}

bool _isTotalLine(String line) {
  final l = line.toLowerCase();
  final f = foldVietnamese(line);
  return l.contains('tổng') ||
      f.contains('tong cong') ||
      f.contains('tong tien') ||
      f.contains('phai tra') ||
      f.contains('total');
}

/// Turns the people found on a bill into the split: the owner is taken out of the debtors, and the bill's own
/// amounts are used only when they add up to [total].
BillPeople billPeopleFrom(
  List<BillPerson> found, {
  required int total,
  String ownerName = '',
}) {
  final unique = <String, BillPerson>{};
  for (final p in found) {
    final key = _isOwner(p.name, ownerName) ? _key(ownerName) : _key(p.name);
    if (key.isNotEmpty) unique.putIfAbsent(key, () => p);
  }
  if (unique.isEmpty) return const BillPeople();
  final all = unique.values.toList();
  final hasAll = all.every((p) => (p.amount ?? 0) > 0);
  final useAmounts =
      hasAll && all.fold<int>(0, (a, p) => a + p.amount!) == total;
  return BillPeople(
    people: [
      for (final p in all)
        if (!_isOwner(p.name, ownerName))
          BillPerson(p.name, useAmounts ? p.amount : null),
    ],
    ownerNamed: all.any((p) => _isOwner(p.name, ownerName)),
    useAmounts: useAmounts,
    mismatch: hasAll && !useAmounts,
  );
}

/// [text] is the OCR text of the bill, [total] the transaction amount, [ownerName] the owner's display name,
/// [contactNames] the saved contacts (a contact counts even with a one-word name).
BillPeople parseBillPeople(
  String text, {
  required int total,
  String ownerName = '',
  List<String> contactNames = const [],
}) {
  final contacts = {for (final c in contactNames) _key(c)};
  final names = <String>[];
  final amounts = <int?>[];
  final orphan = <int>[];
  for (final raw in text.split(RegExp(r'[\r\n]+'))) {
    final line = raw.trim();
    if (line.isEmpty || _isTotalLine(line)) continue;
    final here = [
      for (final m in _amountRe.allMatches(line))
        if ((_toInt(m.group(1)!) ?? 0) >= 1000) _toInt(m.group(1)!)!,
    ];
    final name = _nameOf(line, contacts, ownerName);
    if (name != null) {
      if (names.any((n) => _key(n) == _key(name))) continue;
      names.add(name);
      amounts.add(here.isEmpty ? null : here.last);
    } else if (RegExp(
      r'^[\d.,\s]+(?:đ|d|vnd|₫)?$',
      caseSensitive: false,
    ).hasMatch(line)) {
      orphan.addAll(here.where((a) => a != total));
    }
  }
  // The text reader often returns a table column by column: pair names and lone amounts by order.
  final paired =
      amounts.every((a) => a == null) && orphan.length == names.length;
  return billPeopleFrom(
    [
      for (var i = 0; i < names.length; i++)
        BillPerson(names[i], paired ? orphan[i] : amounts[i]),
    ],
    total: total,
    ownerName: ownerName,
  );
}
