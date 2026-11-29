import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/bo/bo_assist.dart';
import 'package:lima/core/life_native.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/calendar/calendar_page.dart';
import 'package:lima/features/habits/habits_pages.dart';
import 'package:lima/features/home_widgets/widgets_page.dart';
import 'package:lima/features/mindset/mindset_pages.dart';
import 'package:lima/ui/lima_feedback.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

/// Voice: the system recognizer answers with [said]; nothing else is used by the forms.
class _Native implements LifeNative {
  _Native([this.said]);
  final String? said;
  @override
  Future<String?> listen({String prompt = 'Nói với Bơ'}) async => said;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

FakeServer _server({Map<String, Object?>? fill}) {
  final s = FakeServer();
  s.routes['POST /life/tasks'] = (_) => {'ok': true};
  s.routes['POST /life/events'] = (_) => {'ok': true};
  s.routes['POST /life/habits'] = (_) => {'ok': true};
  if (fill != null) s.routes['POST /ai/fill'] = (_) => fill;
  return s;
}

Iterable<http.Request> _aiCalls(FakeServer s) => s.requests.where((r) => r.url.path.endsWith('/ai/fill'));
Iterable<http.Request> _writes(FakeServer s) => s.requests.where((r) => r.method == 'POST' && r.url.path.contains('/life/'));

/// A page with one button that opens [open] (the forms are sheets that close themselves after Lưu).
Widget _host(FakeServer s, void Function(BuildContext, WidgetRef) open, {LifeNative? native}) => ProviderScope(
      overrides: [limaApiProvider.overrideWithValue(s.api()), lifeNativeProvider.overrideWithValue(native ?? _Native())],
      retry: (_, _) => null,
      child: MaterialApp(
        theme: buildLimaTheme(),
        home: Scaffold(body: Consumer(builder: (c, ref, _) => Center(child: TextButton(onPressed: () => open(c, ref), child: const Text('Mở'))))),
      ),
    );

Future<void> _open(WidgetTester t, Widget w) async {
  t.view.physicalSize = const Size(1080, 6000);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
  await t.pumpWidget(w);
  await t.tap(find.text('Mở'));
  await t.pumpAndSettle();
}

Future<void> _say(WidgetTester t, String text) async {
  await t.enterText(find.byKey(const ValueKey('bo-sentence')), text);
  await t.testTextInput.receiveAction(TextInputAction.done);
  await t.pumpAndSettle();
}

String _field(WidgetTester t, String key) => t.widget<TextField>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField))).controller!.text;

// Thursday 26/11/2026, as in apps/api/test/unit/ai-fill.test.ts: "thứ 6" = 27/11 ahead, "thứ 2 tuần sau" = 30/11.
final _ctx = BoContext(today: DateTime(2026, 11, 26, 9), contacts: const ['Nam', 'Lan'], places: const ['Văn phòng']);
const _today = '2026-11-26';

void _rules(BoForm form, String text, Map<String, Object?> want) {
  test('${form.id}: "$text"', () {
    final r = boFillRules(form, text, _ctx);
    for (final e in want.entries) {
      expect(r.fields[e.key], e.value, reason: e.key);
    }
  });
}

void main() {
  group('offline rules, parity with POST /ai/fill: event', () {
    _rules(BoForm.event, 'họp nhóm 9h sáng mai', {'title': 'Họp nhóm', 'date': '2026-11-27', 'start_time': '09:00', 'kind': 'WORK'});
    _rules(BoForm.event, 'đi khám răng thứ 6 lúc 3h chiều', {'date': '2026-11-27', 'start_time': '15:00'});
    _rules(BoForm.event, 'sinh nhật Lan tối thứ 7', {'title': 'Sinh nhật Lan', 'date': '2026-11-28', 'start_time': '19:00', 'kind': 'SOCIAL'});
    _rules(BoForm.event, 'học tiếng anh 7h-9h tối thứ 3', {'date': '2026-12-01', 'start_time': '19:00', 'end_time': '21:00'});
    _rules(BoForm.event, 'gặp khách ở Highlands 10h mai', {'place': 'Highlands', 'start_time': '10:00', 'date': '2026-11-27', 'title': 'Gặp khách'});
    _rules(BoForm.event, 'đá bóng 17h chủ nhật', {'date': '2026-11-29', 'start_time': '17:00', 'kind': 'SPORT'});
    _rules(BoForm.event, 'nhắc trước 30 phút họp 14h', {'remind_minutes': 30, 'start_time': '14:00', 'title': 'Họp'});
    _rules(BoForm.event, 'cafe với Nam 8h30 sáng mai', {'start_time': '08:30', 'date': '2026-11-27'});
    _rules(BoForm.event, 'đi đám cưới 15/12 11h', {'date': '2026-12-15', 'start_time': '11:00'});
    _rules(BoForm.event, 'khám tổng quát ngày 5', {'date': '2026-12-05'});
    _rules(BoForm.event, 'họp phụ huynh 2 tuần nữa', {'date': '2026-12-10'});
    _rules(BoForm.event, 'đón con 16h30', {'start_time': '16:30'});
    _rules(BoForm.event, 'xem phim 19h tối nay', {'date': _today, 'start_time': '19:00'});
    _rules(BoForm.event, 'yoga 6h sáng mai', {'start_time': '06:00', 'date': '2026-11-27'});
    _rules(BoForm.event, 'đi Đà Lạt cuối tuần', {'date': '2026-11-28'});
    _rules(BoForm.event, 'đi chợ 7h kém 15 sáng', {'start_time': '06:45'});
    _rules(BoForm.event, 'họp 9h rưỡi', {'start_time': '09:30'});
    _rules(BoForm.event, 'phỏng vấn 10:30 thứ 2 tuần sau', {'start_time': '10:30', 'date': '2026-11-30'});
    _rules(BoForm.event, 'ăn tối với gia đình 7h tối chủ nhật', {'start_time': '19:00', 'date': '2026-11-29'});
    _rules(BoForm.event, 'nộp báo cáo trước 17h mai', {'start_time': '17:00', 'date': '2026-11-27'});
    _rules(BoForm.event, 'tiệc công ty 18h ngày 20/12 tại Gem Center', {'place': 'Gem Center', 'date': '2026-12-20', 'start_time': '18:00'});
    _rules(BoForm.event, 'gọi mẹ 8h tối', {'start_time': '20:00', 'date': null});
    _rules(BoForm.event, 'chạy bộ 5h30 sáng', {'start_time': '05:30'});
    _rules(BoForm.event, 'họp online 14h-15h30 thứ 4', {'start_time': '14:00', 'end_time': '15:30', 'date': '2026-12-02'});
    _rules(BoForm.event, 'đi bơi chiều mai', {'date': '2026-11-27', 'start_time': '15:00'});
    _rules(BoForm.event, 'khai giảng 3 ngày nữa 8h', {'date': '2026-11-29', 'start_time': '08:00'});
    _rules(BoForm.event, 'đưa xe đi bảo dưỡng sáng thứ 7', {'date': '2026-11-28', 'start_time': '07:30'});
    _rules(BoForm.event, 'hop nhom 9h sang mai', {'date': '2026-11-27', 'start_time': '09:00'});
    _rules(BoForm.event, 'nhắc trước 1 tiếng đi sân bay 6h sáng 1/12', {'remind_minutes': 60, 'start_time': '06:00', 'date': '2026-12-01'});
    _rules(BoForm.event, 'họp lớp 18h 31/12', {'date': '2026-12-31', 'start_time': '18:00'});
    // LiMa's short notes: accents restored on the phone (expandShort), place and kind too.
    _rules(BoForm.event, 'cf vs Nam q1 mai', {'title': 'Cà phê với Nam', 'place': 'Quận 1', 'kind': 'SOCIAL', 'date': '2026-11-27'});
    _rules(BoForm.event, 'họp ở văn phòng 9h', {'place': 'Văn phòng', 'start_time': '09:00', 'title': 'Họp'});
  });

  group('offline rules, parity with POST /ai/fill: task, habit, journal, place, lunar', () {
    _rules(BoForm.task, 'nộp thuế trước cuối tháng', {'due_date': '2026-11-30', 'title': 'Nộp thuế'});
    _rules(BoForm.task, 'gửi báo cáo gấp mai', {'priority': 'high', 'due_date': '2026-11-27'});
    _rules(BoForm.task, 'mua quà sinh nhật mẹ thứ 7', {'due_date': '2026-11-28'});
    _rules(BoForm.task, 'gọi điện cho ngân hàng 10h', {'due_time': '10:00'});
    _rules(BoForm.task, 'dọn nhà khi rảnh', {'priority': 'low', 'title': 'Dọn nhà'});
    _rules(BoForm.task, 'trả sách thư viện 5/12', {'due_date': '2026-12-05'});
    _rules(BoForm.task, 'đóng tiền học cuối tháng sau', {'due_date': '2026-12-31'});
    _rules(BoForm.task, 'học bài 2 ngày nữa', {'due_date': '2026-11-28'});
    _rules(BoForm.task, 'sửa xe quan trọng', {'priority': 'high'});
    _rules(BoForm.task, 'đặt vé tết tuần sau', {'due_date': '2026-12-03'});
    _rules(BoForm.task, 'lam bai tap toan mai', {'due_date': '2026-11-27'});
    _rules(BoForm.task, 'thanh toán thẻ tín dụng ngày 15', {'due_date': '2026-12-15'});
    _rules(BoForm.task, 'mua sữa cho con tối nay', {'due_date': _today});
    _rules(BoForm.task, 'gửi hồ sơ trước 17h thứ 6', {'due_date': '2026-11-27', 'due_time': '17:00'});
    _rules(BoForm.task, 'tt tiền điện chủ nhật', {'due_date': '2026-11-29', 'title': 'Thanh toán tiền điện'});
    _rules(BoForm.task, 'viết blog không gấp', {'priority': 'low'});
    _rules(BoForm.task, 'chuẩn bị thuyết trình khẩn', {'priority': 'high'});
    _rules(BoForm.task, 'dọn tủ quần áo mất 45 phút', {'estimate_min': 45, 'title': 'Dọn tủ quần áo'});
    _rules(BoForm.task, 'viết báo cáo 2 tiếng trước thứ 6', {'estimate_min': 120, 'due_date': '2026-11-27'});
    _rules(BoForm.habit, 'uống 8 ly nước mỗi ngày nhắc 9h', {'frequency': 'DAILY', 'target': 8, 'unit': 'ly', 'remind_time': '09:00', 'name': 'Uống nước'});
    _rules(BoForm.habit, 'chạy bộ 3 lần/tuần', {'frequency': 'WEEKLY', 'times_per_week': 3, 'kind': 'SPORT'});
    _rules(BoForm.habit, 'đọc sách 30 phút mỗi tối', {'target': 30, 'unit': 'phút', 'name': 'Đọc sách', 'remind_time': '19:00'});
    _rules(BoForm.journalMeta, 'vui, đi cafe #banbe', {'mood': 4, 'tags': ['banbe']});
    _rules(BoForm.journalMeta, 'hôm qua mệt quá', {'mood': 2, 'date': '2026-11-25'});
    _rules(BoForm.placeRename, 'đây là quán phở Thìn', {'kind': 'food', 'name': 'Quán phở Thìn'});
    _rules(BoForm.placeRename, 'công ty', {'kind': 'work'});
    _rules(BoForm.placeRename, 'phòng tập California', {'kind': 'gym'});
    _rules(BoForm.lunar, 'giỗ ông nội 15/7 âm', {'name': 'Giỗ ông nội', 'lunar_day': 15, 'lunar_month': 7});
    _rules(BoForm.lunar, 'rằm tháng giêng', {'lunar_day': 15, 'lunar_month': 1});
    _rules(BoForm.lunar, 'sinh nhật bà ngày 3 tháng 8 âm lịch', {'name': 'Sinh nhật bà', 'lunar_day': 3, 'lunar_month': 8});

    test('activity kind is read from the words', () {
      expect(boFillRules(BoForm.event, 'khám răng 3h chiều', _ctx).fields['kind'], isNull);
      expect(boLifeKind('chạy bộ'), 'SPORT');
    });

    test('a bare small hour is unsure: afternoon proposed, the morning one tap away', () {
      final r = boFillRules(BoForm.event, 'gặp Lan 3h', _ctx);
      expect(r.fields['start_time'], '15:00');
      expect(r.low('start_time'), isTrue);
      expect(r.alternatives['start_time'], ['03:00']);
    });

    test('the server is asked only when the rules are unsure, never for private forms', () {
      expect(boNeedsAi(BoForm.event, boFillRules(BoForm.event, 'họp nhóm 9h sáng mai', _ctx)), isFalse);
      expect(boNeedsAi(BoForm.event, boFillRules(BoForm.event, '9h mai', _ctx)), isTrue);
      expect(boNeedsAi(BoForm.journalMeta, const BoFill()), isFalse);
      expect(boNeedsAi(BoForm.lunar, const BoFill()), isFalse);
    });

    test('never throws on odd input', () {
      for (final s in ['', '???', '🙂 9h', '9' * 400, 'thứ 9 ngày 45/13', '#' * 30]) {
        for (final f in BoForm.values) {
          expect(() => boFillRules(f, s, _ctx), returnsNormally);
        }
      }
    });
  });

  group('forms with Bơ', () {
    testWidgets('Việc mới: defaults are pre-filled and marked "Bơ đoán"', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showTaskSheet(c, ref)));
      expect(find.byKey(const ValueKey('bo-sentence-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsNWidgets(2)); // estimate 30 phút, priority Vừa
      expect(find.text('30 phút'), findsWidgets);
      expect(find.text('Vừa'), findsOneWidget);
      // The ⓘ explains why, in the standard dialog.
      await t.tap(find.byKey(const ValueKey('bo-guess-tag')).first);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('lima-dialog-icon')), findsOneWidget);
      await t.tap(find.text('Đã hiểu'));
      await t.pumpAndSettle();
      expect(_writes(s), isEmpty);
    });

    testWidgets('Việc mới: one sentence fills the form; nothing is saved until Lưu is tapped', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showTaskSheet(c, ref)));
      await _say(t, 'gửi báo cáo gấp trước 17h mai');
      expect(_field(t, 'task-title'), 'Gửi báo cáo');
      expect(find.text('Cao'), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-summary')), findsOneWidget);
      // Sure rules: no AI call, and no write at all before the tap.
      expect(_aiCalls(s), isEmpty);
      expect(_writes(s), isEmpty);

      await t.tap(find.text('Lưu việc'));
      await t.pumpAndSettle();
      final body = jsonDecode(_writes(s).single.body) as Map;
      expect(body['title'], 'Gửi báo cáo');
      expect(body['priority'], 1);
      final due = DateTime.parse(body['due_at'] as String).toLocal();
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      expect((due.year, due.month, due.day, due.hour), (tomorrow.year, tomorrow.month, tomorrow.day, 17));
    });

    testWidgets('Việc mới: one-tap chips set the estimate and the due date', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showTaskSheet(c, ref)));
      await t.enterText(find.descendant(of: find.byKey(const ValueKey('task-title')), matching: find.byType(TextField)), 'Dọn nhà');
      await t.tap(find.byKey(const ValueKey('bo-chip-1 giờ')));
      await t.tap(find.byKey(const ValueKey('bo-chip-Mai')));
      await t.pumpAndSettle();
      await t.tap(find.text('Lưu việc'));
      await t.pumpAndSettle();
      final body = jsonDecode(_writes(s).single.body) as Map;
      expect(body['estimate_min'], 60);
      expect(DateTime.parse(body['due_at'] as String).toLocal().hour, 23);
    });

    testWidgets('Thêm vào lịch: an unsure value gets the amber frame and "Hay là"', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showAddBlockSheet(c, ref, DateTime(2026, 11, 26), '13:00', '15:00')));
      await _say(t, 'đi Đà Lạt cuối tuần');
      expect(find.byKey(const ValueKey('bo-low-date')), findsOneWidget);
      expect(find.text('Bơ đoán, xem lại'), findsWidgets);
      expect(find.text('Hay là'), findsOneWidget);
      expect(find.text('Thứ Bảy, 28/11'), findsOneWidget);
      // One tap on the alternative: Sunday, and the field is the owner's now.
      await t.tap(find.byKey(const ValueKey('bo-chip-29/11/2026')));
      await t.pumpAndSettle();
      expect(find.text('Chủ nhật, 29/11'), findsOneWidget);
      expect(find.byKey(const ValueKey('bo-low-date')), findsNothing);
      expect(_writes(s), isEmpty);
    });

    testWidgets('Thêm vào lịch: the mic fills the form; Lưu sends the times of the sentence', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showAddBlockSheet(c, ref, DateTime(2026, 11, 26), '13:00', '15:00'), native: _Native('họp nhóm 9h sáng mai')));
      await t.tap(find.byKey(const ValueKey('bo-mic')));
      await t.pumpAndSettle();
      expect(_field(t, 'block-title'), 'Họp nhóm');
      expect(find.text('Làm việc'), findsOneWidget);
      expect(_writes(s), isEmpty);
      await t.tap(find.text('Thêm vào lịch'));
      await t.pumpAndSettle();
      final body = jsonDecode(_writes(s).single.body) as Map;
      expect(body['kind'], 'WORK');
      final start = DateTime.parse(body['start_at'] as String).toLocal();
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      expect((start.month, start.day, start.hour), (tomorrow.month, tomorrow.day, 9));
    });

    testWidgets('Thêm vào lịch: a photo fills from rules only, never the AI', (t) async {
      final s = _server(fill: {'fields': {'title': 'x'}});
      await _open(
          t,
          _host(s, (c, ref) => showLimaSheetForTest(c,
              EventForm(date: DateTime(2026, 11, 26), start: '13:00', end: '15:00', readPhoto: () async => 'Tiệc cưới Lan\n18h ngày 20/12'))));
      await t.tap(find.byKey(const ValueKey('bo-camera')));
      await t.pumpAndSettle();
      expect(_field(t, 'block-title'), contains('Tiệc cưới Lan'));
      expect(find.text('18:00'), findsOneWidget);
      expect(_aiCalls(s), isEmpty);
      expect(_writes(s), isEmpty);
    });

    testWidgets('unsure rules + online: the server fill is used (names only in the context)', (t) async {
      final s = _server(fill: {
        'form': 'event',
        'ai': true,
        'fields': {'title': 'Họp nhóm', 'start_time': '09:00'},
        'confidence': {'title': 0.8, 'start_time': 0.9},
        'alternatives': {},
        'questions': ['Bạn họp ở đâu?'],
      });
      await _open(t, _host(s, (c, ref) => showAddBlockSheet(c, ref, DateTime(2026, 11, 26), '13:00', '15:00')));
      await _say(t, '9h mai');
      final req = jsonDecode(_aiCalls(s).single.body) as Map;
      expect(req['form'], 'event');
      expect(req['text'], '9h mai');
      expect((req['context'] as Map).keys.toSet().difference({'today', 'places', 'contacts'}), isEmpty);
      expect(_field(t, 'block-title'), 'Họp nhóm');
      expect(find.text('Bạn họp ở đâu?'), findsOneWidget);
      expect(_writes(s), isEmpty);
    });

    testWidgets('offline: the rules answer stands, nothing is queued', (t) async {
      final s = _server()..offline = true;
      await _open(t, _host(s, (c, ref) => showAddBlockSheet(c, ref, DateTime(2026, 11, 26), '13:00', '15:00')));
      await _say(t, '9h mai');
      expect(find.byKey(const ValueKey('bo-summary')), findsOneWidget);
      expect(find.text('09:00'), findsOneWidget);
      expect(_writes(s), isEmpty);
    });

    testWidgets('Thói quen mới: common habit chip, then a sentence', (t) async {
      final s = _server();
      await _open(t, _host(s, (c, ref) => showHabitSheet(c, ref)));
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsWidgets); // 1 lần mỗi ngày
      await _say(t, 'chạy bộ 3 lần/tuần nhắc 6h sáng');
      expect(_field(t, 'habit-name'), 'Chạy bộ');
      expect(_field(t, 'habit-target'), '3');
      expect(find.text('Số lần mỗi tuần'), findsOneWidget);
      expect(find.text('06:00'), findsWidgets);
      await t.tap(find.text('Lưu thói quen'));
      await t.pumpAndSettle();
      final body = jsonDecode(_writes(s).single.body) as Map;
      expect(body, containsPair('period', 'WEEK'));
      expect(body, containsPair('target', 3));
      expect(body, containsPair('kind', 'SPORT'));
      expect(body, containsPair('usual_time', '06:00'));
    });
  });

  group('privacy: end-to-end encrypted screens never call /ai/fill', () {
    test('journal metadata and lunar days stay on the phone even when the caller allows AI', () async {
      final s = _server(fill: {'fields': {'mood': 5}});
      final svc = BoFillService(s.api());
      final r = await svc.fill(BoForm.journalMeta, 'hôm nay hơi buồn, cãi nhau với sếp #congviec', _ctx);
      expect(r.fields['mood'], 2);
      await svc.fill(BoForm.lunar, '???', _ctx);
      expect(_aiCalls(s), isEmpty);
      expect(s.requests, isEmpty);
    });

    testWidgets('journal metadata bar: rules only, no request carries the sentence', (t) async {
      final s = _server(fill: {'fields': {'mood': 5}});
      BoFill? got;
      await t.pumpWidget(ProviderScope(
        overrides: [limaApiProvider.overrideWithValue(s.api())],
        child: MaterialApp(
          theme: buildLimaTheme(),
          home: Scaffold(body: BoSentenceBar(form: BoForm.journalMeta, context: () async => _ctx, onFill: (r, _) => got = r)),
        ),
      ));
      await _say(t, 'mệt quá #deadline');
      expect(got?.fields['mood'], 2);
      expect(got?.fields['tags'], ['deadline']);
      expect(s.requests.where((r) => r.body.contains('deadline')), isEmpty);
      expect(_aiCalls(s), isEmpty);
    });

    testWidgets('Ngày âm lịch: rules on the phone, no network at all', (t) async {
      final s = _server(fill: {'fields': {'name': 'x'}});
      await _open(t, _host(s, (c, ref) => showLimaSheetForTest(c, const LunarDayForm())));
      await _say(t, 'giỗ ông nội 15/7 âm');
      expect(_field(t, 'lunar-name'), 'Giỗ ông nội');
      expect(find.text('Ngày 15'), findsOneWidget);
      expect(find.text('Tháng 7'), findsOneWidget);
      expect(s.requests, isEmpty);
    });

    testWidgets('Nhật ký quyết định: no sentence bar; a default and fixed chips only', (t) async {
      final s = _server(fill: {'fields': {}});
      t.view.physicalSize = const Size(1080, 6000);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      await t.pumpWidget(ProviderScope(
        overrides: [limaApiProvider.overrideWithValue(s.api())],
        child: MaterialApp(theme: buildLimaTheme(), home: const MindsetToolPage(tool: 'decision')),
      ));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bo-sentence-bar')), findsNothing);
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsOneWidget);
      await t.enterText(find.byType(TextField).first, 'Đổi việc sang công ty mới');
      await t.tap(find.byKey(const ValueKey('bo-chip-90 ngày')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bo-guess-tag')), findsNothing);
      expect(_aiCalls(s), isEmpty);
      expect(s.requests, isEmpty);
    });
  });
}

/// Opens [child] in the standard LiMa sheet.
Future<void> showLimaSheetForTest(BuildContext c, Widget child) => showLimaSheet<void>(c, title: 'Biểu mẫu', child: child);
