// "Bơ điền giúp", layers 1 and 3 for LiMa: smart defaults when a form opens and one-tap suggestion chips, from the
// owner's own schedule only (agenda blocks, tasks, places). Rules, no AI, no network: works offline. Never reads
// journal, moments, mindset or vault content.

import 'bo_parse.dart' show boFold, boLifeKind;

/// One pre-filled value with the reason shown in the "Bơ đoán" ⓘ.
class BoGuess<T> {
  const BoGuess(this.value, this.reason);
  final T value;
  final String reason;
}

/// One past block: title, kind, local start and length in minutes (from /life/agenda or /life/day).
typedef BoBlock = ({String title, String kind, DateTime start, int minutes});

/// One task: title and estimate in minutes.
typedef BoTaskRef = ({String title, int estimate});

class BoHistory {
  BoHistory({this.blocks = const [], this.tasks = const [], this.places = const [], DateTime? now}) : now = now ?? DateTime.now();
  final List<BoBlock> blocks;
  final List<BoTaskRef> tasks;
  final List<String> places;
  final DateTime now;

  static List<K> _top<K>(Map<K, int> counts, int n) {
    final e = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return [for (final x in e.take(n)) x.key];
  }

  /// Titles the owner puts most often in this hour (± 1 hour), newest spelling kept.
  List<String> titlesAt(int hour, {int n = 4}) {
    final counts = <String, int>{};
    final spelling = <String, String>{};
    for (final b in blocks) {
      if ((b.start.hour - hour).abs() > 1 || b.title.trim().length < 2) continue;
      final k = boFold(b.title.trim());
      spelling.putIfAbsent(k, () => b.title.trim());
      counts[k] = (counts[k] ?? 0) + (b.start.hour == hour ? 2 : 1);
    }
    return [for (final k in _top(counts, n)) spelling[k]!];
  }

  /// Most recent distinct titles (newest first).
  List<String> recentTitles({int n = 4}) {
    final sorted = [...blocks]..sort((a, b) => b.start.compareTo(a.start));
    final seen = <String>{};
    final out = <String>[];
    for (final b in sorted) {
      final t = b.title.trim();
      if (t.length < 2 || !seen.add(boFold(t))) continue;
      out.add(t);
      if (out.length >= n) break;
    }
    return out;
  }

  /// The kind used most in this hour, when it was seen at least twice.
  BoGuess<String>? kindAt(int hour) {
    final counts = <String, int>{};
    for (final b in blocks) {
      if (b.start.hour != hour || b.kind == 'OTHER') continue;
      counts[b.kind] = (counts[b.kind] ?? 0) + 1;
    }
    final top = _top(counts, 1);
    if (top.isEmpty || counts[top.first]! < 2) return null;
    return BoGuess(top.first, 'Loại bạn hay làm vào giờ này');
  }

  /// Kind of a title: what the owner chose for the same title before, else the title's words.
  BoGuess<String>? kindFor(String title) {
    final k = boFold(title.trim());
    if (k.isEmpty) return null;
    for (final b in blocks) {
      if (boFold(b.title.trim()) == k && b.kind != 'OTHER') return BoGuess(b.kind, 'Lần trước bạn xếp việc này vào loại này');
    }
    final w = boLifeKind(title);
    return w == null ? null : BoGuess(w, 'Bơ đoán từ tên việc');
  }

  /// Usual length of this title (median of past blocks with the same title), else [fallback] minutes.
  BoGuess<int> minutesFor(String title, {int fallback = 60}) {
    final k = boFold(title.trim());
    final xs = [for (final b in blocks) if (k.isNotEmpty && boFold(b.title.trim()) == k && b.minutes > 0) b.minutes]..sort();
    if (xs.isEmpty) return BoGuess(fallback, 'Thời lượng hay dùng');
    return BoGuess(xs[xs.length ~/ 2], 'Lần trước việc này mất chừng này');
  }

  /// Estimate for a new task: the median of past tasks that start with the same word, else 30 minutes.
  BoGuess<int> estimateFor(String title) {
    final first = boFold(title.trim()).split(' ').first;
    final xs = [
      for (final t in tasks)
        if (first.length >= 2 && boFold(t.title.trim()).split(' ').first == first && t.estimate > 0) t.estimate,
    ]..sort();
    if (xs.isEmpty) return const BoGuess(30, 'Thời gian hay dùng cho một việc');
    return BoGuess(xs[xs.length ~/ 2], 'Việc giống vậy trước đây mất chừng này');
  }
}
