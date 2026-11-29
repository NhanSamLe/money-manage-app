import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/life_native.dart' show BioInvalidated;
import 'package:lima/features/lock/lock_controller.dart';
import 'package:lima/features/lock/lock_screen.dart';
import 'package:lima/features/lock/lock_services.dart';
import 'package:lima/features/lock/lock_settings_page.dart';
import 'package:lima/features/lock/pin_hasher.dart';
import 'package:material_ui/material_ui.dart';

class MemLockStorage implements LockStorage {
  final data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

class BrokenLockStorage implements LockStorage {
  @override
  Future<String?> read(String key) async => throw StateError('keystore');
  @override
  Future<void> write(String key, String value) async => throw StateError('keystore');
  @override
  Future<void> delete(String key) async => throw StateError('keystore');
}

/// Keystore fake: enrol keeps the secret "inside the hardware"; unlock gives it back only when [result] is true.
class FakeBio implements BiometricAuth {
  FakeBio({this.available = true, this.result = true});
  bool available;
  bool result;
  bool invalidated = false;
  int prompts = 0;
  List<int>? _secret;
  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<String?> enroll(List<int> secret, String title) async {
    prompts++;
    if (!result) return null;
    _secret = List.of(secret);
    return 'wrapped-blob';
  }

  @override
  Future<List<int>?> unlock(String blob, String title) async {
    prompts++;
    if (invalidated) throw BioInvalidated();
    return result && blob == 'wrapped-blob' ? _secret : null;
  }

  @override
  Future<void> remove() async => _secret = null;
}

class FakeFlag implements SecureFlag {
  bool on = false;
  @override
  Future<void> set(bool v) async => on = v;
}

class Clock {
  DateTime now = DateTime(2026, 11, 28, 9);
  DateTime call() => now;
  Duration elapsed = Duration.zero;
  Duration mono() => elapsed;
  void advance(Duration d) {
    now = now.add(d);
    elapsed += d;
  }
}

const fastHasher = PinHasher(iterations: 10, offThread: false);

class SpyHasher extends PinHasher {
  SpyHasher() : super(iterations: 10, offThread: false);
  MemLockStorage? store;
  String? seenAtVerify;
  @override
  Future<bool> verify(String pin, String encoded) {
    seenAtVerify = store?.data[kLockAttemptsKey];
    return super.verify(pin, encoded);
  }
}

Future<MemLockStorage> storeWithPin(String pin, {LockDelay delay = LockDelay.m30}) async {
  final s = MemLockStorage();
  s.data[kLockConfigKey] = LockConfig(pinHash: await fastHasher.hash(pin), delay: delay).encode();
  return s;
}

List<Override> overrides({required LockStorage store, required BiometricAuth bio, required Clock clock, bool signedIn = true, List<String>? signOuts, PinHasher? hasher, FakeFlag? flag}) => [
      lockStorageProvider.overrideWithValue(store),
      biometricProvider.overrideWithValue(bio),
      pinHasherProvider.overrideWithValue(hasher ?? fastHasher),
      lockClockProvider.overrideWithValue(clock.call),
      lockMonoClockProvider.overrideWithValue(clock.mono),
      lockSignedInProvider.overrideWithValue(() => signedIn),
      lockSignOutProvider.overrideWithValue(() async => signOuts?.add('out')),
      secureFlagProvider.overrideWithValue(flag ?? FakeFlag()),
    ];

void main() {
  group('PBKDF2 and PinHasher (same as MoMa)', () {
    String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    test('RFC reference vectors', () {
      expect(hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 1)), '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
      expect(hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), 4096)), 'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a');
    });
    test('only the salted hash is stored; random salt; malformed rejected', () async {
      const h = PinHasher(iterations: 50, offThread: false);
      final enc = await h.hash('482913');
      expect(enc, startsWith(r'pbkdf2-sha256$50$'));
      expect(enc, isNot(contains('482913')));
      expect(await h.verify('482913', enc), isTrue);
      expect(await h.verify('482914', enc), isFalse);
      expect(await h.hash('111111'), isNot(await h.hash('111111')));
      expect(await h.verify('123456', 'plain'), isFalse);
    });
    test('production cost', () => expect(const PinHasher().iterations, greaterThanOrEqualTo(120000)));
  });

  test('AttemptPolicy: 5 free, 10 s at the 5th doubling to 5 min, sign-out at the 15th', () {
    for (var n = 1; n <= 4; n++) {
      expect(AttemptPolicy.cooldownAfter(n), isNull);
    }
    expect(AttemptPolicy.cooldownAfter(5), const Duration(seconds: 10));
    expect(AttemptPolicy.cooldownAfter(6), const Duration(seconds: 20));
    expect(AttemptPolicy.cooldownAfter(10), const Duration(minutes: 5));
    expect(AttemptPolicy.cooldownAfter(14), const Duration(minutes: 5));
    expect(AttemptPolicy.mustRelogin(14), isFalse);
    expect(AttemptPolicy.mustRelogin(15), isTrue);
  });

  group('LockController', () {
    late Clock clock;
    setUp(() => clock = Clock());

    Future<ProviderContainer> make(LockStorage store, {bool signedIn = true, FakeBio? bio, List<String>? signOuts, PinHasher? hasher, FakeFlag? flag}) async {
      final c = ProviderContainer(overrides: overrides(store: store, bio: bio ?? FakeBio(), clock: clock, signedIn: signedIn, signOuts: signOuts, hasher: hasher, flag: flag));
      addTearDown(c.dispose);
      await c.read(lockControllerProvider.notifier).ready;
      return c;
    }

    test('cold start locks only when enabled and signed in; FLAG_SECURE follows the lock', () async {
      final flag = FakeFlag();
      expect((await make(MemLockStorage(), flag: flag)).read(lockControllerProvider).locked, isFalse);
      expect(flag.on, isFalse);
      final store = await storeWithPin('123456');
      expect((await make(store, flag: flag)).read(lockControllerProvider).locked, isTrue);
      expect(flag.on, isTrue);
      expect((await make(store, signedIn: false)).read(lockControllerProvider).locked, isFalse);
    });

    test('wrong PINs: 10 s wait at the 5th, doubling, persisted; right PIN clears', () async {
      final store = await storeWithPin('123456');
      final c = await make(store);
      final ctl = c.read(lockControllerProvider.notifier);
      for (var i = 1; i <= 4; i++) {
        expect((await ctl.unlockWithPin('000000')).remaining, 5 - i);
      }
      final fifth = await ctl.unlockWithPin('000000');
      expect(fifth.waitUntil, clock.now.add(const Duration(seconds: 10)));
      expect((await ctl.unlockWithPin('123456')).ok, isFalse); // refused during the wait
      expect(store.data[kLockAttemptsKey], isNotNull);
      clock.advance(const Duration(seconds: 10));
      expect((await ctl.unlockWithPin('000000')).waitUntil, clock.now.add(const Duration(seconds: 20)));
      clock.advance(const Duration(seconds: 21));
      expect((await ctl.unlockWithPin('123456')).ok, isTrue);
      expect(c.read(lockControllerProvider).locked, isFalse);
      expect(store.data[kLockAttemptsKey], isNull);
    });

    test('moving the phone clock does not end a wait (monotonic clock)', () async {
      final ctl = (await make(await storeWithPin('123456'))).read(lockControllerProvider.notifier);
      for (var i = 0; i < 5; i++) {
        await ctl.unlockWithPin('000000');
      }
      clock.now = clock.now.add(const Duration(days: 1));
      expect((await ctl.unlockWithPin('123456')).waitUntil, isNotNull);
    });

    test('the try is recorded before the check; a restart keeps the full wait', () async {
      final store = await storeWithPin('123456');
      final spy = SpyHasher();
      final ctl = (await make(store, hasher: spy)).read(lockControllerProvider.notifier);
      for (var i = 0; i < 4; i++) {
        await ctl.unlockWithPin('000000');
      }
      spy.store = store;
      await ctl.unlockWithPin('000000');
      final saved = jsonDecode(spy.seenAtVerify!) as Map<String, dynamic>;
      expect(saved['n'], 5);
      expect(saved['wait_ms'], 10000);
      clock.advance(const Duration(seconds: 9));
      final r = await (await make(store)).read(lockControllerProvider.notifier).unlockWithPin('123456');
      expect(r.waitUntil, clock.now.add(const Duration(seconds: 10)));
    });

    test('the 15th wrong PIN signs out and clears the lock', () async {
      final outs = <String>[];
      final store = await storeWithPin('123456');
      final c = await make(store, signOuts: outs);
      final ctl = c.read(lockControllerProvider.notifier);
      PinCheck last = const PinCheck.ok();
      for (var i = 0; i < 15; i++) {
        clock.advance(const Duration(minutes: 6));
        last = await ctl.unlockWithPin('000000');
      }
      expect(last.relogin, isTrue);
      expect(outs, ['out']);
      expect(c.read(lockControllerProvider).enabled, isFalse);
    });

    test('unreadable lock settings sign out (fail closed)', () async {
      final outs = <String>[];
      await make(BrokenLockStorage(), signOuts: outs);
      expect(outs, ['out']);
    });

    test('short app switch never locks; longer than the delay does', () async {
      final c = await make(await storeWithPin('123456'));
      final ctl = c.read(lockControllerProvider.notifier);
      await ctl.unlockWithPin('123456');
      ctl.onLifecycle(AppLifecycleState.paused);
      clock.now = clock.now.add(const Duration(minutes: 29));
      ctl.onLifecycle(AppLifecycleState.resumed);
      expect(c.read(lockControllerProvider).locked, isFalse);
      ctl.onLifecycle(AppLifecycleState.paused);
      clock.now = clock.now.add(const Duration(minutes: 30));
      ctl.onLifecycle(AppLifecycleState.resumed);
      expect(c.read(lockControllerProvider).locked, isTrue);
    });

    test('enable stores only a hash; change, delay, disable', () async {
      final store = MemLockStorage();
      final c = await make(store);
      final ctl = c.read(lockControllerProvider.notifier);
      await ctl.enable('246810');
      expect(store.data[kLockConfigKey], isNot(contains('246810')));
      await ctl.setDelay(LockDelay.h2);
      await ctl.changePin('135790');
      expect((await ctl.checkPin('246810')).ok, isFalse);
      expect((await ctl.checkPin('135790')).ok, isTrue);
      expect(LockConfig.decode(store.data[kLockConfigKey]).delay, LockDelay.h2);
      await ctl.disable();
      expect(c.read(lockControllerProvider).enabled, isFalse);
    });

    test('biometric unwraps a Keystore secret (only its hash is stored); changed biometrics turn it off', () async {
      final store = await storeWithPin('123456');
      final bio = FakeBio();
      final c = await make(store, bio: bio);
      final ctl = c.read(lockControllerProvider.notifier);
      expect(await ctl.enableBiometric(), isTrue);
      final cfg = LockConfig.decode(store.data[kLockConfigKey]);
      expect(cfg.biometric, isTrue);
      expect(store.data[kLockBioBlobKey], 'wrapped-blob');
      expect(await ctl.unlockWithBiometric(), BioResult.ok);
      bio.result = false;
      expect(await ctl.unlockWithBiometric(), BioResult.cancelled);
      bio.invalidated = true;
      expect(await ctl.unlockWithBiometric(), BioResult.invalidated);
      expect(c.read(lockControllerProvider).config.biometric, isFalse);
      expect(store.data[kLockBioBlobKey], isNull);
    });

    test('a tampered blob never unlocks', () async {
      final store = await storeWithPin('123456');
      final c = await make(store, bio: FakeBio());
      final ctl = c.read(lockControllerProvider.notifier);
      await ctl.enableBiometric();
      store.data[kLockBioBlobKey] = 'other-blob';
      expect(await ctl.unlockWithBiometric(), BioResult.cancelled);
      expect(c.read(lockControllerProvider).locked, isTrue);
    });

    test('Quên mã PIN clears the lock and signs out', () async {
      final outs = <String>[];
      final store = await storeWithPin('123456');
      final c = await make(store, signOuts: outs);
      await c.read(lockControllerProvider.notifier).forgotPin();
      expect(outs, ['out']);
      expect(LockConfig.decode(store.data[kLockConfigKey]).enabled, isFalse);
      expect(c.read(lockControllerProvider).locked, isFalse);
    });
  });

  group('UI', () {
    void tall(WidgetTester t) {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
    }

    Future<void> enter(WidgetTester t, String pin) async {
      for (final d in pin.split('')) {
        await t.tap(find.byKey(ValueKey('pin-key-$d')));
        await t.pump();
      }
      await t.pumpAndSettle();
    }

    Widget gated({required LockStorage store, required FakeBio bio, required Clock clock, String initial = '/home'}) {
      final router = GoRouter(initialLocation: initial, routes: [
        GoRoute(path: '/splash', builder: (_, _) => const Text('splash')),
        GoRoute(path: '/home', builder: (_, _) => const Scaffold(body: Text('lich hom nay'))),
      ]);
      addTearDown(router.dispose);
      return ProviderScope(
        overrides: overrides(store: store, bio: bio, clock: clock),
        child: MaterialApp.router(theme: buildLimaTheme(), routerConfig: router, builder: (_, child) => LockGate(router: router, child: child!)),
      );
    }

    testWidgets('PIN setup: mismatch restarts, match returns the PIN', (t) async {
      tall(t);
      String? result;
      await t.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: buildLimaTheme(),
          home: Builder(builder: (context) => Scaffold(body: TextButton(onPressed: () async => result = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const PinSetupPage())), child: const Text('open')))),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('Nhập mã PIN gồm 6 số'), findsOneWidget);
      await enter(t, '123456');
      expect(find.text('Nhập lại mã PIN'), findsOneWidget);
      await enter(t, '123450');
      expect(find.text('Mã PIN không khớp. Nhập lại từ đầu.'), findsOneWidget);
      await enter(t, '12345');
      await t.tap(find.byKey(const ValueKey('pin-key-del')));
      await t.pump();
      await enter(t, '56');
      await enter(t, '123456');
      expect(result, '123456');
    });

    testWidgets('lock overlay hides LiMa until the right PIN', (t) async {
      tall(t);
      await t.pumpWidget(gated(store: await storeWithPin('123456'), bio: FakeBio(), clock: Clock()));
      await t.pumpAndSettle();
      expect(find.text('Nhập mã PIN để mở LiMa'), findsOneWidget);
      expect(find.byKey(const ValueKey('pin-key-bio')), findsNothing);
      await enter(t, '111111');
      expect(find.text('Mã PIN không đúng. Còn 4 lần thử.'), findsOneWidget);
      await enter(t, '123456');
      expect(find.text('Nhập mã PIN để mở LiMa'), findsNothing);
      expect(find.text('lich hom nay'), findsOneWidget);
    });

    testWidgets('countdown after 5 wrong PINs; keypad disabled meanwhile', (t) async {
      tall(t);
      final clock = Clock();
      await t.pumpWidget(gated(store: await storeWithPin('123456'), bio: FakeBio(), clock: clock));
      await t.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        await enter(t, '999999');
      }
      expect(find.text('Thử lại sau 10 giây'), findsOneWidget);
      await enter(t, '123456');
      expect(find.text('Nhập mã PIN để mở LiMa'), findsOneWidget);
      clock.advance(const Duration(seconds: 10));
      await t.pump(const Duration(seconds: 1));
      expect(find.textContaining('Thử lại sau'), findsNothing);
      await enter(t, '123456');
      expect(find.text('Nhập mã PIN để mở LiMa'), findsNothing);
    });

    testWidgets('fingerprint prompts once by itself and unlocks', (t) async {
      tall(t);
      final store = await storeWithPin('123456');
      final bio = FakeBio();
      final c = ProviderContainer(overrides: overrides(store: store, bio: bio, clock: Clock()));
      await c.read(lockControllerProvider.notifier).ready;
      await c.read(lockControllerProvider.notifier).enableBiometric();
      c.dispose();
      bio.prompts = 0;
      await t.pumpWidget(gated(store: store, bio: bio, clock: Clock()));
      await t.pumpAndSettle();
      expect(bio.prompts, 1);
      expect(find.text('lich hom nay'), findsOneWidget);
      expect(find.text('Nhập mã PIN để mở LiMa'), findsNothing);
    });

    testWidgets('no lock over the splash; none when disabled', (t) async {
      tall(t);
      await t.pumpWidget(gated(store: await storeWithPin('123456'), bio: FakeBio(), clock: Clock(), initial: '/splash'));
      await t.pumpAndSettle();
      expect(find.text('splash'), findsOneWidget);
      expect(find.text('Nhập mã PIN để mở LiMa'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(gated(store: MemLockStorage(), bio: FakeBio(), clock: Clock()));
      await t.pumpAndSettle();
      expect(find.text('lich hom nay'), findsOneWidget);
    });

    testWidgets('ensureUnlocked (quick log) asks for the PIN when the lock is on', (t) async {
      tall(t);
      bool? result;
      await t.pumpWidget(ProviderScope(
        overrides: overrides(store: await storeWithPin('123456'), bio: FakeBio(), clock: Clock()),
        child: MaterialApp(
          theme: buildLimaTheme(),
          home: Builder(builder: (context) => Scaffold(body: TextButton(onPressed: () async => result = await ensureUnlocked(context), child: const Text('quick')))),
        ),
      ));
      await t.tap(find.text('quick'));
      await t.pumpAndSettle();
      expect(find.text('Nhập mã PIN để mở LiMa'), findsOneWidget);
      await enter(t, '123456');
      expect(result, isTrue);
    });
  });
}
