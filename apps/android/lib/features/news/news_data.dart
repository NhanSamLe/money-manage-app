import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';

/// Daily news (incl. IT) served from Workers KV (48 h) and market knowledge (D-030).
/// Self-contained: not imported by the app yet; see the hooks in docs/decision-log.md D-030.

class NewsItem {
  const NewsItem({
    required this.id,
    required this.title,
    required this.summary,
    required this.url,
    required this.source,
    required this.tier,
    required this.topic,
    required this.topicLabel,
    required this.it,
    required this.verified,
    required this.also,
    required this.run,
    this.note,
  });

  factory NewsItem.fromJson(Map<String, dynamic> j) => NewsItem(
    id: '${j['id']}',
    title: '${j['title'] ?? ''}',
    summary: '${j['summary'] ?? ''}',
    url: '${j['url'] ?? ''}',
    source: '${j['source'] ?? ''}',
    tier: (j['tier'] as num?)?.toInt() ?? 3,
    topic: '${j['topic'] ?? 'kinh_te'}',
    topicLabel: '${j['topic_label'] ?? ''}',
    it: j['it'] == true,
    verified: j['verified'] == true,
    also: (j['also'] as num?)?.toInt() ?? 0,
    run: '${j['run'] ?? ''}',
    note: j['note'] is String && (j['note'] as String).isNotEmpty
        ? j['note'] as String
        : null,
  );

  final String id;
  final String title;
  final String summary;
  final String url;
  final String source;
  final int tier;
  final String topic;
  final String topicLabel;
  final bool it;
  final bool verified;
  final int also;
  final String run;
  final String? note;

  String get tierLabel => switch (tier) {
    1 => 'Nguồn chính thức',
    2 => 'Báo lớn',
    _ => 'Chuyên trang',
  };
}

class NewsFeed {
  const NewsFeed({
    this.available = false,
    this.items = const [],
    this.marketNote = '',
  });

  factory NewsFeed.fromJson(Map<String, dynamic> j) => NewsFeed(
    available: j['available'] == true,
    items: [
      for (final e in (j['items'] as List? ?? const []))
        NewsItem.fromJson((e as Map).cast<String, dynamic>()),
    ],
    marketNote: '${j['market_note'] ?? ''}',
  );

  final bool available;
  final List<NewsItem> items;
  final String marketNote;

  List<NewsItem> get itItems => [
    for (final i in items)
      if (i.it) i,
  ];
  List<NewsItem> get otherItems => [
    for (final i in items)
      if (!i.it) i,
  ];
}

class MarketIndicator {
  const MarketIndicator({
    required this.symbol,
    required this.label,
    required this.display,
    required this.verified,
    this.change1d,
    this.trend = 'unknown',
  });

  factory MarketIndicator.fromJson(Map<String, dynamic> j) => MarketIndicator(
    symbol: '${j['symbol']}',
    label: '${j['label'] ?? j['symbol']}',
    display: '${j['display'] ?? j['last'] ?? ''}',
    verified: j['verified'] == true,
    change1d: (j['change_1d'] as num?)?.toDouble(),
    trend: '${j['trend'] ?? 'unknown'}',
  );

  final String symbol;
  final String label;
  final String display;
  final bool verified;
  final double? change1d;
  final String trend;
}

class MarketView {
  const MarketView({this.indicators = const [], this.disclaimer = ''});

  factory MarketView.fromJson(Map<String, dynamic> j) => MarketView(
    indicators: [
      for (final e in (j['indicators'] as List? ?? const []))
        MarketIndicator.fromJson((e as Map).cast<String, dynamic>()),
    ],
    disclaimer: '${j['disclaimer'] ?? ''}',
  );

  final List<MarketIndicator> indicators;
  final String disclaimer;
}

class NewsInterest {
  const NewsInterest({
    required this.topic,
    required this.label,
    required this.weight,
    required this.defaultWeight,
    this.prevWeight,
  });

  factory NewsInterest.fromJson(Map<String, dynamic> j) => NewsInterest(
    topic: '${j['topic']}',
    label: '${j['label'] ?? j['topic']}',
    weight: (j['weight'] as num?)?.toDouble() ?? 0.5,
    defaultWeight: (j['default'] as num?)?.toDouble() ?? 0.5,
    prevWeight: (j['prev_weight'] as num?)?.toDouble(),
  );

  final String topic;
  final String label;
  final double weight;
  final double defaultWeight;
  final double? prevWeight;

  bool get canUndo => prevWeight != null;
}

/// Today's runs (newest first). Offline: the app's GET cache answers (D-021).
final newsTodayProvider = FutureProvider.autoDispose<NewsFeed>((ref) async {
  final r = await ref.watch(apiProvider).get('/news/today');
  return NewsFeed.fromJson((r as Map).cast<String, dynamic>());
});

final marketProvider = FutureProvider.autoDispose<MarketView>((ref) async {
  final r = await ref
      .watch(apiProvider)
      .get('/knowledge/market', query: {'days': '60'});
  return MarketView.fromJson((r as Map).cast<String, dynamic>());
});

final newsInterestsProvider = FutureProvider.autoDispose<List<NewsInterest>>((
  ref,
) async {
  final r = await ref.watch(apiProvider).get('/news/interests');
  return [
    for (final e in (r as List? ?? const []))
      NewsInterest.fromJson((e as Map).cast<String, dynamic>()),
  ];
});

/// Reader signals teach the interest profile; failures are silent (never block reading).
Future<void> sendNewsSignal(WidgetRef ref, String topic, String action) async {
  try {
    await ref.read(apiProvider).post('/news/signal', {
      'topic': topic,
      'action': action,
    });
  } catch (_) {}
}

/// "Lưu": title + summary + link only, into the notebook.
Future<bool> saveNewsItem(WidgetRef ref, NewsItem i) async {
  try {
    await ref.read(apiProvider).post('/news/save', {
      'title': i.title,
      'summary': i.summary,
      'url': i.url,
      'source': i.source,
      'topic': i.topic,
    });
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> undoNewsInterest(WidgetRef ref, String topic) async {
  await ref.read(apiProvider).post('/news/interests/$topic/undo', const {});
  ref.invalidate(newsInterestsProvider);
}
