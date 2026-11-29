import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/life_native.dart';
import 'package:lima/core/models.dart';
import 'package:lima/features/home_widgets/widget_sync.dart';
import 'package:lima/features/insights/insights_logic.dart';
import 'package:lima/features/insights/insights_service.dart';
import 'package:lima/features/journal/journal_crypto.dart';
import 'package:lima/features/journal/journal_page.dart' show decisionDue;
import 'package:lima/features/mindset/mindset_pages.dart';
import 'package:lima/features/today/integration_cards.dart';
import 'package:lima/features/vault/vault.dart';
import 'package:lima/integrations/integrations_api.dart';
import 'package:lima/integrations/lunar.dart';
import 'package:lima/main.dart' show BgQueues, launchTarget, runBackgroundSync;

import 'support.dart';

/// Configurable fake of the Android bridge (records every call).
class FakeLifeNative extends Fake implements LifeNative {
  final calls = <String>[];
  bool usage = true;
  bool bioAvailable = true;
  bool bioInvalidated = false;
  String health = 'ok';
  Set<String> granted = {'steps', 'sleep'};
  Map<String, Object?> healthData = const {};
  ({List<({String pkg, int start, int end})> sessions, List<int> unlocks})? usageData;
  List<Map<String, Object?>> actions = [];
  Map<String, Object?>? pushed;
  String? listenResult;
  bool mic = false;
  final _bio = <String, List<int>>{};

  @override
  Future<String?> listen({String prompt = 'Nói với LiMa'}) async {
    calls.add('listen');
    return listenResult;
  }

  @override
  Future<bool> copySensitive(String text, {Duration clearAfter = const Duration(seconds: 30)}) async {
    calls.add('copy:${clearAfter.inSeconds}');
    return true;
  }

  @override
  Future<bool> clearClipboard() async {
    calls.add('clear');
    return true;
  }

  @override
  Future<bool> biometricAvailable() async => bioAvailable;
  @override
  Future<String?> bioEnroll(String name, List<int> secret, {String title = ''}) async {
    _bio[name] = List.of(secret);
    return base64Encode(utf8.encode('wrapped-$name'));
  }

  @override
  Future<List<int>?> bioUnlock(String name, String blob, {String title = ''}) async {
    if (bioInvalidated) throw BioInvalidated();
    return _bio[name];
  }

  @override
  Future<void> bioRemove(String name) async => _bio.remove(name);
  @override
  Future<bool> usageAccess() async => usage;
  @override
  Future<({List<({String pkg, int start, int end})> sessions, List<int> unlocks})?> usageRead(DateTime from, DateTime to) async => usageData;
  @override
  Future<String> healthStatus() async => health;
  @override
  Future<Set<String>> healthGranted() async => granted;
  @override
  Future<Map<String, Object?>?> healthRead(DateTime from, DateTime to) async => healthData;
  @override
  Future<void> widgetsUpdate(Map<String, Object?> payload) async => pushed = payload;
  @override
  Future<List<Map<String, Object?>>> widgetsDrainActions() async {
    final a = actions;
    actions = [];
    return a;
  }

  @override
  Future<void> syncLater() async => calls.add('syncLater');
  @override
  Future<bool> launchMic() async => mic;
  @override
  Future<void> finishActivity() async => calls.add('finish');
}

// Fast KDF for behaviour tests; the production parameters are asserted separately.
VaultCrypto fastVault() => VaultCrypto(argonMemoryKiB: 1024, argonIterations: 1);

Map<String, Object?> body(dynamic r) => (jsonDecode(r.body as String) as Map).cast<String, Object?>();

DateTime at(int h, [int m = 0, int d = 30]) => DateTime(2026, 11, d, h, m);

void main() {
  group('vault crypto (zero-knowledge)', () {
    test('production KDF: Argon2id 64 MiB, 3 passes, AES-256-GCM; separate domain from the journal', () {
      final c = VaultCrypto();
      expect(c.argonMemoryKiB, 65536);
      expect(c.argonIterations, 3);
      expect(c.verifierText, isNot(JournalCrypto().verifierText));
      expect(c.recoveryInfo, isNot(JournalCrypto().recoveryInfo));
    });

    late FakeServer server;
    late VaultRepository repo;
    final sent = <String>[];
    var key = <String, Object?>{};
    final items = <String, Map<String, Object?>>{};
    setUp(() {
      server = FakeServer();
      sent.clear();
      items.clear();
      key = {};
      server.routes['GET /life/vault/key'] = (_) => key.isEmpty ? null : key;
      server.routes['PUT /life/vault/key'] = (r) {
        sent.add(r.body);
        key = {...body(r), 'version': ((key['version'] as int?) ?? 0) + 1};
        return key;
      };
      server.routes['GET /life/vault/items'] = (_) => items.values.toList();
      server.routes['PUT /life/vault/items'] = (r) {
        sent.add(r.body);
        final b = body(r);
        items['${b['id']}'] = {'id': b['id'], 'ciphertext': b['ciphertext'], 'deleted': false, 'version': 1};
        return {'id': b['id'], 'version': 1};
      };
      repo = VaultRepository(server.api(), crypto: fastVault());
    });

    test('right master opens, wrong master fails, recovery key opens, wrong recovery fails', () async {
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      await repo.save(s.key, VaultItem(id: LimaApi.newId(), title: 'Ngân hàng ABC', username: 'sam', password: 'Pa55-word-xyz'));
      final fresh = VaultRepository(server.api(), crypto: fastVault());
      expect(await fresh.exists(), isTrue);
      final k = await fresh.unlock('Ngựa-vằn-tím-2026!');
      expect((await fresh.items(k)).single.password, 'Pa55-word-xyz');
      await expectLater(fresh.unlock('ngựa-vằn-tím-2026!'), throwsA(isA<VaultLockedException>()));
      await expectLater(fresh.unlock(''), throwsA(isA<VaultLockedException>()));
      expect((await fresh.items(await fresh.recover(s.recoveryKey.toLowerCase()))).single.title, 'Ngân hàng ABC');
      await expectLater(fresh.recover('AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH'), throwsA(isA<VaultLockedException>()));
    });

    test('only ciphertext reaches the server: no master, no title, no username, no password', () async {
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      await repo.save(s.key, VaultItem(id: LimaApi.newId(), title: 'Ngân hàng ABC', username: 'sam@mail.vn', password: 'Pa55-word-xyz', note: 'mã PIN 2468'));
      final all = sent.join('\n');
      for (final secret in ['Ngựa-vằn-tím-2026!', 'Ngân hàng ABC', 'sam@mail.vn', 'Pa55-word-xyz', '2468', s.recoveryKey]) {
        expect(all, isNot(contains(secret)));
      }
      final item = jsonDecode(sent.last) as Map;
      expect(item.keys.toSet(), {'id', 'ciphertext'});
      expect(RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch('${item['ciphertext']}'), isTrue);
      final env = jsonDecode(sent.first) as Map;
      expect(env.keys.toSet(), {'kdf', 'kdf_params', 'salt', 'wrapped_key', 'wrapped_key_recovery', 'recovery_salt', 'verifier', 'alg'});
    });

    test('tampered or foreign ciphertext is never shown half-decrypted', () async {
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      await repo.save(s.key, VaultItem(id: 'a', title: 'Thật', password: 'x'));
      final ct = base64Decode('${items['a']!['ciphertext']}');
      ct[ct.length - 1] ^= 1;
      items['a']!['ciphertext'] = base64Encode(ct);
      final other = await fastVault().setup('khác-hẳn-luôn-2026');
      items['b'] = {'id': 'b', 'ciphertext': await fastVault().sealString(other.dataKey, '{"title":"Lạ"}'), 'version': 1};
      items['c'] = {'id': 'c', 'ciphertext': null, 'deleted': true, 'version': 2};
      expect(await repo.items(s.key), isEmpty);
    });

    test('master change: new opens, old fails, version guard sent, items not re-encrypted', () async {
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      await repo.save(s.key, VaultItem(id: 'a', title: 'Email', password: 'p'));
      final ctBefore = items['a']!['ciphertext'];
      await repo.changeMaster(s.key, 'Mật-khẩu-mới-rất-dài-9');
      expect(jsonDecode(sent.last)['expected_version'], 1);
      final fresh = VaultRepository(server.api(), crypto: fastVault());
      await fresh.exists();
      await expectLater(fresh.unlock('Ngựa-vằn-tím-2026!'), throwsA(isA<VaultLockedException>()));
      expect((await fresh.items(await fresh.unlock('Mật-khẩu-mới-rất-dài-9'))).single.title, 'Email');
      expect(items['a']!['ciphertext'], ctBefore);
    });

    test('encrypted export: round trip with its own password, wrong password fails, no plaintext inside', () async {
      final s = await repo.setup('Ngựa-vằn-tím-2026!');
      final text = await repo.exportEncrypted([VaultItem(id: 'a', title: 'Email', username: 'u', password: 'Bí-mật-1')], 'xuat-tep-2026');
      expect(text, isNot(contains('Bí-mật-1')));
      expect(text, isNot(contains('Email')));
      expect((await repo.importEncrypted(text, 'xuat-tep-2026')).single['password'], 'Bí-mật-1');
      await expectLater(repo.importEncrypted(text, 'sai-mat-khau'), throwsA(isA<VaultLockedException>()));
      expect(s.key, isNotNull);
    });
  });

  group('vault session', () {
    test('auto-lock: 30 s in the background, 5 min idle; a tap resets idle', () {
      var now = DateTime(2026, 11, 30, 9);
      final t = VaultLockTimer(clock: () => now);
      now = now.add(const Duration(minutes: 4));
      expect(t.shouldLock(), isFalse);
      t.touch();
      t.paused();
      now = now.add(const Duration(seconds: 29));
      expect(t.shouldLock(), isFalse);
      now = now.add(const Duration(seconds: 1));
      expect(t.shouldLock(), isTrue);
      t.resumed();
      t.touch();
      now = now.add(const Duration(minutes: 4, seconds: 59));
      expect(t.shouldLock(), isFalse);
      now = now.add(const Duration(seconds: 1));
      expect(t.shouldLock(), isTrue);
    });

    test('clipboard: sensitive copy, cleared after 30 s (Dart fallback too), cleared at once on lock', () {
      fakeAsync((fa) {
        final n = FakeLifeNative();
        final c = SecureClipboard(n);
        c.copy('Pa55');
        fa.flushMicrotasks();
        expect(n.calls, ['copy:30']);
        fa.elapse(const Duration(seconds: 29));
        expect(n.calls, ['copy:30']);
        fa.elapse(const Duration(seconds: 1));
        expect(n.calls, ['copy:30', 'clear']);
        c.copy('again');
        fa.flushMicrotasks();
        c.clearNow();
        fa.flushMicrotasks();
        expect(c.pending, isFalse);
        fa.elapse(const Duration(minutes: 1));
        expect(n.calls.where((x) => x == 'clear'), hasLength(2));
      });
    });

    test('generator: length, every class, no look-alikes, unique', () {
      final g = PasswordGenerator();
      final all = {for (var i = 0; i < 200; i++) g.generate()};
      expect(all, hasLength(200));
      for (final p in all) {
        expect(p, hasLength(20));
        expect(p, matches(RegExp(r'[a-z]')));
        expect(p, matches(RegExp(r'[A-Z]')));
        expect(p, matches(RegExp(r'[2-9]')));
        expect(p, matches(RegExp(r'[!@#$%^&*\-_=+?]')));
        expect(p, isNot(matches(RegExp(r'[lIO01]'))));
        expect(PasswordStrength.of(p).score, 4);
      }
      expect(g.generate(length: 4), hasLength(8));
    });

    test('strength meter: common, sequences, years and repeats are weak', () {
      expect(PasswordStrength.of('').label, 'Rất yếu');
      expect(PasswordStrength.of('123456').score, 0);
      expect(PasswordStrength.of('matkhau2024').score, 0);
      expect(PasswordStrength.of('abcd1234').score, lessThanOrEqualTo(1));
      expect(PasswordStrength.of('Ngựa-vằn-tím-2026!').score, greaterThanOrEqualTo(3));
    });

    test('biometric unlock: enable stores only a wrapped blob; biometrics changed → blob deleted, password needed', () async {
      final n = FakeLifeNative();
      final store = FakeStore();
      final bio = BiometricUnlock(n, store, 'vault');
      final s = await fastVault().setup('Ngựa-vằn-tím-2026!');
      expect(await bio.enable(s.dataKey), isTrue);
      expect(store.m['bio_vault'], isNot(contains(base64Encode(await s.dataKey.extractBytes()))));
      final r = await bio.unlock();
      expect(await fastVault().unlockWithKeyBytes(r.bytes!, s.envelope), isA<SecretKey>());
      await expectLater(fastVault().unlockWithKeyBytes(List.filled(32, 7), s.envelope), throwsA(isA<JournalLockedException>()));
      n.bioInvalidated = true;
      final r2 = await bio.unlock();
      expect(r2.invalidated, isTrue);
      expect(r2.bytes, isNull);
      expect(await bio.enabled(), isFalse);
      n.bioAvailable = false;
      expect(await bio.enable(s.dataKey), isFalse);
    });
  });

  group('phone usage (on-device aggregation)', () {
    final day = DateTime(2026, 11, 29);
    final sessions = [
      (pkg: 'com.zhiliaoapp.musically', start: at(23, 10, 29).millisecondsSinceEpoch, end: at(0, 40, 30).millisecondsSinceEpoch), // crosses midnight
      (pkg: 'com.zhiliaoapp.musically', start: at(0, 30, 29).millisecondsSinceEpoch, end: at(1, 0, 29).millisecondsSinceEpoch),
      (pkg: 'com.zing.zalo', start: at(8, 0, 29).millisecondsSinceEpoch, end: at(8, 20, 29).millisecondsSinceEpoch),
      (pkg: 'com.secret.bank.app', start: at(9, 0, 29).millisecondsSinceEpoch, end: at(9, 10, 29).millisecondsSinceEpoch),
    ];
    final unlocks = [at(7, 0, 29).millisecondsSinceEpoch, at(12, 0, 29).millisecondsSinceEpoch, at(7, 0, 30).millisecondsSinceEpoch];

    test('daily aggregate: categories, known apps only, peak hour, late night, unlocks, first and last use', () {
      final d = aggregateUsageDay(day, sessions, unlocks);
      expect(d['day'], '2026-11-29');
      expect(d['minutes'], {'video': 80, 'chat': 20, 'other': 10});
      expect(d['top_apps'], [
        {'label': 'TikTok', 'category': 'video', 'minutes': 80, 'peak_hour': 23},
        {'label': 'Zalo', 'category': 'chat', 'minutes': 20, 'peak_hour': 8},
      ]);
      expect(d['late_night_min'], 80);
      expect(d['unlocks'], 2);
      expect(d['first_use'], '00:30');
      expect(d['last_use'], '00:00');
      expect(jsonEncode(d), isNot(contains('com.')));
      expect(d.keys.toSet(), {'day', 'minutes', 'top_apps', 'total_min', 'unlocks', 'late_night_min', 'first_use', 'last_use'});
    });

    test('weekly insight lines and the sleep tip', () {
      final lines = usageInsightLines({'days': 7, 'top_app': {'label': 'TikTok', 'minutes': 560, 'peak_hour': 23}, 'avg_min_per_day': 190, 'late_nights': 4, 'avg_unlocks': 85});
      expect(lines, ['TikTok 9 giờ 20 phút/tuần, nhiều nhất 23:00 - 00:00', 'Trung bình 3 giờ 10 phút/ngày', 'Dùng điện thoại sau 23:00: 4 đêm', 'Mở khóa trung bình 85 lần/ngày']);
      expect(usageSleepTip({'late_nights': 4}), contains('23:00'));
      expect(usageSleepTip({'late_nights': 2}), isNull);
      expect(usageInsightLines({'days': 0}), isEmpty);
    });

    test('sync: off → nothing; on → PUT aggregates; off again → DELETE history', () async {
      final server = FakeServer();
      Map<String, Object?>? put;
      var deleted = false;
      server.routes['PUT /life/usage'] = (r) => put = body(r);
      server.routes['DELETE /life/usage'] = (_) {
        deleted = true;
        return {'deleted': 3};
      };
      final n = FakeLifeNative()..usageData = (sessions: sessions, unlocks: unlocks);
      final svc = UsageSync(server.api(), n);
      expect(await svc.sync(now: at(10, 0, 30)), 0);
      await svc.enable();
      n.usage = false;
      expect(await svc.sync(now: at(10, 0, 30)), 0);
      n.usage = true;
      expect(await svc.sync(now: at(10, 0, 30)), 2);
      expect((put!['days'] as List).map((d) => (d as Map)['day']), ['2026-11-29', '2026-11-30']);
      await svc.disable();
      expect(deleted, isTrue);
      expect(await svc.enabled(), isFalse);
    });
  });

  group('Health Connect mapping', () {
    final raw = {
      'steps': 6500,
      'sleep': [
        {'start': at(22, 45, 29).millisecondsSinceEpoch, 'end': at(5, 55).millisecondsSinceEpoch},
        {'start': at(13, 0).millisecondsSinceEpoch, 'end': at(13, 20).millisecondsSinceEpoch}, // nap ends after 14:00? no: 13:20 → counted
      ],
      'exercise': [
        {'start': at(6, 0).millisecondsSinceEpoch, 'end': at(6, 40).millisecondsSinceEpoch, 'type': 56},
        {'start': at(18, 0, 29).millisecondsSinceEpoch, 'end': at(18, 30, 29).millisecondsSinceEpoch, 'type': 79}, // yesterday
      ],
    };

    test('day totals, main sleep, exercise blocks with Vietnamese names', () {
      final b = healthBody(DateTime(2026, 11, 30), raw);
      expect(b['day'], '2026-11-30');
      expect(b['steps'], 6500);
      expect(b['sleep_min'], 450);
      expect(DateTime.parse('${b['sleep_start']}').toLocal(), at(22, 45, 29));
      expect(b['exercise_min'], 40);
      final sessions = (b['sessions'] as List).cast<Map>();
      expect(sessions.map((s) => '${s['type']} ${s['title']}'), ['SLEEP Ngủ', 'EXERCISE Chạy bộ']);
    });

    test('sync posts yesterday and today and returns habits completed today', () async {
      final server = FakeServer();
      final posted = <String>[];
      server.routes['POST /life/health'] = (r) {
        posted.add('${body(r)['day']}');
        return {'habits_done': [{'habit_id': 'h1', 'set': 1, 'why': 'steps'}]};
      };
      final n = FakeLifeNative()..healthData = raw;
      final svc = HealthSync(server.api(), n);
      expect(await svc.sync(now: at(10)), isEmpty); // off
      await svc.setEnabled(true);
      n.granted = {};
      expect(await svc.sync(now: at(10)), isEmpty); // nothing granted
      n.granted = {'steps'};
      expect((await svc.sync(now: at(10))).single['habit_id'], 'h1');
      expect(posted, ['2026-11-29', '2026-11-30']);
      n.health = 'unavailable';
      expect(await svc.sync(now: at(10)), isEmpty);
    });
  });

  group('energy model', () {
    test('no personal data: typical rhythm, low confidence, peaks in the morning and late afternoon', () {
      final c = energyModel(const {});
      expect(c.hours, hasLength(24));
      expect(c.confidence, 'Thấp');
      expect(c.hours[10], greaterThan(c.hours[14]));
      expect(c.hours[3], lessThan(c.hours[10]));
      expect(c.peaks.first, inInclusiveRange(9, 11));
      expect(c.inputs.single, contains('nhịp sinh học phổ biến'));
    });

    test('short sleep, low mood and late-night phone use lower the curve; good hours raise it', () {
      final base = energyModel(const {});
      final tired = energyModel({
        'health': [{'sleep_min': 300, 'sleep_start': at(1, 0).toUtc().toIso8601String(), 'sleep_end': at(6, 0).toUtc().toIso8601String()}],
        'moods': [{'mood': 2}, {'mood': 2}],
        'usage': [{'late_night_min': 90}],
      });
      expect(tired.hours[9], lessThan(base.hours[9]));
      expect(tired.inputs.join('\n'), contains('5 giờ'));
      final focused = energyModel({
        'by_hour': [for (var i = 0; i < 1; i++) {'hour': 15, 'done': 12, 'skipped': 0}, {'hour': 9, 'done': 0, 'skipped': 10}],
      });
      expect(focused.hours[15], greaterThan(base.hours[15]));
      expect(focused.hours[9], lessThan(base.hours[9]));
      expect(focused.confidence, 'Vừa');
    });

    test('late chronotype shifts the peak later', () {
      final late = energyModel({
        'health': [for (var d = 26; d < 30; d++) {'sleep_min': 480, 'sleep_start': at(2, 0, d).toUtc().toIso8601String(), 'sleep_end': at(10, 0, d).toUtc().toIso8601String()}],
      });
      expect(late.peaks.first, greaterThan(energyModel(const {}).peaks.first));
    });
  });

  group('wellbeing safety', () {
    test('severe and concerning text is recognised on the device (folded Vietnamese); support copy has the hotlines', () {
      expect(distressLevel('Dạo này mình KHÔNG MUỐN SỐNG nữa'), Distress.severe);
      expect(distressLevel('Tôi thấy tuyệt vọng quá'), Distress.concern);
      expect(distressLevel('Hôm nay đi chạy bộ vui'), Distress.none);
      expect(supportEmergency, 'Cấp cứu: 115 (24/7)');
      expect(supportHotline, 'Đường dây Ngày Mai: 096 306 1414');
      expect(supportHotlineHours, 'Thứ Tư - Chủ nhật, 13:00 - 20:30');
      expect(supportHotlineTel, '0963061414');
      for (final t in [supportSevere, supportConcern, supportEmergency, supportHotline, supportHotlineHours]) {
        expect(t, isNot(contains('·')));
      }
      expect(notMedical, contains('không thay thế'));
    });
  });

  group('home-screen widgets', () {
    LifeEvent ev(String id, String title, String kind, DateTime s, DateTime e, {String status = 'PLANNED'}) =>
        LifeEvent.fromJson({'id': id, 'title': title, 'kind': kind, 'start_at': s.toUtc().toIso8601String(), 'end_at': e.toUtc().toIso8601String(), 'status': status, 'source': 'MANUAL', 'version': 1});
    DayView dayOf() => DayView.fromJson({
          'day': '2026-11-30',
          'events': [
            ev('00000000-0000-4000-8000-000000000001', 'Ăn sáng', 'MEAL', at(7), at(7, 30), status: 'DONE').toJsonForTest(),
            ev('00000000-0000-4000-8000-000000000002', 'Họp dự án', 'WORK', at(9), at(10, 30)).toJsonForTest(),
            ev('00000000-0000-4000-8000-000000000003', 'Học tiếng Anh', 'STUDY', at(19), at(20)).toJsonForTest(),
            ev('00000000-0000-4000-8000-000000000004', 'Ngủ', 'SLEEP', at(23), at(23, 59)).toJsonForTest(),
          ],
          'habits': [
            {'id': '00000000-0000-4000-8000-0000000000a1', 'name': 'Uống nước', 'kind': 'OTHER', 'target': 8, 'period': 'DAY', 'today': 3, 'streak': 1},
            {'id': '00000000-0000-4000-8000-0000000000a2', 'name': 'Chạy bộ', 'kind': 'SPORT', 'target': 3, 'period': 'WEEK', 'today': 0, 'streak': 0},
          ],
          'tasks': [], 'conflicts': [], 'free': [], 'reminders': [],
        });

    test('payload: next block, progress, upcoming lines, day habits; serializable and small', () {
      final p = buildWidgetPayload(dayOf(), moodToday: 4, private: false, now: at(8, 50));
      expect(p['next'], containsPair('title', 'Họp dự án'));
      expect((p['next'] as Map)['range'], '09:00 - 10:30');
      expect(p['today'], {'done': 1, 'total': 3, 'blocks': [{'time': '09:00', 'title': 'Họp dự án'}, {'time': '19:00', 'title': 'Học tiếng Anh'}]});
      expect(p['habits'], [{'id': '00000000-0000-4000-8000-0000000000a1', 'name': 'Uống nước', 'today': 3, 'target': 8}]);
      expect(p['mood_today'], 4);
      final s = jsonEncode(p);
      expect(jsonDecode(s), p);
      expect(s.length, lessThan(16000));
    });

    test('privacy toggle masks every title and habit name before anything reaches the native side', () {
      final s = jsonEncode(buildWidgetPayload(dayOf(), private: true, now: at(8, 50)));
      for (final secret in ['Họp dự án', 'Học tiếng Anh', 'Uống nước']) {
        expect(s, isNot(contains(secret)));
      }
      expect(s, contains('Khối thời gian'));
      expect(s, contains('Thói quen 1'));
      expect(s, contains('09:00'));
    });

    test('actions: done, snooze, habit once per id, mood idempotent id; bad refs dropped; offline kept', () async {
      final server = FakeServer();
      final posts = <String>[];
      for (final k in ['POST /life/events', 'POST /life/habits/00000000-0000-4000-8000-0000000000a1/check', 'POST /life/mood']) {
        server.routes[k] = (r) {
          posts.add('$k ${r.body}');
          return {};
        };
      }
      final api = server.api();
      final t = at(9).millisecondsSinceEpoch;
      final done = <String>{};
      expect(await applyWidgetAction(api, {'id': 'x1', 'type': 'event_done', 'ref': '00000000-0000-4000-8000-000000000002', 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x2', 'type': 'event_snooze', 'ref': '00000000-0000-4000-8000-000000000002', 'value': 15, 'start': at(9).toUtc().toIso8601String(), 'end': at(10, 30).toUtc().toIso8601String(), 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x3', 'type': 'habit_check', 'ref': '00000000-0000-4000-8000-0000000000a1', 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x3', 'type': 'habit_check', 'ref': '00000000-0000-4000-8000-0000000000a1', 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x4', 'type': 'mood', 'value': 5, 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x5', 'type': 'event_done', 'ref': '../../ai/agent', 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x6', 'type': 'mood', 'value': 9, 'at': t}, done: done), isTrue);
      expect(await applyWidgetAction(api, {'id': 'x7', 'type': 'shell', 'ref': 'rm', 'at': t}, done: done), isTrue);
      expect(posts, hasLength(4));
      expect(posts[0], contains('"status":"DONE"'));
      expect(jsonDecode(posts[1].split(' ').skip(2).join(' '))['start_at'], at(9, 15).toUtc().toIso8601String());
      expect(posts[2], contains('"delta":1'));
      expect(posts[3], contains('"id":"x4"'));
      expect(posts[3], contains('"source":"WIDGET"'));
      server.offline = true;
      expect(await applyWidgetAction(api, {'id': 'x8', 'type': 'mood', 'value': 3, 'at': t}), isFalse);
    });

    test('WidgetSync: push masks when private; flush drains and asks for a later sync when something failed', () async {
      final server = FakeServer()..routes['POST /life/mood'] = (_) => {};
      final n = FakeLifeNative();
      final sync = WidgetSync(server.api(), n);
      await sync.setPrivate(true);
      await sync.push(dayOf(), now: at(8, 50));
      expect(n.pushed!['private'], isTrue);
      n.actions = [{'id': 'm1', 'type': 'mood', 'value': 4, 'at': at(9).millisecondsSinceEpoch}];
      expect(await sync.flush(), 1);
      server.offline = true;
      n.actions = [{'id': 'm2', 'type': 'mood', 'value': 4, 'at': at(9).millisecondsSinceEpoch}];
      expect(await sync.flush(), 0);
      expect(n.calls, contains('syncLater'));
    });

    test('background sync posts widget taps and geofence arrivals; offline items go back to their queue', () async {
      final server = FakeServer();
      final hits = <String>[];
      server.routes['POST /life/mood'] = (r) => hits.add('mood ${body(r)['id']}');
      server.routes['POST /integrations/places/events'] = (r) => hits.add('place ${body(r)['id']}');
      final queues = {
        'drainWidgetActions': [{'id': 'w1', 'type': 'mood', 'value': 4, 'at': at(9).millisecondsSinceEpoch}],
        'drainGeofence': [
          {'id': 'g1', 'placeId': 'p1', 'kind': 'ENTER', 'at': at(8).millisecondsSinceEpoch},
          {'id': 'g2', 'placeId': 'p1', 'kind': 'DWELL', 'at': at(8).millisecondsSinceEpoch},
        ],
      };
      final requeued = <String, List<Map<String, Object?>>>{};
      BgQueues q() => BgQueues((m) async => List.of(queues[m] ?? const []), (name, items) async => requeued[name] = items);
      expect(await runBackgroundSync(server.api(), q()), isTrue);
      expect(hits, ['mood w1', 'place g1']);
      server.offline = true;
      expect(await runBackgroundSync(server.api(), q()), isFalse);
      expect(requeued['widgets']!.single['id'], 'w1');
      expect(requeued['geofence']!.single['id'], 'g1');
    });

    test('launch: Check-in tile route, voice tile opens the assistant already listening', () {
      expect(launchTarget(route: '/checkin'), '/checkin');
      expect(launchTarget(route: '/assistant'), '/assistant?listen=1');
      expect(launchTarget(action: 'voice'), '/assistant?listen=1');
      expect(launchTarget(action: 'replies'), '/');
      expect(launchTarget(), isNull);
    });
  });

  group('mindset tools', () {
    test('focus session bodies', () {
      final s = FocusSession(id: 'f1', started: at(9), plannedMin: 25, label: 'Viết báo cáo')..distractions = 2;
      expect(s.remaining(at(9, 10)), const Duration(minutes: 15));
      expect(s.remaining(at(10)), Duration.zero);
      expect(s.endBody(at(9, 27)), containsPair('actual_min', 27));
      expect(s.endBody(at(9, 27)), containsPair('distractions', 2));
      expect(s.startBody().keys.toSet(), {'id', 'label', 'started_at', 'planned_min'});
    });

    test('decision journal: due after the review date until a review points at it', () {
      final d = JournalEntry(text: 'Đổi việc', mood: 3, at: at(9, 0, 1), kind: 'DECISION', extra: {'review_on': '2026-11-15'});
      expect(decisionDue(d, [d], at(9)), isTrue);
      expect(decisionDue(d, [d], DateTime(2026, 11, 10)), isFalse);
      final r = JournalEntry(text: 'Ổn', mood: 4, at: at(10), kind: 'DECISION_REVIEW', extra: {'decision_at': d.at.toIso8601String()});
      expect(decisionDue(d, [d, r], at(11)), isFalse);
    });

    test('mindset entries keep their kind and fields inside the encrypted entry', () async {
      final c = JournalCrypto(argonMemoryKiB: 1024, argonIterations: 1);
      final s = await c.setup('mã-nhật-ký');
      final ct = await c.encryptEntry(s.dataKey, JournalEntry(text: 'Mình kém cỏi', mood: 3, at: at(9), kind: 'REFRAME', extra: {'distortions': ['self_blame'], 'kinder': 'Mình đang học'}));
      expect(ct, isNot(contains('kém')));
      final back = await c.decryptEntry(s.dataKey, ct);
      expect(back.kind, 'REFRAME');
      expect(back.extra['kinder'], 'Mình đang học');
      expect(distortions, contains('self_blame'));
    });
  });

  group('integrations mounted on Hôm nay', () {
    test('rain → reminder 45 min (+ buffer) before the first commute, else the first work block', () {
      final day = DayView.fromJson({
        'day': '2026-11-30',
        'events': [
          {'id': 'c', 'title': 'Đi làm', 'kind': 'COMMUTE', 'start_at': at(7, 30).toUtc().toIso8601String(), 'end_at': at(8).toUtc().toIso8601String(), 'status': 'PLANNED', 'source': 'TEMPLATE', 'version': 1},
          {'id': 'w', 'title': 'Làm việc', 'kind': 'WORK', 'start_at': at(8).toUtc().toIso8601String(), 'end_at': at(12).toUtc().toIso8601String(), 'status': 'PLANNED', 'source': 'TEMPLATE', 'version': 1},
        ],
        'habits': [], 'tasks': [], 'conflicts': [], 'free': [], 'reminders': [],
      });
      const rain = WeatherAdvice(place: 'Nhà', rainMessage: 'Mưa lúc 07:00 - 09:00', commuteBufferMin: 10);
      final r = rainReminder(day, rain, at(5))!;
      expect(r.at, at(6, 35));
      expect(r.body, contains('07:30'));
      expect(rainReminder(day, const WeatherAdvice(place: 'Nhà'), at(5)), isNull);
      expect(rainReminder(day, rain, at(6, 50)), isNull); // warning time already passed: no late alarm
    });

    test('lunar reminders: rằm / mùng 1 at 07:00, Tết and giỗ also the evening before', () {
      final l = lunarReminders(DateTime(2026, 12, 1), personal: const [LunarAnniversary(name: 'Giỗ ông nội', day: 20, month: 11)], days: 40);
      final rem = l.where((r) => r.title.contains('Giỗ ông nội')).toList();
      final anniv = Lunar.toSolar(20, 11, 2026)!;
      expect(rem.map((r) => r.at), [DateTime(anniv.year, anniv.month, anniv.day - 1, 19), DateTime(anniv.year, anniv.month, anniv.day, 7)]);
      expect(l.any((r) => r.title.startsWith('Hôm nay: Rằm') || r.title.startsWith('Hôm nay: Mùng 1')), isTrue);
      expect(l.map((r) => r.id).toSet(), hasLength(l.length));
      expect(l.every((r) => r.id >= 900000), isTrue);
    });

    test('MoMa transfer hook: latest outgoing payment to the contact, formatted; nothing on errors', () async {
      final server = FakeServer();
      Uri? asked;
      server.routes['GET /transactions'] = (r) {
        asked = r.url;
        return [{'id': 't', 'kind': 'EXPENSE', 'amount': '-1020000'}];
      };
      expect(await recentTransferTo(server.api(), 'Minh Anh', now: at(9)), '1.020.000 ₫');
      expect(asked!.queryParameters['q'], 'Minh Anh');
      expect(asked!.queryParameters['kinds'], 'EXPENSE,UNKNOWN_DEBIT');
      expect(await recentTransferTo(server.api(), 'A'), isNull);
      server.offline = true;
      expect(await recentTransferTo(server.api(), 'Minh Anh'), isNull);
    });
  });
}

extension on LifeEvent {
  Map<String, dynamic> toJsonForTest() => {
        'id': id,
        'title': title,
        'kind': kind,
        'start_at': start.toUtc().toIso8601String(),
        'end_at': end?.toUtc().toIso8601String(),
        'status': status,
        'source': source,
        'version': version,
      };
}
