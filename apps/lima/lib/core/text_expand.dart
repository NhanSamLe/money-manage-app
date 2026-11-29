/// On-device expansion of very short, unaccented notes ("cf vs nam q1 3h") into a clean line plus structured fields
/// ("Cà phê với Nam - Quận 1 - 15:00", SOCIAL, 15:00, Quận 1, Nam). Rules only: no network, so it is also safe for
/// end-to-end encrypted text. The original is always kept by the caller.
class ExpandedNote {
  const ExpandedNote({required this.original, required this.clean, this.title = '', this.kind, this.time, this.place, this.person});
  final String original;
  final String clean;
  final String title;
  final String? kind;

  /// "HH:mm" (24 h) when a time was written.
  final String? time;
  final String? place;
  final String? person;

  bool get changed => clean != original.trim();
}

/// Phrases first (longest match wins), then single words. Keys are unaccented, lower case.
const _phrases = <String, String>{
  'ca phe': 'cà phê',
  'an sang': 'ăn sáng',
  'an trua': 'ăn trưa',
  'an toi': 'ăn tối',
  'an com': 'ăn cơm',
  'di lam': 'đi làm',
  'di hoc': 'đi học',
  'di cho': 'đi chợ',
  'di ngu': 'đi ngủ',
  'di choi': 'đi chơi',
  'lam viec': 'làm việc',
  'chay bo': 'chạy bộ',
  'doc sach': 'đọc sách',
  'nau an': 'nấu ăn',
  'don nha': 'dọn nhà',
  'goi dien': 'gọi điện',
  'hoc bai': 'học bài',
  'tieng anh': 'tiếng Anh',
  'tap gym': 'tập gym',
  'da bong': 'đá bóng',
  'bao cao': 'báo cáo',
  'sinh nhat': 'sinh nhật',
  'nha sach': 'nhà sách',
  'thu vien': 'thư viện',
  'cong ty': 'công ty',
  'bo me': 'bố mẹ',
};

const _words = <String, String>{
  'cf': 'cà phê',
  'cafe': 'cà phê',
  'caphe': 'cà phê',
  'tc': 'tập thể dục',
  'vs': 'với',
  'voi': 'với',
  'w': 'với',
  'ko': 'không',
  'k': 'không',
  'kh': 'không',
  'dc': 'được',
  'đc': 'được',
  'hop': 'họp',
  'hoc': 'học',
  'ngu': 'ngủ',
  'gym': 'gym',
  'an': 'ăn',
  'di': 'đi',
  've': 'về',
  'nha': 'nhà',
  'me': 'mẹ',
  'bo': 'bố',
  'ban': 'bạn',
  'sep': 'sếp',
  'yoga': 'yoga',
  'boi': 'bơi',
  'tam': 'tắm',
  'xem': 'xem',
  'phim': 'phim',
  'mua': 'mua',
  'sach': 'sách',
  'lop': 'lớp',
  'kham': 'khám',
  'rang': 'răng',
};

/// Words that end a person's name after "với".
const _stop = {'ở', 'o', 'tai', 'tại', 'luc', 'lúc', 'q', 'quan', 'quận', 'nha', 'nhà', 'sang', 'sáng', 'chieu', 'chiều', 'toi', 'tối', 'trua', 'trưa'};

const _kindWords = <String, List<String>>{
  'MEAL': ['ăn', 'cơm', 'bún', 'phở'],
  'SOCIAL': ['cà phê', 'với', 'gặp', 'sinh nhật', 'đi chơi', 'bạn'],
  'WORK': ['họp', 'làm việc', 'đi làm', 'báo cáo', 'công ty', 'sếp'],
  'STUDY': ['học', 'lớp', 'đọc sách', 'tiếng Anh', 'thư viện'],
  'SPORT': ['gym', 'chạy bộ', 'tập thể dục', 'yoga', 'bơi', 'đá bóng'],
  'SLEEP': ['ngủ'],
  'COMMUTE': ['đi chợ', 'về nhà', 'grab'],
};

String _two(int v) => v.toString().padLeft(2, '0');

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _name(String s) => s.split(' ').map(_cap).join(' ');

/// [contacts] and [places] are known names ("Nam", "Văn phòng") so their spelling and accents win.
ExpandedNote expandShort(String raw, {required DateTime now, Iterable<String> contacts = const [], Iterable<String> places = const []}) {
  final original = raw;
  var s = ' ${raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')} ';
  if (s.trim().isEmpty) return ExpandedNote(original: original, clean: '');

  // ---- time: "3h", "15h30", "7h sáng", "3 giờ chiều", "19:00"
  String? time;
  final tm = RegExp(r' (\d{1,2})(?:h|g|giờ|gio|:)(\d{2})?(?: ?(sáng|sang|trưa|trua|chiều|chieu|tối|toi|đêm|dem))? ').firstMatch(s) ??
      RegExp(r' (\d{1,2}) ?(?:h|giờ|gio)(\d{2})?(?: ?(sáng|sang|trưa|trua|chiều|chieu|tối|toi|đêm|dem))? ').firstMatch(s);
  if (tm != null) {
    var h = int.parse(tm.group(1)!);
    final m = int.tryParse(tm.group(2) ?? '') ?? 0;
    final part = tm.group(3);
    if (h <= 23 && m <= 59) {
      final pm = part != null && RegExp(r'^(chi|t[oố]i|đêm|dem)').hasMatch(part);
      final noon = part != null && part.startsWith('tr');
      if (pm && h < 12) h += 12;
      if (noon && h < 11) h += 12;
      // No part of day written: a small hour that is already past this morning means the afternoon.
      if (part == null && h >= 1 && h <= 6) h += 12;
      time = '${_two(h)}:${_two(m)}';
      s = s.replaceRange(tm.start, tm.end, ' ');
    }
  }

  // ---- place: q1..q12, "quận 3", known places
  String? place;
  final q = RegExp(r' (?:q|quan|quận) ?(\d{1,2}) ').firstMatch(s);
  if (q != null && int.parse(q.group(1)!) <= 12 && int.parse(q.group(1)!) >= 1) {
    place = 'Quận ${int.parse(q.group(1)!)}';
    s = s.replaceRange(q.start, q.end, ' ');
  }
  String fold(String x) => _fold(x.toLowerCase());
  for (final p in places) {
    final f = ' ${fold(p)} ';
    final i = ' ${fold(s.trim())} '.indexOf(f);
    if (p.trim().isNotEmpty && i >= 0) {
      place ??= p;
      s = ' ${_dropFolded(s.trim(), fold(p))} ';
    }
  }

  // ---- words: phrases, then single words
  final words = s.trim().split(' ').where((w) => w.isNotEmpty).toList();
  final out = <String>[];
  String? person;
  for (var i = 0; i < words.length; i++) {
    var matched = false;
    if (i + 1 < words.length) {
      final two = _phrases[_fold('${words[i]} ${words[i + 1]}')];
      if (two != null) {
        out.add(two);
        i++;
        matched = true;
      }
    }
    if (matched) continue;
    final w = words[i];
    final mapped = _words[_fold(w)] ?? _words[w];
    if (mapped == 'với' && i + 1 < words.length) {
      // The person: the next words up to a stop word (a known contact keeps its own spelling).
      final name = <String>[];
      var j = i + 1;
      while (j < words.length && !_stop.contains(words[j]) && name.length < 3) {
        name.add(words[j]);
        j++;
      }
      if (name.isNotEmpty) {
        final typed = name.join(' ');
        person = contacts.firstWhere((c) => fold(c) == fold(typed), orElse: () => _name(typed));
        out
          ..add('với')
          ..add(person);
        i = j - 1;
        continue;
      }
    }
    out.add(mapped ?? w);
  }
  var title = out.join(' ').trim();
  // "ăn" alone: which meal follows the written time, else the time of day now.
  if (title == 'ăn' || title == 'ăn cơm') {
    final h = time != null ? int.parse(time.substring(0, 2)) : now.hour;
    title = h < 10 ? 'ăn sáng' : (h < 15 ? 'ăn trưa' : 'ăn tối');
  }
  if (title.isNotEmpty) title = _cap(title);

  String? kind;
  final lower = title.toLowerCase();
  for (final e in _kindWords.entries) {
    if (e.value.any((k) => lower.contains(k.toLowerCase()))) {
      kind = e.key;
      break;
    }
  }
  if (person != null && (kind == null || kind == 'MEAL' && lower.contains('cà phê'))) kind = 'SOCIAL';

  final parts = [if (title.isNotEmpty) title, ?place, ?time];
  return ExpandedNote(original: original, clean: parts.join(' - '), title: title, kind: kind, time: time, place: place, person: person);
}

/// Vietnamese without accents (for matching what was typed without them).
String _fold(String s) {
  const from = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
  const to = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
  final b = StringBuffer();
  for (final c in s.split('')) {
    final i = from.indexOf(c);
    b.write(i >= 0 ? to[i] : c);
  }
  return b.toString();
}

String _dropFolded(String s, String foldedNeedle) {
  final words = s.split(' ');
  final n = foldedNeedle.split(' ').length;
  for (var i = 0; i + n <= words.length; i++) {
    if (_fold(words.sublist(i, i + n).join(' ')) == foldedNeedle) {
      return [...words.sublist(0, i), ...words.sublist(i + n)].join(' ');
    }
  }
  return s;
}
