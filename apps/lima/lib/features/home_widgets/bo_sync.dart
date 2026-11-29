import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import '../../core/api.dart';

/// Bơ, the ONE companion for MoMa + LiMa, on LiMa's home-screen widget and floating bubble.
///
/// GET /v1/companion/now?app=all (money + life, `domain` says which) → falls back to app=lima while the API is not
/// deployed → the native side shows a local line by time of day when nothing fresh was pushed. Everything here is
/// pure except [BoSync] / [BoNative]; the Kotlin side (BoWidget.kt BoModel) mirrors [boFallback] and [boQuiet].

const boStates = {'idle', 'wave', 'thinking', 'talking', 'celebrate', 'sleepy', 'concerned', 'curious', 'proud', 'supportive', 'listening', 'offline'};

/// Server-performed quick replies (sent with POST /v1/companion/reply from the widget queue).
const boPostTypes = {'mood_log', 'meal_skip', 'habit_check', 'routine_record'};

/// Quiet hours: 23:00 - 06:59 → sleepy Bơ, no actions.
bool boQuiet(DateTime t) => t.hour >= 23 || t.hour < 7;

Map<String, Object?> _chip(String label, String route, {String domain = 'life'}) =>
    {'label': label, 'kind': 'app', 'route': route, 'domain': domain};

/// Local line when there is no fresh answer (offline, endpoint missing). Same text as BoModel.fallback in Kotlin.
Map<String, Object?> boFallback(DateTime t) {
  final h = t.hour;
  if (boQuiet(t)) return {'state': 'sleepy', 'domain': 'life', 'lines': ['Khuya rồi nè.', 'Ngủ ngon nhé!'], 'chips': <Object>[], 'route': '/bo'};
  if (h < 11) {
    return {
      'state': 'wave', 'domain': 'life', 'lines': ['Chào buổi sáng!', 'Chúc bạn một ngày nhẹ nhàng.'], 'route': '/',
      'chips': [_chip('Xem hôm nay', '/'), _chip('Nhắn cho Bơ', '/bo')],
    };
  }
  if (h < 14) {
    return {
      'state': 'talking', 'domain': 'life', 'lines': ['Trưa rồi, nghỉ tay chút nhé.', 'Nhớ ăn trưa và ghi chi tiêu.'], 'route': '/bo',
      'chips': [_chip('Ghi chi tiêu', 'moma:quick-entry', domain: 'money'), _chip('Nhắn cho Bơ', '/bo')],
    };
  }
  if (h < 18) {
    return {
      'state': 'talking', 'domain': 'life', 'lines': ['Chiều rồi, uống miếng nước nhé.', 'Xem việc tiếp theo của bạn.'], 'route': '/',
      'chips': [_chip('Xem hôm nay', '/'), _chip('Nhắn cho Bơ', '/bo')],
    };
  }
  return {
    'state': 'talking', 'domain': 'life', 'lines': ['Hôm nay của bạn thế nào?', 'Ghi lại một chút nhé.'], 'route': '/bo',
    'chips': [_chip('Viết nhật ký', '/journal'), _chip('Nhắn cho Bơ', '/bo')],
  };
}

const _moneyScreens = {'quick_entry': 'moma:quick-entry', 'budgets': 'moma:planning', 'transactions': 'moma:home'};
const _lifeScreens = {'schedule': '/calendar', 'habits': '/habits', 'moments_new': '/journal', 'mood': '/', 'sleep': '/'};

/// Where Bơ's chat lives for a domain: MoMa's assistant for money (LiMa when MoMa is missing, decided natively).
String boChatRoute(String domain) => domain == 'money' ? 'moma:ai' : '/bo';

/// Chip labels are never cut. The API keeps them to about 18 characters; a longer one loses its trailing amount
/// ("Bánh mì 20.000 ₫" → "Bánh mì"), the rest is shown in full (the widget wraps it).
const boChipMax = 18;
String boChipLabel(String label) {
  final l = label.trim();
  if (l.length <= boChipMax) return l;
  final bare = l.replaceFirst(RegExp(r'\s*[-:]?\s*\d{1,3}(?:\.\d{3})*\s*₫$'), '').trim();
  return bare.isEmpty ? l : bare;
}

/// One quick reply → a widget chip: `app` (open a screen / the chat), `post` (server action, queued offline) or
/// `dismiss`. Unknown actions are dropped. A reply that needs confirmation opens the chat instead of acting.
Map<String, Object?>? boChip(Object? q, String domain) {
  if (q is! Map) return null;
  final label = '${q['label'] ?? ''}'.trim();
  final action = q['action'];
  if (label.isEmpty || action is! Map) return null;
  final type = '${action['type'] ?? ''}';
  final short = boChipLabel(label);
  if (q['confirm'] == true && type != 'open' && type != 'chat' && type != 'dismiss') {
    return {'label': short, 'kind': 'app', 'route': boChatRoute(domain), 'domain': domain};
  }
  switch (type) {
    case 'open':
      final screen = '${action['screen'] ?? ''}';
      final money = _moneyScreens[screen];
      if (money != null) return {'label': short, 'kind': 'app', 'route': money, 'domain': 'money'};
      return {'label': short, 'kind': 'app', 'route': _lifeScreens[screen] ?? '/', 'domain': 'life'};
    case 'chat':
      return {'label': short, 'kind': 'app', 'route': boChatRoute(domain), 'domain': domain};
    case 'vent':
      return {'label': short, 'kind': 'app', 'route': '/bo', 'domain': 'life'};
    case 'dismiss':
      return {'label': short, 'kind': 'dismiss', 'route': '', 'domain': domain};
    default:
      if (!boPostTypes.contains(type)) return null;
      return {'label': short, 'kind': 'post', 'route': '', 'domain': domain, 'action': Map<String, Object?>.from(action)};
  }
}

List<String> _lines(Map d) {
  final raw = d['lines'] is List ? [for (final l in d['lines'] as List) '$l'] : '${d['line'] ?? ''}'.split('\n');
  return [
    for (final l in raw.map((e) => e.trim()).where((e) => e.isNotEmpty).take(3)) l.length > 90 ? '${l.substring(0, 89)}…' : l,
  ];
}

/// GET /companion/now (or a /reply answer) → the copy the widget stores. [hidden] = app lock or "Ẩn chi tiết" on:
/// the native side then shows only "Mở LiMa để xem".
Map<String, Object?> boPayload(Map d, {required DateTime now, required bool hidden}) {
  final domain = d['domain'] == 'money' ? 'money' : 'life';
  var state = '${d['mood_state'] ?? 'idle'}';
  if (!boStates.contains(state)) state = 'idle';
  if (state == 'thinking') state = 'talking';
  final chips = <Map<String, Object?>>[];
  for (final q in (d['quick_replies'] as List?) ?? const []) {
    final c = boChip(q, domain);
    if (c != null) chips.add(c);
    if (chips.length == 3) break;
  }
  return {
    'v': 1,
    'fetched': now.millisecondsSinceEpoch,
    'hidden': hidden,
    'enabled': d['enabled'] != false,
    'state': state,
    'domain': domain,
    'rule': '${d['rule'] ?? ''}',
    'lines': _lines(d),
    'chips': chips,
    'route': boChatRoute(domain),
  };
}

/// What the widget shows now (Dart mirror of BoModel.view, for tests and the settings preview).
Map<String, Object?> boView(Map<String, Object?>? copy, DateTime now) {
  if (boQuiet(now)) return boFallback(now);
  if (copy?['hidden'] == true) return {'state': 'idle', 'domain': 'life', 'lines': ['Chạm để nhắn cho Bơ'], 'chips': <Object>[], 'route': '/'};
  final fetched = (copy?['fetched'] as num?)?.toInt() ?? 0;
  final age = now.millisecondsSinceEpoch - fetched;
  final lines = (copy?['lines'] as List?) ?? const [];
  if (fetched > 0 && age >= 0 && age <= const Duration(minutes: 90).inMilliseconds && lines.isNotEmpty) return copy!;
  return boFallback(now);
}

/// Body of POST /v1/companion/reply for a queued widget tap ([domain] picks the ledger: money → MoMa).
Map<String, Object?> boReplyBody(Map action, String domain) => {'app': domain == 'money' ? 'moma' : 'lima', 'action': action, 'confirmed': false};

/// A /reply answer → the copy to show (needs_confirm → ask in the chat; applied → Bơ's answer line).
Map<String, Object?>? boReplyPayload(Map r, String domain, {required DateTime now, required bool hidden}) {
  if (r['queued'] == true) return null; // offline: LiMa's outbox sends it later
  if (r['needs_confirm'] == true) {
    final text = '${r['confirm_text'] ?? ''}'.trim();
    return {
      ...boPayload({'mood_state': 'curious', 'domain': domain, 'lines': [if (text.isNotEmpty) text, 'Mở để xác nhận nhé.']}, now: now, hidden: hidden),
      'chips': [_chip('Xác nhận', boChatRoute(domain), domain: domain)],
    };
  }
  if ('${r['line'] ?? ''}'.trim().isEmpty) return null;
  return boPayload({...r, 'domain': domain}, now: now, hidden: hidden);
}

/// "lima/bo" (BoWidget.kt BoChannel).
class BoNative {
  const BoNative();
  static const _ch = MethodChannel('lima/bo');
  static bool get supported => !kIsWeb && Platform.isAndroid;

  Future<T?> _call<T>(String m, [Map<String, Object?>? args]) async {
    if (!supported) return null;
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> save(Map<String, Object?> payload) => _call<void>('save', {'payload': jsonEncode(payload)});
  Future<void> setHidden(bool hidden) => _call<void>('setHidden', {'hidden': hidden});
  Future<void> clear() => _call<void>('clear');
  Future<bool> active() async => await _call<bool>('active') ?? false;
  Future<int> lastFetch() async => await _call<int>('lastFetch') ?? 0;
  Future<void> done(bool ok) => _call<void>('done', {'ok': ok});

  Future<Map<String, Object?>> bubbleStatus() async => (await _call<Map<Object?, Object?>>('bubbleStatus'))?.cast<String, Object?>() ?? const {};
  Future<Map<String, Object?>> setBubble(bool on) async => (await _call<Map<Object?, Object?>>('setBubble', {'enabled': on}))?.cast<String, Object?>() ?? const {};
  Future<void> ensureBubble() => _call<void>('ensureBubble');
  Future<bool> openOverlaySettings() async => await _call<bool>('openOverlaySettings') ?? false;
  Future<bool> requestTile() async => await _call<bool>('requestTile') ?? false;
}

/// Lock on or "Ẩn chi tiết trên widget" on → Bơ hides its lines everywhere outside the app.
Future<bool> boHiddenDefault(LimaApi api) async {
  // Owner decision (29/11/2026): the app lock does not hide Bơ; his reminders and chat stay usable outside the app.
  // Only the explicit "Ẩn chi tiết" switch hides details. Journal, vault, moments and health are never sent to Bơ.
  try {
    return (await api.store.read('widget_private')) == '1';
  } catch (_) {
    return true; // unknown setting: hide rather than leak
  }
}

class BoSync {
  BoSync(this.api, {this.native = const BoNative(), Future<bool> Function()? hidden, DateTime Function()? clock})
      : _hidden = hidden ?? (() => boHiddenDefault(api)),
        _clock = clock ?? DateTime.now;
  final LimaApi api;
  final BoNative native;
  final Future<bool> Function() _hidden;
  final DateTime Function() _clock;

  /// App open: at most every 15 min unless [force]; the WorkManager job forces every 30 min.
  static const minGap = Duration(minutes: 15);

  /// GET /companion/now?app=all → app=lima → null (the widget then shows its local line).
  Future<Map<String, Object?>?> fetch() async {
    for (final app in const ['all', 'lima']) {
      try {
        final d = await api.get('/companion/now', query: {'app': app});
        if (api.freshness.value.stale) return null; // a saved copy, not what Bơ says now
        return d is Map ? d.cast<String, Object?>() : null;
      } on ApiException catch (e) {
        if (e.offline || e.serverTrouble) return null;
        if (e.status != 400 && e.status != 404) return null; // only "app=all unknown / route missing" tries app=lima
      }
    }
    return null;
  }

  /// Pushes the hidden flag always, and a fresh line when due. True when a new line was pushed.
  Future<bool> refresh({bool force = false}) async {
    final hidden = await _hidden();
    await native.setHidden(hidden);
    if (!await native.active()) return false;
    final now = _clock();
    if (!force && now.millisecondsSinceEpoch - await native.lastFetch() < minGap.inMilliseconds) return false;
    final d = await fetch();
    if (d == null) return false;
    await native.save(boPayload(d, now: now, hidden: hidden));
    return true;
  }

  /// Only the hidden flag (no network): LiMa going to the background after the lock was turned on.
  Future<void> syncHidden() async => native.setHidden(await _hidden());

  /// A /reply answer for a queued widget tap.
  Future<void> applyReply(Map r, String domain) async {
    final p = boReplyPayload(r, domain, now: _clock(), hidden: await _hidden());
    if (p != null) await native.save(p);
  }
}
