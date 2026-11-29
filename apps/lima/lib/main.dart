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
import 'features/calendar/calendar_page.dart';
import 'features/checkin/checkin_page.dart';
import 'features/habits/habits_pages.dart';
import 'features/home_widgets/quick_log_overlay.dart';
import 'features/home_widgets/widget_sync.dart';
import 'features/home_widgets/widgets_page.dart';
import 'features/insights/insights_pages.dart';
import 'features/insights/insights_service.dart';
import 'features/journal/journal_page.dart';
import 'features/journal/journal_session.dart';
import 'features/mindset/mindset_pages.dart';
import 'features/settings/account_pages.dart';
import 'features/today/integration_cards.dart';
import 'features/today/today_page.dart';
import 'features/vault/vault_page.dart';
import 'integrations/integrations_api.dart';
import 'integrations/integrations_page.dart';
import 'ui/lima_schedule.dart';

Future<LimaApi> _boot() async {
  await Supabase.initialize(url: LimaConfig.supabaseUrl, publishableKey: LimaConfig.supabaseKey, authOptions: FlutterAuthClientOptions(localStorage: LimaSessionStorage()));
  final cache = await SqliteLimaCache.open();
  return LimaApi(LimaStore(), cache: cache);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await _boot();
  api.flush().ignore();
  runApp(ProviderScope(overrides: [limaApiProvider.overrideWithValue(api)], retry: (_, _) => null, child: const LimaApp()));
}

/// Quick-log overlay opened from the home-screen widget (QuickLogActivity).
@pragma('vm:entry-point')
Future<void> quickLogMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final api = await _boot();
  runApp(ProviderScope(
    overrides: [limaApiProvider.overrideWithValue(api)],
    retry: (_, _) => null,
    child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildLimaTheme(), darkTheme: buildLimaTheme(Brightness.dark), home: const QuickLogOverlay()),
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
    ok = await runBackgroundSync(api, BgQueues.channel);
  } catch (_) {
    ok = false;
  }
  await BgChannel.done(ok);
}

/// Queue access for [runBackgroundSync] (a fake in tests).
class BgQueues {
  const BgQueues(this.drain, this.requeue);
  final Future<List<Map<String, Object?>>> Function(String method) drain;
  final Future<void> Function(String queue, List<Map<String, Object?>> items) requeue;
  static const channel = BgQueues(BgChannel.drain, BgChannel.requeue);
}

/// Returns true when everything was posted (or safely queued in the outbox).
Future<bool> runBackgroundSync(LimaApi api, BgQueues q) async {
  final failedWidgets = <Map<String, Object?>>[];
  final done = <String>{};
  for (final a in await q.drain('drainWidgetActions')) {
    if (!await applyWidgetAction(api, a, done: done)) failedWidgets.add(a);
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
  await api.flush();
  return failedWidgets.isEmpty && failedGeo.isEmpty;
}

bool _signedIn() {
  try {
    return Supabase.instance.client.auth.currentSession != null;
  } catch (_) {
    return true; // tests without Supabase
  }
}

GoRouter buildRouter() => GoRouter(
      initialLocation: '/',
      redirect: (_, s) {
        final inn = _signedIn();
        if (!inn && s.matchedLocation != '/signin') return '/signin';
        if (inn && s.matchedLocation == '/signin') return '/';
        return null;
      },
      routes: [
        GoRoute(path: '/signin', builder: (_, _) => const SignInPage()),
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
        GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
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
        GoRoute(path: '/lunar', builder: (_, _) => const LunarDaysPage()),
      ],
    );

final routerProvider = Provider<GoRouter>((ref) => buildRouter());

/// Where a launch intent should go: the widget / tile route wins, then the integrations action ("voice" opens the
/// assistant already listening).
String? launchTarget({String? route, String? action}) {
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumed());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) _pausedAt = DateTime.now();
    if (s == AppLifecycleState.resumed) {
      // The shared journal key (mindset tools) locks after 1 minute in the background, like the journal page.
      if (_pausedAt != null && DateTime.now().difference(_pausedAt!) > const Duration(minutes: 1)) ref.read(journalKeyProvider.notifier).set(null);
      _resumed();
    }
  }

  Future<void> _resumed() async {
    if (!_signedIn()) return;
    final native = ref.read(lifeNativeProvider);
    final target = launchTarget(route: await native.launchRoute(), action: await ref.read(integrationsNativeProvider).launchAction());
    if (target != null) {
      final r = ref.read(routerProvider);
      target == '/' || target == '/calendar' || target == '/habits' || target == '/review' ? r.go(target) : r.push(target);
    }
    final api = ref.read(limaApiProvider);
    try {
      if (await WidgetSync(api, native).flush() > 0) ref.invalidate(dayProvider);
    } catch (_) {}
    // Light background work at most every 30 minutes: geofence arrivals, Health Connect, usage aggregates, lunar days.
    final now = DateTime.now();
    if (_lastSync != null && now.difference(_lastSync!) < const Duration(minutes: 30)) return;
    _lastSync = now;
    try {
      final svc = ref.read(integrationsServiceProvider);
      final s = await svc.load();
      if (s.on(IntKind.geofence)) await svc.geofence.drain();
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
        routerConfig: ref.watch(routerProvider),
      );
}

/// Root tabs + raised Trợ lý button + the quick-log bar on Hôm nay.
class LimaShell extends ConsumerWidget {
  const LimaShell({super.key, required this.shell});
  final StatefulNavigationShell shell;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
          LimaBottomNav(index: shell.currentIndex, onTap: (i) => shell.goBranch(i, initialLocation: i == shell.currentIndex), onAssistant: () => context.push('/assistant')),
        ]),
      ),
    );
  }
}
