import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/integrations/geofence.dart';
import 'package:lima/integrations/integrations_api.dart';
import 'package:lima/integrations/integrations_service.dart';
import 'package:lima/integrations/lunar.dart';
import 'package:lima/integrations/mail_digest.dart';
import 'package:lima/integrations/native_bridge.dart';
import 'package:lima/integrations/notices.dart';
import 'package:lima/integrations/reply_suggest.dart';
import 'package:lima/integrations/reply_tracker.dart';

import 'support.dart';

/// Fake Android side: records every call; nothing is sent unless [reply] is called.
class FakeNative implements IntegrationsNative {
  bool access = true;
  bool always = true;
  bool replyActionAlive = true;
  final calls = <String>[];
  final sent = <(String, String)>[];
  final copied = <(String, String)>[];
  final wiped = <String>[];
  List<String> texts = ['Tối nay đi ăn không?'];
  List<Map<Object?, Object?>> mail = [];
  List<Map<Object?, Object?>> chats = [];
  List<Map<Object?, Object?>> geo = [];
  List<Map<String, Object?>> fences = [];
  Map<String, Object?> config = {};

  @override
  Future<bool> notificationAccess() async => access;
  @override
  Future<void> openNotificationAccess() async => calls.add('openNotificationAccess');
  @override
  Future<void> configure({required bool mail, required bool replies, required bool voice, required Set<String> workGroups, required int delayMinutes}) async =>
      config = {'mail': mail, 'replies': replies, 'voice': voice, 'workGroups': workGroups, 'delay': delayMinutes};
  @override
  Future<List<Map<Object?, Object?>>> drainMail() async {
    final m = mail;
    mail = [];
    return m;
  }

  @override
  Future<List<Map<Object?, Object?>>> pendingChats() async => chats;
  @override
  Future<void> dismissChat(String conversationKey) async => calls.add('dismiss:$conversationKey');
  @override
  Future<List<String>> recentMessages(String notificationKey) async {
    calls.add('recent:$notificationKey');
    return texts;
  }

  @override
  Future<bool> reply(String notificationKey, String text) async {
    calls.add('reply');
    if (!replyActionAlive) return false;
    sent.add((notificationKey, text));
    return true;
  }

  @override
  Future<void> copyAndOpen(String package, String text) async => copied.add((package, text));
  @override
  Future<bool> locationAlways() async => always;
  @override
  Future<void> requestLocationAlways() async {}
  @override
  Future<void> setGeofences(List<Map<String, Object?>> places) async => fences = places;
  @override
  Future<void> clearGeofences() async => fences = [];
  @override
  Future<List<Map<Object?, Object?>>> drainGeofence() async {
    final g = geo;
    geo = [];
    return g;
  }

  @override
  Future<void> wipe(String feature) async => wiped.add(feature);
  @override
  Future<String?> launchAction() async => null;
  @override
  Future<void> secure(bool on) async => calls.add('secure:$on');
}

NoticeEvent chat(String sender, String text, DateTime at, {String pkg = 'com.zing.zalo', String? conv, bool group = false, bool self = false, String key = 'k1'}) =>
    NoticeEvent(type: 'posted', package: pkg, key: key, at: at, title: sender, text: text, conversationTitle: conv, isGroup: group, hasReplyAction: true, fromSelf: self);

void main() {
  group('lunar calendar (on device)', () {
    test('Tết 2023-2027 match the official dates', () {
      final tet = {2023: DateTime(2023, 1, 22), 2024: DateTime(2024, 2, 10), 2025: DateTime(2025, 1, 29), 2026: DateTime(2026, 2, 17), 2027: DateTime(2027, 2, 6)};
      tet.forEach((y, d) {
        expect(Lunar.toSolar(1, 1, y), d, reason: 'Tết $y');
        expect(Lunar.fromSolar(d), LunarDate(1, 1, y));
      });
    });

    test('leap month 2020 (tháng 4 nhuận) and the day before Tết', () {
      expect(Lunar.fromSolar(DateTime(2020, 5, 23)), const LunarDate(1, 4, 2020, leap: true));
      expect(Lunar.toSolar(1, 4, 2020, leap: true), DateTime(2020, 5, 23));
      expect(Lunar.toSolar(1, 5, 2021, leap: true), isNull); // no leap month that year
      expect(Lunar.fromSolar(DateTime(2026, 2, 16)).month, 12);
    });

    test('holidays include Giao thừa, Mùng 1-3, Giỗ Tổ, rằm and personal giỗ', () {
      final h = VnHolidays.between(DateTime(2026, 2, 1), DateTime(2026, 4, 30), personal: const [LunarAnniversary(name: 'Giỗ ông nội', day: 15, month: 2)]);
      String? on(DateTime d) => h.where((x) => x.date == d).map((x) => x.name).firstOrNull;
      expect(on(DateTime(2026, 2, 16)), 'Giao thừa');
      expect(on(DateTime(2026, 2, 17)), 'Mùng 1 Tết');
      expect(on(DateTime(2026, 2, 19)), 'Mùng 3 Tết');
      expect(h.any((x) => x.name == 'Giỗ Tổ Hùng Vương' && x.dayOff), isTrue);
      expect(h.any((x) => x.name == 'Rằm tháng Giêng'), isTrue);
      expect(h.any((x) => x.name == 'Giỗ ông nội' && x.kind == HolidayKind.personal), isTrue);
      expect(on(DateTime(2026, 4, 30)), 'Ngày Giải phóng miền Nam');
      expect(VnHolidays.between(DateTime(2026, 1, 1), DateTime(2029, 1, 1)), isEmpty); // range cap
    });
  });

  group('important mail (on device)', () {
    final at = DateTime(2026, 11, 29, 9);
    NoticeEvent mail(String from, String text) => NoticeEvent(type: 'posted', package: 'com.google.android.gm', key: 'g$from$text', at: at, title: from, text: text);

    test('contacts and deadlines up, promotions and no-reply down', () {
      final d = MailDigest(contacts: {'cô lan'});
      expect(d.consider(mail('Cô Lan', 'Nhắc lịch học bù thứ Bảy')), isNotNull);
      expect(d.consider(mail('Phòng Đào tạo', 'Hạn chót nộp học phí 05/12')), isNotNull);
      expect(d.consider(mail('Shopee <no-reply@shopee.vn>', 'Flash sale giảm giá 50% hôm nay')), isNull);
      expect(d.consider(mail('newsletter@medium.com', 'Bản tin tuần này')), isNull);
    });

    test('OTP / security mails are never kept, even from contacts', () {
      final d = MailDigest(contacts: {'vietcombank'});
      expect(d.consider(mail('Vietcombank', 'Mã OTP của bạn là 123456')), isNull);
      expect(MailDigest.isSecret('Your verification code is 8812'), isTrue);
    });

    test('learns from taps and keeps items 7 days', () {
      final d = MailDigest();
      expect(d.consider(mail('Anh Minh', 'Hợp đồng thuê nhà')), isNotNull);
      d.learn('Anh Minh', important: false);
      d.learn('Anh Minh', important: false);
      expect(d.consider(mail('Anh Minh', 'Hợp đồng thuê nhà')), isNull);
      final items = [MailItem(id: 'a', sender: 'x', subject: 's', at: at, score: 3), MailItem(id: 'b', sender: 'y', subject: 's', at: at.subtract(const Duration(days: 8)), score: 3)];
      expect(MailDigest.prune(items, at.add(const Duration(days: 1))).map((i) => i.id), ['a']);
    });
  });

  group('reply reminders (fixtures)', () {
    final t0 = DateTime(2026, 11, 29, 15, 20);

    test('1:1 tracked; groups, conversation titles and work groups excluded', () {
      final tr = ReplyTracker(workGroups: {'Team Dự án A'});
      tr.handle(chat('Lan', 'Tối nay đi ăn không?', t0));
      tr.handle(chat('Minh', 'Họp lúc 9h nhé', t0, conv: 'Lớp K20', key: 'k2'));
      tr.handle(chat('Hà', 'ok', t0, group: true, key: 'k3'));
      tr.handle(chat('Team Dự án A', 'Deadline mai', t0, pkg: 'com.facebook.orca', key: 'k4'));
      tr.handle(chat('Nhóm bạn: Tú', 'alo', t0, key: 'k5')); // Zalo "Group: sender"
      expect(tr.pending.values.map((p) => p.sender), ['Lan']);
      expect(tr.pending.values.single.textHash, isNot(contains('ăn'))); // hash only, no text
      expect(jsonEncode(tr.pending.values.single.toJson()), isNot(contains('Tối nay')));
    });

    test('answered by own message or by opening the chat; Gmail ignored', () {
      final tr = ReplyTracker();
      tr.handle(chat('Lan', 'hello', t0));
      tr.handle(chat('Lan', 'ừ', t0.add(const Duration(minutes: 5)), self: true));
      expect(tr.pending, isEmpty);
      tr.handle(chat('Lan', 'hello', t0));
      tr.handle(NoticeEvent(type: 'removed', package: 'com.zing.zalo', key: 'k1', at: t0, title: 'Lan', removalReason: 1));
      expect(tr.pending, isEmpty);
      tr.handle(chat('Lan', 'hello', t0));
      tr.handle(NoticeEvent(type: 'removed', package: 'com.zing.zalo', key: 'k1', at: t0, title: 'Lan', removalReason: 2)); // swiped away: still unanswered
      expect(tr.pending, hasLength(1));
      tr.handle(NoticeEvent(type: 'posted', package: 'com.google.android.gm', key: 'g', at: t0, title: 'x', text: 'y'));
      expect(tr.pending, hasLength(1));
    });

    test('3 h delay, keeps first time, quiet hours 23:00-06:59, batched text', () {
      final tr = ReplyTracker();
      tr.handle(chat('Lan', 'a', t0));
      tr.handle(chat('Lan', 'b', t0.add(const Duration(hours: 1))));
      tr.handle(chat('Huy', 'c', t0.add(const Duration(minutes: 30)), pkg: 'com.facebook.orca', key: 'k9'));
      expect(tr.due(t0.add(const Duration(hours: 2, minutes: 59))), isEmpty);
      final due = tr.due(t0.add(const Duration(hours: 3, minutes: 30)));
      expect(due.map((c) => c.sender), ['Lan', 'Huy']);
      expect(ReplyTracker.reminderText(due), 'Bạn chưa trả lời Lan (Zalo) từ 15:20\nBạn chưa trả lời Huy (Messenger) từ 15:50');
      expect(ReplyTracker.reminderText(due), isNot(contains('·')));
      expect(tr.due(DateTime(2026, 11, 29, 23, 30)), isEmpty);
      expect(tr.due(DateTime(2026, 11, 30, 6, 59)), isEmpty);
      expect(ReplyTracker.deferQuiet(DateTime(2026, 11, 29, 23, 10)), DateTime(2026, 11, 30, 7));
      expect(ReplyTracker.deferQuiet(DateTime(2026, 11, 30, 2)), DateTime(2026, 11, 30, 7));
      expect(ReplyTracker.deferQuiet(DateTime(2026, 11, 30, 9)), DateTime(2026, 11, 30, 9));
    });

    test('hash matches the Kotlin implementation (FNV-1a 64)', () {
      expect(shortHash(''), 'cbf29ce484222325');
      expect(shortHash('a'), 'af63dc4c8601ec8c');
      expect(shortHash('foobar'), '85944171f73967e8');
    });
  });

  group('suggested replies', () {
    late FakeServer server;
    late FakeNative native;
    var consent = true;
    final pending = PendingChat(app: NoticeApp.zalo, sender: 'Lan', conversationKey: 'c1', since: DateTime(2026, 11, 29, 15, 20), textHash: 'h', notificationKey: 'n1', canReply: true);

    setUp(() {
      server = FakeServer();
      native = FakeNative();
      consent = true;
      server.routes['POST /integrations/reply/suggest'] = (r) => {'replies': ['Ok, 7h nhé', 'Để mình xem lịch đã', 'Hôm nay mình bận rồi']};
    });

    ReplySuggester make({Set<String> work = const {}}) =>
        ReplySuggester(api: IntegrationsApi(server.api()), native: native, consent: () => consent, workGroups: work);

    test('consent off → no network call and no native read', () async {
      consent = false;
      final r = await make().suggest(pending);
      expect(r.status, SuggestStatus.consentOff);
      expect(server.requests, isEmpty);
      expect(native.calls, isEmpty);
    });

    test('OTP / banking text → no network call', () async {
      native.texts = ['Mã OTP của bạn là 482913, không chia sẻ cho ai'];
      expect((await make().suggest(pending)).status, SuggestStatus.sensitive);
      native.texts = ['Chuyển khoản ngay vào tài khoản ngân hàng này giúp mình'];
      expect((await make().suggest(pending)).status, SuggestStatus.sensitive);
      expect(server.requests, isEmpty);
    });

    test('work group excluded before any call', () async {
      final r = await make(work: {'lan'}).suggest(pending);
      expect(r.status, SuggestStatus.excluded);
      expect(server.requests, isEmpty);
    });

    test('one call with style + context; suggestions are NOT sent automatically', () async {
      final s = make();
      final r = await s.suggest(pending, context: ReplyContext.fromCalendar([
        {'start': DateTime(2026, 11, 29, 15).toIso8601String(), 'end': DateTime(2026, 11, 29, 16, 30).toIso8601String(), 'title': 'Họp nhóm'},
      ], DateTime(2026, 11, 29, 15, 40)).withTransfer('1.020.000 ₫', 'Lan'));
      expect(r.status, SuggestStatus.ok);
      expect(r.replies, hasLength(3));
      expect(server.requests, hasLength(1));
      final body = jsonDecode(server.requests.single.body) as Map;
      expect(body['is_group'], false);
      expect(body['context'], {'busy_until': '16:30', 'busy_what': 'Họp nhóm', 'transfer': {'amount': '1.020.000 ₫', 'to': 'Lan'}});
      expect(native.sent, isEmpty);
      expect(native.calls, isNot(contains('reply')));
    });

    test('tap sends through RemoteInput; gone notification → copy and open', () async {
      final s = make();
      expect(await s.send(pending, 'Ok, 7h nhé 😄'), SendOutcome.sent);
      expect(native.sent, [('n1', 'Ok, 7h nhé 😄')]);
      expect(native.calls, contains('dismiss:c1'));
      expect(s.style.samples, 1);
      native.replyActionAlive = false;
      expect(await s.send(pending, 'Dạ vâng ạ'), SendOutcome.copiedAndOpened);
      expect(native.copied, [('com.zing.zalo', 'Dạ vâng ạ')]);
      expect(native.sent, hasLength(1));
    });

    test('style learns only from chosen replies', () {
      var st = const StyleProfile();
      st = st.learn('Dạ vâng ạ, em cảm ơn anh');
      expect(st.formal, isTrue);
      expect(st.toWire().keys, ['formal', 'emoji', 'avgLen']);
      expect(isSensitiveMessage('Tối nay ăn gì'), isFalse);
    });
  });

  group('service, geofence and toggles', () {
    test('geofence: registers only with location always; drains events idempotently', () async {
      final server = FakeServer();
      final native = FakeNative()..always = false;
      server.routes['GET /integrations/places'] = (_) => [
            {'id': 'p1', 'name': 'Nhà', 'kind': 'HOME', 'lat': 10.77, 'lon': 106.7, 'radius_m': 150},
          ];
      server.routes['POST /integrations/places/events'] = (_) => {'new': true};
      final g = GeofenceSync(IntegrationsApi(server.api()), native);
      expect(await g.register(), isFalse);
      expect(native.fences, isEmpty);
      native.always = true;
      expect(await g.register(), isTrue);
      expect(native.fences.single['id'], 'p1');
      native.geo = [
        {'id': 'e1', 'placeId': 'p1', 'kind': 'ENTER', 'at': 1764400000000},
        {'id': 'e2', 'placeId': 'p1', 'kind': 'DELETE_ALL', 'at': 1764400000000}, // malformed: ignored
      ];
      expect(await g.drain(), 1);
      final posted = server.requests.where((r) => r.url.path.endsWith('/places/events')).single;
      expect(jsonDecode(posted.body), containsPair('id', 'e1'));
    });

    test('turning features off wipes local + native data', () async {
      final server = FakeServer();
      final native = FakeNative();
      final store = FakeStore();
      server.routes['GET /integrations'] = (_) => {'settings': {}, 'secrets': {}, 'capabilities': {}};
      server.routes['PUT /integrations/MAIL_DIGEST'] = (_) => {};
      server.routes['PUT /integrations/GEOFENCE'] = (_) => {};
      final svc = IntegrationsService(api: IntegrationsApi(server.api()), native: native, local: IntegrationsLocal(store));
      await svc.local.saveMail([MailItem(id: 'a', sender: 'x', subject: 'y', at: DateTime(2026, 11, 29), score: 3)]);
      await svc.setEnabled(IntKind.mailDigest, false);
      expect(store.m.containsKey('int_mail'), isFalse);
      expect(native.wiped, contains('mail'));
      native.fences = [{'id': 'p1'}];
      await svc.setEnabled(IntKind.geofence, false);
      expect(native.fences, isEmpty);
      expect(native.wiped, contains('geofence'));
      expect(native.config['mail'], false);
    });

    test('mail digest: drained candidates scored on device, OTP never stored', () async {
      final server = FakeServer();
      final native = FakeNative();
      final store = FakeStore();
      server.routes['GET /integrations'] = (_) => {
            'settings': {'MAIL_DIGEST': {'enabled': true, 'config': {}}},
            'capabilities': {},
          };
      final svc = IntegrationsService(api: IntegrationsApi(server.api()), native: native, local: IntegrationsLocal(store));
      await svc.load();
      final now = DateTime(2026, 11, 29, 10);
      native.mail = [
        {'key': 'a', 'at': now.millisecondsSinceEpoch, 'title': 'Phòng Đào tạo', 'text': 'Lịch thi học kỳ 1'},
        {'key': 'b', 'at': now.millisecondsSinceEpoch, 'title': 'Phòng Đào tạo', 'text': 'Mã xác thực đăng nhập: 991122'},
        {'key': 'c', 'at': now.millisecondsSinceEpoch, 'title': 'promo@lazada.vn', 'text': 'Voucher giảm giá'},
      ];
      final items = await svc.refreshMail(now);
      expect(items.map((i) => i.subject), ['Lịch thi học kỳ 1']);
      expect(store.m['int_mail'], isNot(contains('991122')));
    });
  });

  group('android manifest', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

    test('every component is exported=false except the system-bound allowlist', () {
      final comp = RegExp(r'<(activity|service|receiver|provider)\b([^>]*)>', multiLine: true);
      const allowed = {
        '.MainActivity',
        '.integrations.LimaNotificationListener',
        '.integrations.VoiceTileService',
        // Phase 2 (D-033): system-launched Health Connect rationale (the Android 14+ one needs START_VIEW_PERMISSION_USAGE)
        // and the Check-in tile (BIND_QUICK_SETTINGS_TILE). Home-screen widget providers are NOT exported (like MoMa's:
        // APPWIDGET_UPDATE comes from the system).
        '.HealthRationaleActivity',
        '.HealthPermissionUsageActivity',
        '.widgets.CheckinTileService',
        // Bơ: the "Bơ nổi" Quick Settings tile (BIND_QUICK_SETTINGS_TILE) and the Bật/Tắt Bơ nổi screen the launcher
        // starts (widget reconfigure + app shortcut); it only shows a confirmation dialog (asserted below).
        '.widgets.BoBubbleTileService',
        '.widgets.BoToggleActivity',
        // Password-vault autofill: bound by the system only (BIND_AUTOFILL_SERVICE).
        '.autofill.LimaAutofillService',
      };
      for (final m in comp.allMatches(manifest)) {
        final attrs = m.group(2)!;
        final name = RegExp(r'android:name="([^"]+)"').firstMatch(attrs)!.group(1)!;
        final exported = RegExp(r'android:exported="(true|false)"').firstMatch(attrs)?.group(1);
        expect(exported, isNotNull, reason: '$name must declare android:exported');
        if (exported == 'true') expect(allowed, contains(name), reason: '$name is exported');
      }
    });

    test('exported services are protected by system bind permissions', () {
      expect(manifest, contains('android:permission="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE"'));
      expect(manifest, contains('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"'));
      expect(manifest, contains('android:permission="android.permission.BIND_AUTOFILL_SERVICE"'));
    });

    String block(String name) {
      final start = manifest.indexOf('android:name="$name"');
      expect(start, greaterThan(0), reason: '$name is declared');
      final open = manifest.lastIndexOf('<', start);
      final tag = RegExp(r'<(\w+)').firstMatch(manifest.substring(open))!.group(1)!;
      final gt = manifest.indexOf('>', start);
      final end = manifest[gt - 1] == '/' ? gt + 1 : manifest.indexOf('</$tag>', start);
      return manifest.substring(open, end);
    }

    test('Bơ: tile bound by the system only, toggle screen only configures widgets, bubble service private', () {
      expect(block('.widgets.BoBubbleTileService'), contains('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"'));
      final toggle = block('.widgets.BoToggleActivity');
      expect(toggle, contains('android.appwidget.action.APPWIDGET_CONFIGURE'));
      expect(RegExp(r'<action ').allMatches(toggle), hasLength(1), reason: 'no other intent actions');
      expect(toggle, contains('android:noHistory="true"'));
      final bubble = block('.widgets.BoBubbleService');
      expect(bubble, contains('android:exported="false"'));
      expect(bubble, contains('android:foregroundServiceType="specialUse"'));
      for (final w in ['NextWidget', 'TodayWidget', 'HabitsWidget', 'QuickLogWidget', 'MoodWidget', 'CheckinWidget', 'BoWidget']) {
        expect(block('.widgets.$w'), contains('android:exported="false"'), reason: w);
      }
    });

    test('Bơ native code: immutable PendingIntents, no logging', () {
      for (final f in ['BoWidget.kt', 'BoBubble.kt', 'LimaWidgets.kt']) {
        final src = File('android/app/src/main/kotlin/vn/lima/app/widgets/$f').readAsStringSync();
        expect(src, isNot(contains('FLAG_MUTABLE')), reason: f);
        expect(src, isNot(contains('Log.')), reason: f);
      }
    });

    test('dropped integrations left no permissions behind', () {
      expect(manifest, isNot(contains('android.permission.NFC')));
      expect(manifest, isNot(contains('BLUETOOTH')));
    });

    test('native PendingIntents are immutable except the documented geofence one', () {
      final dir = Directory('android/app/src/main/kotlin/vn/lima/app/integrations');
      for (final f in dir.listSync().whereType<File>()) {
        final src = f.readAsStringSync();
        if (src.contains('FLAG_MUTABLE')) expect(f.path, endsWith('Geofences.kt'));
        expect(src, isNot(contains('Log.')), reason: 'no logging in ${f.path}');
      }
    });
  });
}
