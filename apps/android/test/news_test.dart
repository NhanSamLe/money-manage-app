import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:moma/app/theme/moma_theme.dart';
import 'package:moma/core/network/api_client.dart';
import 'package:moma/core/providers.dart';
import 'package:moma/features/news/news_data.dart';
import 'package:moma/features/news/news_widgets.dart';

import 'support/fake_api.dart';

Map<String, dynamic> _item(
  String id, {
  bool it = false,
  String topic = 'kinh_te',
  String? note,
  bool verified = true,
  int also = 1,
}) => {
  'id': id,
  'title': 'Tin $id',
  'summary': 'Tóm tắt $id.',
  'url': 'https://vnexpress.net/$id.html',
  'source': 'VnExpress',
  'tier': 2,
  'topic': topic,
  'topic_label': it ? 'Flutter & Dart' : 'Kinh tế',
  'it': it,
  'verified': verified,
  'also': also,
  'run': 'Bản tin sáng',
  'note': ?note,
};

class _NewsApi extends FakeApi {
  _NewsApi({Map<String, dynamic>? feed})
    : super(
        data: {
          ...FakeApi.defaultData(),
          '/news/today':
              feed ??
              {
                'available': true,
                'market_note': 'Vàng thế giới tăng 1,6%. Thông tin tham khảo, không phải lời khuyên đầu tư.',
                'items': [
                  _item('a', it: true, topic: 'it_flutter'),
                  _item('b'),
                  _item(
                    'c',
                    topic: 'suc_khoe',
                    note: 'Tham khảo, không thay thế tư vấn y tế.',
                  ),
                  _item('d', it: true, topic: 'it_cloud'),
                ],
              },
          '/knowledge/market': {
            'indicators': [
              {
                'symbol': 'GOLD_SJC',
                'label': 'Vàng miếng SJC (bán ra)',
                'display': '136 triệu/lượng',
                'verified': true,
                'change_1d': 1.49,
              },
              {
                'symbol': 'VNINDEX',
                'label': 'VN-Index',
                'display': '1.653,9',
                'verified': false,
                'change_1d': -0.8,
              },
              {
                'symbol': 'FPT',
                'label': 'FPT',
                'display': '44,6',
                'verified': true,
                'change_1d': 2.5,
              },
            ],
            'disclaimer': 'Số liệu tham khảo; không phải lời khuyên đầu tư.',
          },
          '/news/interests': [
            {
              'topic': 'it_flutter',
              'label': 'Flutter & Dart',
              'weight': 1.0,
              'default': 0.8,
              'prev_weight': 0.8,
            },
            {
              'topic': 'doi_song',
              'label': 'Đời sống & kỹ năng',
              'weight': 0.4,
              'default': 0.4,
              'prev_weight': null,
            },
          ],
        },
      );

  final posts = <(String, Object)>[];

  @override
  Future<dynamic> post(
    String path,
    Object body, {
    String? idempotencyKey,
    Map<String, String>? extraHeaders,
  }) async {
    posts.add((path, body));
    return {'ok': true};
  }
}

Widget _host(ApiClient api, Widget child) => ProviderScope(
  overrides: [apiProvider.overrideWithValue(api)],
  child: MaterialApp(
    theme: buildMomaTheme(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  test('models parse the API shapes', () {
    final f = NewsFeed.fromJson({
      'available': true,
      'items': [_item('a', it: true), _item('b')],
      'market_note': '',
    });
    expect(f.itItems.single.id, 'a');
    expect(f.otherItems.single.id, 'b');
    expect(f.items.first.tierLabel, 'Báo lớn');
    expect(
      NewsInterest.fromJson({'topic': 't', 'weight': 0.3, 'default': 0.5})
          .canUndo,
      isFalse,
    );
  });

  testWidgets('home card shows the market sentence and the top items only', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_NewsApi(), const NewsHomeCard(max: 2)));
    await tester.pumpAndSettle();
    expect(find.text('Bản tin'), findsOneWidget);
    expect(find.textContaining('không phải lời khuyên đầu tư'), findsOneWidget);
    expect(find.text('Tin a'), findsOneWidget);
    expect(find.text('Tin b'), findsOneWidget);
    expect(find.text('Tin c'), findsNothing);
  });

  testWidgets(
    'home card hides itself when there is no news (KV empty or unbound)',
    (tester) async {
      await tester.pumpWidget(
        _host(
          _NewsApi(feed: {'available': false, 'items': [], 'market_note': ''}),
          const NewsHomeCard(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bản tin'), findsNothing);
    },
  );

  testWidgets(
    'page: IT section first, notes shown, open/save/skip send signals',
    (tester) async {
      final api = _NewsApi();
      final opened = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiProvider.overrideWithValue(api)],
          child: MaterialApp(
            theme: buildMomaTheme(),
            home: NewsPage(onOpenLink: (_, url) async => opened.add(url)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Công nghệ & lập trình'), findsOneWidget);
      expect(find.textContaining('2 nguồn'), findsWidgets);

      await tester.tap(find.text('Tin a'));
      await tester.pumpAndSettle();
      expect(opened, ['https://vnexpress.net/a.html']);
      expect(api.posts.first.$1, '/news/signal');
      expect(api.posts.first.$2, {'topic': 'it_flutter', 'action': 'open'});

      await tester.tap(find.text('Lưu').first);
      await tester.pumpAndSettle();
      expect(api.posts.any((p) => p.$1 == '/news/save'), isTrue);
      expect(find.text('Đã lưu'), findsOneWidget);

      await tester.tap(find.text('Bỏ qua').first);
      await tester.pumpAndSettle();
      expect(find.text('Tin a'), findsNothing);
      expect(api.posts.last.$1, '/news/signal');
      expect(api.posts.last.$2, {'topic': 'it_flutter', 'action': 'skip'});

      // health items carry the "not medical advice" note
      await tester.scrollUntilVisible(
        find.textContaining('không thay thế tư vấn y tế'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('không thay thế tư vấn y tế'), findsOneWidget);
    },
  );

  testWidgets(
    'market strip: chosen symbols, colored change, single-source flag, disclaimer',
    (tester) async {
      await tester.pumpWidget(_host(_NewsApi(), const MarketStrip()));
      await tester.pumpAndSettle();
      expect(find.text('136 triệu/lượng'), findsOneWidget);
      expect(find.text('+1.49%'), findsOneWidget);
      expect(find.text('-0.80% · 1 nguồn'), findsOneWidget);
      expect(
        find.text('44,6'),
        findsNothing,
      ); // FPT is not in the default strip
      expect(
        find.textContaining('không phải lời khuyên đầu tư'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'interests: weights listed, undo only where a previous weight exists',
    (tester) async {
      final api = _NewsApi();
      await tester.pumpWidget(_host(api, const NewsInterestsSection()));
      await tester.pumpAndSettle();
      expect(find.text('Flutter & Dart'), findsOneWidget);
      expect(find.text('Hoàn tác'), findsOneWidget);
      await tester.tap(find.text('Hoàn tác'));
      await tester.pumpAndSettle();
      expect(api.posts.last.$1, '/news/interests/it_flutter/undo');
    },
  );
}
