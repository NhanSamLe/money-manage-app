import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_local_notifications/flutter_local_notifications.dart' show NotificationResponse;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/theme/lima_theme.dart';
import 'app/theme/lima_tokens.dart';
import 'core/api.dart';
import 'core/life_native.dart';
import 'core/models.dart';
import 'core/providers.dart';
import 'core/reminders.dart';
import 'features/assistant/assistant_page.dart';
import 'features/auth/auth_pages.dart';
import 'features/auth/auth_service.dart';
import 'features/launch/splash_page.dart';
import 'features/lock/lock_screen.dart';
import 'features/lock/lock_settings_page.dart';
import 'features/notifications/notices.dart';
import 'features/notifications/notifications_page.dart';
import 'features/onboarding/onboarding_page.dart';
import 'features/onboarding/permissions.dart';
import 'features/onboarding/rhythm.dart';
import 'features/settings/about_page.dart';
import 'features/settings/profile_pages.dart';
import 'features/review/review_page.dart';
import 'features/calendar/calendar_page.dart';
import 'features/checkin/checkin_page.dart';
import 'features/habits/habits_pages.dart';
import 'features/home_widgets/bo_chat.dart';
import 'features/home_widgets/bo_settings_page.dart';
import 'features/home_widgets/bo_sync.dart';
import 'features/home_widgets/quick_log_overlay.dart';
import 'features/home_widgets/widget_sync.dart';
import 'features/home_widgets/widgets_page.dart';
import 'features/insights/insights_pages.dart';
import 'features/insights/insights_service.dart';
import 'features/journal/journal_page.dart';
import 'features/journal/journal_session.dart';
import 'features/mindset/mindset_pages.dart';
import 'features/places/places_pages.dart';
import 'features/settings/account_pages.dart';
import 'features/update/update_sheet.dart';
import 'ui/art/art_gallery_page.dart';
import 'features/today/integration_cards.dart';
import 'features/today/today_page.dart';
import 'features/vault/vault_page.dart';
import 'integrations/integrations_api.dart';
import 'integrations/integrations_page.dart';
import 'ui/lima_schedule.dart';

Future<LimaApi> _boot() async {
  await Supabase.initialize(url: LimaConfig.supabaseUrl, publishableKey: LimaConfig.supabaseKey, authOptions: FlutterAuthClientOptions(localStorage: LimaSessionStorage()));
  final cache = await SqliteLimaCache.open();
  final api = LimaApi(LimaStore(), cache: cache);
  LimaReminders.store = NoticeStore(api.store);
  LimaReminders.kv = api.store;
  LimaReminders.onBackgroundAction = reminderActionMain;
  // A device revoked from another phone (MoMa or LiMa) is signed out here; the router then shows the sign-in page.
  LimaApi.onDeviceRevoked = () async {
    try {
      await LimaAccount(api).signOut();
    } catch (_) {}
  };
  return api;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await _boot();
  try {
    ThemeModeNotifier.initial = ThemeModeNotifier.parse(await api.store.read('theme_mode'));
  } catch (_) {}
  api.flush().ignore();
  runApp(ProviderScope(overrides: [limaApiProvider.overrideWithValue(api)], retry: (_, _) => null, child: const LimaApp()));
}

/// "Xong" / "Nhắc lại sau" tapped on a reminder, also while LiMa is closed.
@pragma('vm:entry-point')
Future<void> reminderActionMain(NotificationResponse r) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    LimaApi api;
    try {
      api = await _boot();
    } catch (_) {
      api = LimaApi(LimaStore(), cache: await SqliteLimaCache.open()); // already booted in this isolate
    }
    await LimaReminders.handleAction(api, r.actionId, r.payload, r.id ?? 0);
  } catch (_) {}
}

/// Quick-log overlay opened from the home-screen widget (QuickLogActivity).
@pragma('vm:entry-point')
Future<void> quickLogMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await _boot();
  runApp(ProviderScope(
    overrides: [limaApiProvider.overrideWithValue(api)],
    retry: (_, _) => null,
    child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildLimaTheme(), darkTheme: buildLimaTheme(Brightness.dark), home: const _QuickLogGate()),
  ));
}

/// Background sync (WorkManager → BgSyncWorker, headless): posts widget taps and geofence arrivals queued while LiMa
/// was closed, then the offline outbox. Each item carries its own id, so a retry never doubles anything.
@pragma('vm:entry-point')
Future<void> backgroundSyncMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  var ok = false;
  try {
    final api = await _boot();
    if (Supabase.instance.client.auth.currentSession == null) {
      await BgChannel.done(true); // signed out: nothing to post (queues are kept until sign-in)
      return;
    }
    final bo = BoSync(api);
    ok = await runBackgroundSync(api, BgQueues.channel, places: () => backgroundAutoPlaces(api).process(), onBo: bo.applyReply);
    try {
      await bo.refresh(); // Bơ's widget line (at most every 15 min here; BoRefreshWorker forces every 30 min)
    } catch (_) {}
  } catch (_) {
    ok = false;
  }
  await BgChannel.done(ok);
}

/// Bơ widget / bubble refresh (BoRefreshWorker, headless, every 30 min while a Bơ widget or the bubble exists):
/// GET /companion/now?app=all and push it to the widget. Signed out: nothing (the widget shows its local line).
@pragma('vm:entry-point')
Future<void> companionRefreshMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  var ok = false;
  try {
    final api = await _boot();
    if (Supabase.instance.client.auth.currentSession != null) ok = await BoSync(api).refresh(force: true);
  } catch (_) {}
  await const BoNative().done(ok);
}

/// Bơ's chat without opening LiMa (headless; BoChat.kt runs it while the bubble panel or the widget dialog is open and
/// calls it over "lima/bochat"). Tells native "ready" once the session is restored.
@pragma('vm:entry-point')
Future<void> boChatMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lima/bochat');
  var ok = false;
  try {
    final session = BoChatSession(await _boot(), signedIn: () => Supabase.instance.client.auth.currentSession != null);
    channel.setMethodCallHandler(session.handle);
    ok = true;
  } catch (_) {}
  await channel.invokeMethod<void>('ready', {'ok': ok});
}

/// Queue access for [runBackgroundSync] (a fake in tests).
class BgQueues {
  const BgQueues(this.drain, this.requeue);
  final Future<List<Map<String, Object?>>> Function(String method) drain;
  final Future<void> Function(String queue, List<Map<String, Object?>> items) requeue;
  static const channel = BgQueues(BgChannel.drain, BgChannel.requeue);
}

/// Returns true when everything was posted (or safely queued in the outbox). [places] = automatic place detection
/// (finished visits → check-ins); its failures never fail the sync (it retries on the next pass).
Future<bool> runBackgroundSync(LimaApi api, BgQueues q, {Future<Object?> Function()? places, Future<void> Function(Map r, String domain)? onBo}) async {
  final failedWidgets = <Map<String, Object?>>[];
  final done = <String>{};
  for (final a in await q.drain('drainWidgetActions')) {
    if (!await applyWidgetAction(api, a, done: done, onBo: onBo)) failedWidgets.add(a);
  }
  final failedGeo = <Map<String, Object?>>[];
  final ints = IntegrationsApi(api);
  for (final e in await q.drain('drainGeofence')) {
    final kind = '${e['kind']}', placeId = '${e['placeId']}', id = '${e['id']}';
    if ((kind != 'ENTER' && kind != 'EXIT') || placeId.isEmpty || id.isEmpty) continue;
    try {
      await ints.placeEvent(id: id, placeId: placeId, kind: kind, at: DateTime.fromMillisecondsSinceEpoch((e['at'] as num?)?.toInt() ?? 0));
    } on ApiException catch (x) {
      if (x.offline || x.code == 'RATE_LIMITED') failedGeo.add(e);
    }
  }
  if (failedWidgets.isNotEmpty) await q.requeue('widgets', failedWidgets);
  if (failedGeo.isNotEmpty) await q.requeue('geofence', failedGeo);
  if (places != null) {
    try {
      await places();
    } catch (_) {}
  }
  await api.flush();
  return failedWidgets.isEmpty && failedGeo.isEmpty;
}

/// The quick-log overlay asks for the PIN first when the lock is on and LiMa was not unlocked recently.
class _QuickLogGate extends ConsumerStatefulWidget {
  const _QuickLogGate();
  @override
  ConsumerState<_QuickLogGate> createState() => _QuickLogGateState();
}

class _QuickLogGateState extends ConsumerState<_QuickLogGate> {
  bool _ok = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final ok = await ensureUnlocked(context);
      if (!mounted) return;
      if (ok) {
        setState(() => _ok = true);
      } else {
        await ref.read(lifeNativeProvider).finishActivity();
      }
    });
  }

  @override
  Widget build(BuildContext context) => _ok ? const QuickLogOverlay() : const SizedBox.shrink();
}

bool _signedIn() {
  try {
    return Supabase.instance.client.auth.currentSession != null;
  } catch (_) {
    return true; // tests without Supabase
  }
}

/// Rebuilds the router whenever the Supabase auth state changes (sign-out anywhere → sign-in page).
class _AuthRefresh extends ChangeNotifier {
  _AuthRefresh() {
    try {
      _sub = Supabase.instance.client.auth.onAuthStateChange.listen((_) => notifyListeners());
    } catch (_) {}
  }
  StreamSubscription<AuthState>? _sub;
  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

const _publicRoutes = {'/splash', '/signin', '/register', '/forgot'};

/// Redirect rule (pure, tested): signed out → sign-in for everything but the public pages. Signed-in owners on the
/// auth pages are moved on by those pages themselves (after device registration and the first-run check).
String? authRedirect({required bool signedIn, required String location}) {
  if (!signedIn && !_publicRoutes.contains(location)) return '/signin';
  return null;
}

GoRouter buildRouter() => GoRouter(
      initialLocation: '/splash',
      refreshListenable: _AuthRefresh(),
      redirect: (_, s) => authRedirect(signedIn: _signedIn(), location: s.matchedLocation),
      routes: [
        GoRoute(path: '/splash', builder: (_, _) => const SplashPage()),
        GoRoute(path: '/signin', builder: (_, _) => const SignInPage()),
        GoRoute(path: '/register', builder: (_, _) => const SignUpPage()),
        GoRoute(path: '/forgot', builder: (_, _) => const ForgotPage()),
        GoRoute(path: '/setup', builder: (_, _) => const OnboardingPage()),
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) => LimaShell(shell: shell),
          branches: [
            StatefulShellBranch(routes: [GoRoute(path: '/', builder: (_, _) => const TodayPage())]),
            StatefulShellBranch(routes: [GoRoute(path: '/calendar', builder: (_, _) => const CalendarPage())]),
            StatefulShellBranch(routes: [GoRoute(path: '/habits', builder: (_, _) => const HabitsPage())]),
            StatefulShellBranch(routes: [GoRoute(path: '/review', builder: (_, _) => const ReviewPage())]),
          ],
        ),
        GoRoute(path: '/assistant', builder: (_, s) => AssistantPage(listen: s.uri.queryParameters['listen'] == '1')),
        GoRoute(path: '/tasks', builder: (_, _) => const TasksPage()),
        GoRoute(path: '/journal', builder: (_, _) => const JournalPage()),
        GoRoute(path: '/checkin', builder: (_, _) => const CheckinPage()),
        GoRoute(path: '/places', builder: (_, _) => const VisitedPlacesPage()),
        GoRoute(path: '/integrations/places', builder: (_, _) => const AutoPlacesSettingsPage()),
        GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
        GoRoute(path: '/settings/lock', builder: (_, _) => const LockSettingsPage()),
        GoRoute(path: '/settings/devices', builder: (_, _) => const DevicesPage()),
        GoRoute(path: '/settings/notifications', builder: (_, _) => const NotificationSettingsPage()),
        GoRoute(path: '/settings/rhythm', builder: (_, _) => const RhythmPage()),
        GoRoute(path: '/settings/permissions', builder: (_, _) => const PermissionsPage()),
        GoRoute(path: '/profile', builder: (_, _) => const ProfilePage()),
        GoRoute(path: '/about', builder: (_, _) => const AboutPage()),
        GoRoute(path: '/notifications', builder: (_, _) => const NotificationsPage()),
        GoRoute(path: '/search', builder: (_, _) => const SearchPage()),
        GoRoute(path: '/event/:id', builder: (_, s) => EventPage(event: s.extra as LifeEvent)),
        // Phase 2 (D-033) + integrations mounting
        GoRoute(path: '/vault', builder: (_, _) => const VaultPage()),
        GoRoute(path: '/usage', builder: (_, _) => const UsagePage()),
        GoRoute(path: '/health', builder: (_, _) => const HealthPage()),
        GoRoute(path: '/mindset', builder: (_, _) => const MindsetPage()),
        GoRoute(path: '/mindset/:tool', builder: (_, s) => MindsetToolPage(tool: s.pathParameters['tool'] ?? 'learned')),
        GoRoute(path: '/focus', builder: (_, _) => const FocusPage()),
        GoRoute(path: '/goals', builder: (_, _) => const GoalClarityPage()),
        GoRoute(path: '/integrations', builder: (_, _) => const IntegrationsPage()),
        GoRoute(path: '/widgets', builder: (_, _) => const WidgetsPage()),
        GoRoute(path: '/settings/bo', builder: (_, _) => const BoSettingsPage()),
        GoRoute(path: '/lunar', builder: (_, _) => const LunarDaysPage()),
        // Debug builds only: gallery of every art asset (icons, illustrations, header art, Bơ, skies).
        if (kDebugMode) GoRoute(path: '/dev/art', builder: (_, _) => const ArtGalleryPage()),
      ],
    );

final routerProvider = Provider<GoRouter>((ref) => buildRouter());

/// Where a launch intent should go: the widget / tile route wins, then the integrations action ("voice" opens the
/// assistant already listening).
String? launchTarget({String? route, String? action}) {
  if (route == '/bo') return '/assistant'; // Bơ widget / bubble: the chat, not listening
  if (route != null) return route == '/assistant' ? '/assistant?listen=1' : route;
  if (action == 'voice') return '/assistant?listen=1';
  if (action == 'replies') return '/';
  return null;
}

class LimaApp extends ConsumerStatefulWidget {
  const LimaApp({super.key});
  @override
  ConsumerState<LimaApp> createState() => _LimaAppState();
}

class _LimaAppState extends ConsumerState<LimaApp> with WidgetsBindingObserver {
  DateTime? _pausedAt;
  DateTime? _lastSync;
  StreamSubscription<AuthState>? _auth;
  Timer? _netTick;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumed());
    _netTick = Timer.periodic(const Duration(seconds: 20), (_) => _netCheck());
    // A notification tap opens where the reminder points (and the inbox shows it).
    LimaReminders.onTap = (route) {
      if (!_signedIn()) return;
      ref.invalidate(inboxProvider);
      ref.read(routerProvider).push(route);
    };
    try {
      _auth = Supabase.instance.client.auth.onAuthStateChange.listen((e) {
        if (e.event == AuthChangeEvent.signedOut) {
          ref.read(journalKeyProvider.notifier).set(null); // the E2E journal key never outlives the session
          ref.invalidate(profileProvider);
          ref.invalidate(inboxProvider);
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _auth?.cancel();
    _netTick?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) {
      _pausedAt = DateTime.now();
      if (_signedIn()) BoSync(ref.read(limaApiProvider)).syncHidden().catchError((_) {}); // lock just turned on: Bơ hides now
    }
    if (s == AppLifecycleState.resumed) {
      // The shared journal key (mindset tools) locks after 1 minute in the background, like the journal page.
      if (_pausedAt != null && DateTime.now().difference(_pausedAt!) > const Duration(minutes: 1)) ref.read(journalKeyProvider.notifier).set(null);
      _resumed();
    }
  }

  /// Every 20 s: while on the fallback address, the primary is asked again every 15 minutes; while the screen shows
  /// saved data for lack of network, `/health` is probed and a success sends the outbox and reloads the screen.
  Future<void> _netCheck() async {
    if (!_signedIn()) return;
    final api = ref.read(limaApiProvider);
    try {
      await api.recheckPrimary();
      if (api.freshness.value.reason != 'OFFLINE') return;
      if (!await api.probe()) return;
      await api.flush();
      if (mounted) refreshLife(ref);
    } catch (_) {}
  }

  Future<void> _resumed() async {
    ref.read(selectedDateProvider.notifier).refreshIfStale(); // a new day never shows yesterday's date
    if (!_signedIn()) return;
    final native = ref.read(lifeNativeProvider);
    final target = launchTarget(route: await native.launchRoute(), action: await ref.read(integrationsNativeProvider).launchAction());
    if (target != null) {
      final r = ref.read(routerProvider);
      target == '/' || target == '/calendar' || target == '/habits' || target == '/review' ? r.go(target) : r.push(target);
    }
    final api = ref.read(limaApiProvider);
    // Reachability first (both server addresses; back to the primary when it answers again): a phone that was
    // offline reloads what is on screen as soon as a server answers.
    try {
      final wasOffline = api.freshness.value.reason == 'OFFLINE';
      if (await api.probe() && wasOffline) refreshLife(ref);
    } catch (_) {}
    ref.invalidate(inboxProvider); // reminders shown while LiMa was closed move into "Thông báo"
    try {
      if (await WidgetSync(api, native).flush() > 0) ref.invalidate(dayProvider);
    } catch (_) {}
    try {
      if (await api.flush() > 0) refreshLife(ref);
    } catch (_) {}
    try {
      // Bơ widget / bubble: hidden flag (lock, "Ẩn chi tiết") every time, a new line at most every 15 minutes.
      await BoSync(api).refresh();
      await const BoNative().ensureBubble();
    } catch (_) {}
    // Light background work at most every 30 minutes: geofence arrivals, Health Connect, usage aggregates, lunar days.
    final now = DateTime.now();
    if (_lastSync != null && now.difference(_lastSync!) < const Duration(minutes: 30)) return;
    _lastSync = now;
    try {
      final svc = ref.read(integrationsServiceProvider);
      final s = await svc.load();
      if (s.on(IntKind.geofence)) await svc.geofence.drain();
    } catch (_) {}
    try {
      // Automatic place detection: keep the native sampler in step with the setting (it starts by itself once
      // "Luôn cho phép" is granted), then post finished visits and refresh the Hôm nay cards.
      final places = ref.read(autoPlacesProvider);
      final want = (await places.settings()).enabled;
      final st = await ref.read(placesNativeProvider).status();
      if (st['enabled'] != want && (!want || st['permission'] == true)) await ref.read(placesNativeProvider).configure(enabled: want);
      await places.process();
      ref.invalidate(autoPlacesStateProvider);
    } catch (_) {}
    try {
      final svc = ref.read(integrationsServiceProvider);
      final s = svc.settings ?? await svc.load();
      if (s.on(IntKind.lunar)) {
        await LimaReminders.setExtras('lunar', lunarReminders(now, personal: await LunarLocal(api.store).load()));
      } else {
        await LimaReminders.setExtras('lunar', const []);
      }
    } catch (_) {}
    try {
      if ((await ref.read(healthSyncProvider).sync()).isNotEmpty) ref.invalidate(dayProvider);
    } catch (_) {}
    try {
      await ref.read(usageSyncProvider).sync();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => MaterialApp.router(
        title: 'LiMa',
        debugShowCheckedModeBanner: false,
        theme: buildLimaTheme(),
        darkTheme: buildLimaTheme(Brightness.dark),
        themeMode: ref.watch(themeModeProvider),
        routerConfig: ref.watch(routerProvider),
        // App lock (PIN / fingerprint) draws above the router once the splash is done.
        builder: (context, child) => LockGate(router: ref.watch(routerProvider), child: child ?? const SizedBox.shrink()),
      );
}

/// Root tabs + raised Bơ button + the quick-log bar on Hôm nay.
class LimaShell extends ConsumerStatefulWidget {
  const LimaShell({super.key, required this.shell});
  final StatefulNavigationShell shell;
  @override
  ConsumerState<LimaShell> createState() => _LimaShellState();
}

class _LimaShellState extends ConsumerState<LimaShell> {
  Timer? _updateCheck;

  @override
  void initState() {
    super.initState();
    // In-app update check (at most once per 12 hours), after the first screen has settled (same as MoMa's Home).
    _updateCheck = Timer(const Duration(seconds: 3), () {
      if (mounted) maybeAutoCheckForUpdate(context).ignore();
    });
  }

  @override
  void dispose() {
    _updateCheck?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final p = context.lima;
    return Scaffold(
      backgroundColor: p.bg,
      extendBody: true,
      body: shell,
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (shell.currentIndex == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: QuickLogBar(
                onSend: (t) => sendQuickLog(context, ref, t),
                onMic: () async {
                  final t = await ref.read(lifeNativeProvider).listen(prompt: 'Bạn vừa làm gì?');
                  if (t != null && t.trim().isNotEmpty && context.mounted) await sendQuickLog(context, ref, t.trim());
                },
              ),
            ),
          LimaBottomNav(
              index: shell.currentIndex,
              onTap: (i) {
                if (i == 1) ref.read(selectedDateProvider.notifier).refreshIfStale();
                shell.goBranch(i, initialLocation: i == shell.currentIndex);
              }, onAssistant: () => context.push('/assistant')),
        ]),
      ),
    );
  }
}
