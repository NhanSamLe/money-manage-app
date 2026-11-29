import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/assistant/assistant_page.dart';
import 'package:lima/features/habits/habits_pages.dart';
import 'package:lima/features/notifications/notices.dart';
import 'package:lima/features/onboarding/onboarding_page.dart';
import 'package:lima/features/settings/about_page.dart';
import 'package:lima/features/today/today_page.dart';
import 'package:lima/ui/art/art.dart';
import 'package:lima/ui/lima_basics.dart';
import 'package:lima/ui/lima_offline.dart';
import 'package:lima/ui/lima_schedule.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/life_native.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'phase2_test.dart' show FakeLifeNative;
import 'support.dart';

Widget host(FakeServer server, Widget home) => ProviderScope(
  overrides: [
    limaApiProvider.overrideWithValue(server.api(cache: MemCache())),
    lifeNativeProvider.overrideWithValue(FakeLifeNative()),
    appVersionProvider.overrideWith((_) async => (name: '1.0.1', build: 2)),
  ],
  retry: (_, _) => null,
  child: MaterialApp(
    theme: buildLimaTheme(),
    home: Scaffold(body: home),
  ),
);

void tall(WidgetTester t) {
  t.view.physicalSize = const Size(390 * 3, 2400 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

Map<String, dynamic> emptyDay() => {
  'day': '2026-11-30',
  'events': [],
  'habits': [],
  'tasks': [],
  'conflicts': [],
  'free': [],
  'reminders': [],
  'wake': '06:30',
  'sleep': '23:00',
};

void main() {
  test('Bơ on the greeting: wave in the morning, sleepy in quiet hours, offline when offline', () {
    expect(greetingMood(DateTime(2026, 11, 30, 7, 30), offline: false), CompanionState.wave);
    expect(greetingMood(DateTime(2026, 11, 30, 23, 30), offline: false), CompanionState.sleepy);
    expect(greetingMood(DateTime(2026, 11, 30, 23, 30), offline: false, prefs: const NoticePrefs(quietOn: false)), CompanionState.idle);
    expect(greetingMood(DateTime(2026, 11, 30, 15), offline: false), CompanionState.idle);
    expect(greetingMood(DateTime(2026, 11, 30, 7, 30), offline: true), CompanionState.offline);
  });

  test('error views use the offline / error illustrations', () {
    expect(describeError(ApiException('OFFLINE', '')).art, LimaIllustrationKind.offline);
    expect(describeError(ApiException('SERVER', '', status: 503)).art, LimaIllustrationKind.error);
  });

  test('Material Symbols with a LiMa meaning map to LiMa icons; onboarding art in order', () {
    expect(limaIconFor[Symbols.fingerprint_rounded], LimaIcons.fingerprint);
    expect(limaIconFor[Symbols.encrypted_rounded], LimaIcons.vault);
    expect(limaIconFor[Symbols.verified_user_rounded], LimaIcons.shield);
    expect(limaIconFor[Symbols.auto_awesome_rounded], LimaIcons.sparkle);
    expect(onboardingArt, [
      LimaIllustrationKind.welcome,
      LimaIllustrationKind.secure,
      LimaIllustrationKind.rhythm,
      LimaIllustrationKind.permissions,
      LimaIllustrationKind.ready,
    ]);
  });

  testWidgets('Hôm nay: sky glow, no header art behind the actions, Bơ waving in the morning, empty schedule illustration', (t) async {
    tall(t);
    final server = FakeServer()..routes['GET /life/day'] = (_) => emptyDay();
    await t.pumpWidget(host(server, TodayPage(now: DateTime(2026, 11, 30, 8))));
    await t.pumpAndSettle();
    expect(find.byType(LimaBackdrop), findsOneWidget);
    expect(find.byType(LimaHeaderArt), findsNothing); // header art would sit behind the bell and settings buttons
    final c = t.widget<Companion>(find.byKey(const ValueKey('today-companion')));
    expect(c.state, CompanionState.wave);
    expect(c.accent, CompanionAccent.sunrise);
    expect(find.byWidgetPredicate((w) => w is LimaIllustration && w.kind == LimaIllustrationKind.emptySchedule), findsOneWidget);
    expect(find.text('Nhắn cho Bơ để xếp lịch'), findsOneWidget);
  });

  testWidgets('Thói quen: no header art behind the + button, empty illustration; a streak gets Bơ celebrating', (t) async {
    tall(t);
    final server = FakeServer()..routes['GET /life/habits'] = (_) => [];
    await t.pumpWidget(host(server, const HabitsPage()));
    await t.pumpAndSettle();
    expect(find.byType(LimaHeaderArt), findsNothing);
    expect(find.byWidgetPredicate((w) => w is LimaIllustration && w.kind == LimaIllustrationKind.emptyHabits), findsOneWidget);

    final s2 = FakeServer()
      ..routes['GET /life/habits'] = (_) => [
        {'id': 'h1', 'name': 'Uống nước', 'kind': 'OTHER', 'target': 8, 'period': 'DAY', 'today': 3, 'streak': 5},
        {'id': 'h2', 'name': 'Đọc sách', 'kind': 'STUDY', 'target': 1, 'period': 'DAY', 'today': 0, 'streak': 1},
      ];
    await t.pumpWidget(host(s2, const HabitsPage()));
    await t.pumpAndSettle();
    expect(t.widget<Companion>(find.byKey(const ValueKey('streak-h1'))).state, CompanionState.celebrate);
    expect(find.byKey(const ValueKey('streak-h2')), findsNothing);
  });

  testWidgets('Bơ chat: header says Bơ, thinking while waiting, talking after the reply', (t) async {
    final gate = Completer<void>();
    final client = MockClient((req) async {
      await gate.future;
      return http.Response.bytes(utf8.encode(jsonEncode({'data': {'reply': 'Đã ghi', 'actions': []}})), 200, headers: {'content-type': 'application/json'});
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        limaApiProvider.overrideWithValue(LimaApi(FakeStore(), client: client, cache: MemCache(), base: 'https://api.test/v1', token: () => 't')),
        lifeNativeProvider.overrideWithValue(FakeLifeNative()),
      ],
      child: MaterialApp(theme: buildLimaTheme(), home: const AssistantPage()),
    ));
    await t.pumpAndSettle();
    expect(find.text('Bơ'), findsOneWidget);
    expect(find.text('Nhắn cho Bơ'), findsOneWidget);
    expect(find.text('Trợ lý LiMa'), findsNothing);
    await t.enterText(find.byType(TextField), 'mai 6h chạy bộ');
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    expect(t.widget<Companion>(find.byKey(const ValueKey('assistant-companion'))).state, CompanionState.thinking);
    expect(find.text('Bơ đang nghĩ…'), findsWidgets);
    gate.complete();
    await t.pumpAndSettle();
    expect(find.text('Đã ghi'), findsOneWidget);
    expect(t.widget<Companion>(find.byKey(const ValueKey('assistant-companion'))).state, CompanionState.talking);
  });

  testWidgets('bottom nav: LiMa nav icons with the active variant; Bơ button uses the white sparkle', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildLimaTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: LimaBottomNav(index: 1, onTap: (_) {}, onAssistant: () {}),
          ),
        ),
      ),
    );
    final icons = t.widgetList<LimaIcon>(find.byType(LimaIcon)).map((i) => i.icon).toList();
    expect(icons, containsAll([LimaIcons.navToday, LimaIcons.navCalendarActive, LimaIcons.navHabits, LimaIcons.navReview, LimaIcons.sparkle]));
    expect(icons, isNot(contains(LimaIcons.navCalendar)));
    expect(t.widget<LimaIcon>(find.byWidgetPredicate((w) => w is LimaIcon && w.icon == LimaIcons.sparkle)).color, Colors.white);
    expect(find.byTooltip('Bơ'), findsOneWidget);
    expect(QuickLogBar.placeholder, 'Nhập tin nhắn cho Bơ');
  });

  testWidgets('onboarding shows the welcome illustration first', (t) async {
    tall(t);
    await t.pumpWidget(host(FakeServer(), const OnboardingPage()));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('onb-art-welcome')), findsOneWidget);
  });

  testWidgets('Giới thiệu LiMa: MoMa sections, version + build, open-source licences page', (t) async {
    tall(t);
    t.view.physicalSize = const Size(390 * 3, 3000 * 3); // the page grew a "Kết nối máy chủ" card
    await t.pumpWidget(host(FakeServer(), const AboutPage()));
    await t.pumpAndSettle();
    expect(find.text('LiMa — Life Manage'), findsOneWidget);
    expect(find.text('Phiên bản 1.0.1 (bản 2)'), findsOneWidget);
    for (final s in [
      'LiMa là gì',
      'Tính năng chính',
      'Quyền riêng tư',
      'Thông tin',
      'Cập nhật',
      'Nhà phát triển',
      'Bản quyền',
      'Điều khoản sử dụng',
      'Chính sách quyền riêng tư',
      'Kiểm tra cập nhật',
      'Kết nối máy chủ',
      'Máy chủ đang dùng',
      'Máy chủ chính',
      'Kiểm tra kết nối',
      'Làm tại Việt Nam',
    ]) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.textContaining('·'), findsNothing);
    await t.tap(find.text('Điều khoản sử dụng'));
    await t.pumpAndSettle();
    expect(find.text('1. Phạm vi'), findsOneWidget);
    Navigator.of(t.element(find.text('1. Phạm vi'))).pop();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('about-licenses')));
    await t.pumpAndSettle();
    expect(find.byType(LicensePage), findsOneWidget);
    expect(find.text('LiMa — Life Manage'), findsWidgets);
  });
}
