import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/life_native.dart';
import 'package:lima/core/models.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/assistant/assistant_page.dart';
import 'package:lima/features/home_widgets/quick_log_overlay.dart';
import 'package:lima/features/insights/insights_logic.dart';
import 'package:lima/features/insights/insights_pages.dart';
import 'package:lima/features/insights/wellbeing_support.dart';
import 'package:lima/features/today/integration_cards.dart';
import 'package:lima/features/vault/vault.dart';
import 'package:lima/features/vault/vault_page.dart';
import 'package:lima/integrations/integrations_page.dart';
import 'package:material_ui/material_ui.dart';

import 'integrations_test.dart' show FakeNative;
import 'phase2_test.dart' show FakeLifeNative, fastVault;
import 'support.dart';

Widget app(FakeServer server, Widget home, {LifeNative? native, FakeNative? ints}) => ProviderScope(
      overrides: [
        limaApiProvider.overrideWithValue(server.api(cache: MemCache())),
        if (native != null) lifeNativeProvider.overrideWithValue(native),
        if (ints != null) integrationsNativeProvider.overrideWithValue(ints),
      ],
      child: MaterialApp(theme: buildLimaTheme(), home: home),
    );

void main() {
  testWidgets('"Nói với LiMa" tile path: the assistant opens listening and sends the transcript', (tester) async {
    final server = FakeServer()..routes['POST /ai/agent'] = (_) => {'reply': 'Đã ghi chạy bộ lúc 06:00', 'actions': []};
    final n = FakeLifeNative()..listenResult = 'mai 6h chạy bộ';
    await tester.pumpWidget(app(server, const AssistantPage(listen: true), native: n));
    await tester.pumpAndSettle();
    expect(n.calls, ['listen']);
    expect(find.text('mai 6h chạy bộ'), findsOneWidget);
    expect(find.text('Đã ghi chạy bộ lúc 06:00'), findsOneWidget);
    expect(server.requests.where((r) => r.url.path.endsWith('/ai/agent')), hasLength(1));
  });

  testWidgets('assistant opened normally does not start listening', (tester) async {
    final n = FakeLifeNative();
    await tester.pumpWidget(app(FakeServer(), const AssistantPage(), native: n));
    await tester.pumpAndSettle();
    expect(n.calls, isEmpty);
  });

  testWidgets('quick-log overlay from the widget mic: listens, posts the line with its own id, closes', (tester) async {
    final server = FakeServer()..routes['POST /life/log'] = (_) => {'event': null};
    final n = FakeLifeNative()
      ..mic = true
      ..listenResult = 'vừa ăn trưa';
    await tester.pumpWidget(app(server, const QuickLogOverlay(), native: n));
    await tester.pumpAndSettle(const Duration(seconds: 1));
    final post = server.requests.singleWhere((r) => r.url.path.endsWith('/life/log'));
    expect(post.body, contains('vừa ăn trưa'));
    expect(post.body, contains('"id"'));
    expect(n.calls, ['listen', 'finish']);
  });

  testWidgets('Hôm nay integration cards: rain warning, unanswered chats, hidden when nothing is on', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1600 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final now = DateTime(2026, 11, 30, 6, 0);
    final server = FakeServer();
    server.routes['GET /integrations'] = (_) => {
          'settings': {'WEATHER': {'enabled': true}, 'REPLY_REMINDER': {'enabled': true}},
        };
    server.routes['GET /integrations/places'] = (_) => [{'id': 'p1', 'name': 'Nhà', 'kind': 'HOME', 'lat': 10.8, 'lon': 106.7}];
    server.routes['GET /integrations/weather'] = (_) => {'place': 'Nhà', 'rainMessage': 'Mưa lúc 07:00 - 09:00', 'commuteBufferMin': 10};
    final ints = FakeNative()
      ..chats = [
        {'app': 'zalo', 'sender': 'Minh Anh', 'conversationKey': 'k1', 'since': DateTime.now().subtract(const Duration(hours: 5)).millisecondsSinceEpoch, 'textHash': 'h', 'notificationKey': 'n1', 'canReply': true},
      ];
    final day = DayView.fromJson({'day': '2026-11-30', 'events': [], 'habits': [], 'tasks': [], 'conflicts': [], 'free': [], 'reminders': []});
    await tester.pumpWidget(app(server, Scaffold(body: ListView(children: [TodayIntegrationCards(day: day, now: DateTime.now())])), ints: ints));
    await tester.pumpAndSettle();
    expect(find.text('Trời có thể mưa'), findsOneWidget);
    expect(find.text('Mưa lúc 07:00 - 09:00'), findsOneWidget);
    expect(find.text('Chưa trả lời'), findsOneWidget);
    expect(find.text('Minh Anh'), findsOneWidget);

    final off = FakeServer()..routes['GET /integrations'] = (_) => {'settings': {}};
    await tester.pumpWidget(app(off, Scaffold(body: ListView(children: [TodayIntegrationCards(day: day, now: now)])), ints: FakeNative()));
    await tester.pumpAndSettle();
    expect(find.text('Trời có thể mưa'), findsNothing);
    expect(find.text('Chưa trả lời'), findsNothing);
  });

  testWidgets('energy card: peak hours on one line each, inputs and confidence behind the info tooltip', (tester) async {
    final c = energyModel(const {});
    await tester.pumpWidget(MaterialApp(theme: buildLimaTheme(), home: Scaffold(body: EnergyView(curve: c, now: DateTime(2026, 11, 30, 9)))));
    expect(find.text('Năng lượng hôm nay'), findsOneWidget);
    expect(find.textContaining('Hợp việc cần tập trung: '), findsNWidgets(c.peaks.length));
    expect(find.textContaining('·'), findsNothing);
  });

  testWidgets('vault: weak master refused at setup; wrong master refused; right master opens; FLAG_SECURE screen', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1800 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final server = FakeServer();
    Map<String, Object?>? key;
    final items = <Map<String, Object?>>[];
    server.routes['GET /life/vault/key'] = (_) => key;
    server.routes['GET /life/vault/items'] = (_) => items;
    final crypto = fastVault();
    await tester.pumpWidget(app(server, VaultPage(repo: VaultRepository(server.api(), crypto: crypto)), native: FakeLifeNative()));
    await tester.pumpAndSettle();
    expect(find.text('Tạo mật khẩu chính'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), '123456');
    await tester.enterText(find.byType(TextField).at(1), '123456');
    await tester.tap(find.text('Tạo két'));
    await tester.pumpAndSettle();
    expect(find.text('Mật khẩu chính cần ở mức Mạnh trở lên'), findsOneWidget);
    expect(find.text('Rất yếu'), findsOneWidget);

    // An existing vault with one item.
    await tester.runAsync(() async {
      final s = await crypto.setup('Ngựa-vằn-tím-2026!');
      key = {...s.envelope, 'version': 1};
      items.add({'id': 'a', 'ciphertext': await crypto.sealString(s.dataKey, '{"title":"Ngân hàng ABC","username":"sam","password":"x"}'), 'version': 1, 'deleted': false});
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app(server, VaultPage(repo: VaultRepository(server.api(), crypto: crypto)), native: FakeLifeNative()));
    await tester.pumpAndSettle();
    expect(find.text('Két đang khóa'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'sai-mat-khau');
    // Argon2id runs with real timers: tap and wait outside the fake clock.
    await tester.runAsync(() async {
      await tester.tap(find.text('Mở két'));
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.text('Mật khẩu chính không đúng'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Ngựa-vằn-tím-2026!');
    // Argon2id runs with real timers: tap and wait outside the fake clock.
    await tester.runAsync(() async {
      await tester.tap(find.text('Mở két'));
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(find.text('Ngân hàng ABC'), findsOneWidget);
    expect(find.text('sam'), findsOneWidget);
    expect(find.text('x'), findsNothing); // passwords are never rendered in the list
    await tester.pumpWidget(const SizedBox()); // dispose: timers cancelled, clipboard cleared
  });

  testWidgets('usage insight card: one fact per line', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildLimaTheme(),
      home: const Scaffold(body: UsageInsightCard(summary: {'days': 7, 'top_app': {'label': 'TikTok', 'minutes': 560, 'peak_hour': 23}, 'avg_min_per_day': 190, 'late_nights': 3, 'avg_unlocks': 80})),
    ));
    expect(find.text('TikTok 9 giờ 20 phút/tuần, nhiều nhất 23:00 - 00:00'), findsOneWidget);
    expect(find.text('Dùng điện thoại sau 23:00: 3 đêm'), findsOneWidget);
    expect(find.textContaining('xa giường'), findsOneWidget);
  });

  testWidgets('distress support: 115 first, Ngày Mai with its hours on its own line, both open the dialer', (tester) async {
    final dialed = <Uri>[];
    dialNumber = (u) async => dialed.add(u);
    await tester.pumpWidget(MaterialApp(
      theme: buildLimaTheme(),
      home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () => showWellbeingSupport(c, 'mình không muốn sống nữa'), child: const Text('mở'))))),
    ));
    await tester.tap(find.text('mở'));
    await tester.pumpAndSettle();
    expect(find.text('Bạn không một mình'), findsOneWidget);
    final first = tester.getTopLeft(find.text('Cấp cứu: 115 (24/7)'));
    final second = tester.getTopLeft(find.text('Đường dây Ngày Mai: 096 306 1414'));
    final hours = tester.getTopLeft(find.text('Thứ Tư - Chủ nhật, 13:00 - 20:30'));
    expect(first.dy, lessThan(second.dy));
    expect(second.dy, lessThan(hours.dy));
    expect(find.textContaining('·'), findsNothing);
    await tester.tap(find.text('Cấp cứu: 115 (24/7)'));
    await tester.tap(find.text('Đường dây Ngày Mai: 096 306 1414'));
    expect(dialed.map((u) => u.toString()), ['tel:115', 'tel:0963061414']);
    await tester.tap(find.text('Cảm ơn LiMa'));
    await tester.pumpAndSettle();
    expect(find.text('Bạn không một mình'), findsNothing);
  });
}
