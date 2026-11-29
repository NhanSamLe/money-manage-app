import 'dart:convert';

import 'package:flutter/services.dart';

import '../../core/api.dart';
import 'bo_sync.dart';

/// Chat with Bơ without opening LiMa: the native chat surfaces (BoChat.kt: the floating bubble's panel and the
/// translucent dialog from the widget) run the headless entry point boChatMain and call it over "lima/bochat".
///
/// Same API client as the app (stored session, fallback address); no token ever reaches native code. Every call checks
/// the app lock / "Ẩn chi tiết" and the session first. Nothing here is saved or logged: the conversation lives in this
/// object until the chat closes, and no message ever goes to the offline outbox.
///
/// An answer is a plain map the native side draws:
///   kind    reply | crisis | offline | locked | signed_out | error
///   state   Bơ's expression; domain: life | money
///   blocks  [{type: text, text, strong?} | {type: call, label, phone}] in order
///   chips   [{label, kind: act | open | vent | prefill | dismiss, ...}]

const boOfflineLine = 'Bơ đang offline, thử lại khi có mạng.';
const boLockedLines = ['Bạn đang bật Ẩn chi tiết.', 'Mở LiMa để xem nội dung này nhé.'];
const boSignedOutLines = ['Bạn chưa đăng nhập.', 'Mở LiMa để đăng nhập nhé.'];

const boTextMax = 4000;
const _historyTurns = 40;
const _historyChars = 4000;

/// At most [max] UTF-16 units (what the server counts), never half a surrogate pair. For request bodies only.
String boClip(String s, int max) {
  if (s.length <= max) return s;
  final c = s.codeUnitAt(max - 1);
  return s.substring(0, c >= 0xD800 && c <= 0xDBFF ? max - 1 : max);
}

Map<String, Object?> _text(String t, {bool strong = false}) => {'type': 'text', 'text': t, if (strong) 'strong': true};

List<String> _split(Object? v) => [for (final l in '${v ?? ''}'.split('\n')) if (l.trim().isNotEmpty) l.trim()];

Map<String, Object?> _answer(String kind, String state, List<Map<String, Object?>> blocks,
        {String domain = 'life', List<Map<String, Object?>> chips = const []}) =>
    {'kind': kind, 'state': state, 'domain': domain, 'blocks': blocks, 'chips': chips};

Map<String, Object?> _lines(String kind, String state, List<String> lines) => _answer(kind, state, [for (final l in lines) _text(l)]);

/// The server's quick replies → chat chips. Unknown actions are dropped. Nothing is sent until the owner taps one.
List<Map<String, Object?>> boChatChips(Object? replies, String domain) {
  final out = <Map<String, Object?>>[];
  for (final q in replies is List ? replies : const []) {
    if (q is! Map) continue;
    final label = '${q['label'] ?? ''}'.trim();
    final action = q['action'];
    if (label.isEmpty || action is! Map) continue;
    final type = '${action['type'] ?? ''}';
    if (boPostTypes.contains(type)) {
      out.add({'label': label, 'kind': 'act', 'action': jsonEncode(action), 'domain': domain, 'ask': q['confirm'] == true, 'confirmed': false});
    } else if (type == 'vent') {
      out.add({'label': label, 'kind': 'vent'});
    } else if (type == 'chat') {
      final prefill = '${action['prefill'] ?? ''}';
      if (prefill.trim().isNotEmpty) out.add({'label': label, 'kind': 'prefill', 'text': prefill});
    } else if (type == 'dismiss') {
      out.add({'label': label, 'kind': 'dismiss'});
    } else if (type == 'open') {
      final c = boChip(q, domain);
      if (c != null) out.add({'label': label, 'kind': 'open', 'route': c['route']});
    }
  }
  return out;
}

final _phone = RegExp(r'^\+?[0-9]{3,15}$');

Map<String, Object?>? _call(String label, Object? phone) =>
    _phone.hasMatch('${phone ?? ''}') ? {'type': 'call', 'label': label, 'phone': '$phone'} : null;

String _day(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  return d == null ? '' : '${'${d.day}'.padLeft(2, '0')}/${'${d.month}'.padLeft(2, '0')}/${d.year}';
}

/// The server's fixed crisis card, word for word: 115 first, then every hotline with its call button and source.
Map<String, Object?> boCrisisAnswer(Map card) {
  final blocks = <Map<String, Object?>>[];
  void line(Object? v, {bool strong = false}) {
    for (final l in _split(v)) {
      blocks.add(_text(l, strong: strong));
    }
  }

  line(card['title'], strong: true);
  for (final l in card['lines'] is List ? card['lines'] as List : const []) {
    line(l);
  }
  final e = card['emergency'];
  if (e is Map) {
    final b = _call('${e['label']}', e['phone']);
    if (b != null) blocks.add(b);
  }
  for (final h in card['hotlines'] is List ? card['hotlines'] as List : const []) {
    if (h is! Map) continue;
    line(h['name'], strong: true);
    line(h['display']);
    line(h['hours']);
    if (h['open_now'] == true) line('Đang mở');
    if (h['open_now'] == false) line('Ngoài giờ');
    final b = _call('Gọi ${h['name']}', h['phone']);
    if (b != null) blocks.add(b);
    final s = h['source'];
    if (s is Map) {
      line('Nguồn: ${s['publisher']}');
      final day = _day(s['checked']);
      if (day.isNotEmpty) line('Kiểm tra ngày $day');
    }
    line(h['verify']);
  }
  line(card['footer']);
  return _answer('crisis', 'supportive', blocks);
}

/// A /companion/chat answer: [id] marks become source lines, cautions are always shown.
Map<String, Object?> boReplyAnswer(Map r, {required bool vent}) {
  if (r['type'] == 'crisis' && r['crisis_card'] is Map) return boCrisisAnswer(r['crisis_card'] as Map);
  var reply = '${r['reply'] ?? ''}';
  final sources = <String>{};
  final cautions = <String>{};
  for (final c in r['citations'] is List ? r['citations'] as List : const []) {
    if (c is! Map) continue;
    reply = reply.replaceAll(RegExp('[ \\t]*\\[${RegExp.escape('${c['id']}')}\\]'), '');
    final publisher = '${c['publisher'] ?? ''}'.trim();
    if (publisher.isNotEmpty) sources.add('Nguồn: $publisher');
    final caution = '${c['caution'] ?? ''}'.trim();
    if (caution.isNotEmpty) cautions.add(caution);
  }
  final lines = _split(reply);
  var state = '${r['mood_state'] ?? ''}';
  if (!boStates.contains(state)) state = vent ? 'listening' : 'talking';
  return _answer('reply', state, [
    for (final l in lines.isEmpty ? const ['Mình chưa rõ. Bạn nói lại giúp mình nha.'] : lines) _text(l),
    for (final s in sources) _text(s),
    for (final c in cautions) _text(c),
    if (r['summary_saved'] == true) _text('Bơ chỉ giữ một câu tóm tắt ngắn.'),
  ]);
}

/// One open chat. [hidden] and [signedIn] are asked before every call.
class BoChatSession {
  BoChatSession(this.api, {required this.signedIn, Future<bool> Function()? hidden, DateTime Function()? clock})
      : _hidden = hidden ?? (() => boHiddenDefault(api)),
        _clock = clock ?? DateTime.now;
  final LimaApi api;
  final bool Function() signedIn;
  final Future<bool> Function() _hidden;
  final DateTime Function() _clock;

  /// Last turns, in memory only; cleared when the mode changes (venting never leaks into small talk).
  final history = <Map<String, String>>[];
  bool _vent = false;

  /// [details]: the call would show stored data, which "Ẩn chi tiết" keeps inside LiMa. Typing to Bơ stays allowed.
  Future<Map<String, Object?>?> _gate({bool details = false}) async {
    if (details && await _hidden()) return _lines('reply', 'idle', boLockedLines);
    if (!signedIn()) return _lines('signed_out', 'idle', boSignedOutLines);
    return null;
  }

  Map<String, Object?> _failure(ApiException e) {
    if (e.offline) return _lines('offline', 'offline', const [boOfflineLine]);
    if (e.signedOut) return _lines('signed_out', 'idle', boSignedOutLines);
    if (e.code == 'RATE_LIMITED') return _lines('error', 'concerned', const ['Bơ đang hơi bận.', 'Bạn thử lại sau chút nha.']);
    return _lines('error', 'concerned', const ['Bơ chưa trả lời được lúc này.', 'Bạn thử lại sau chút nha.']);
  }

  /// POST /companion/chat. Never queued: an unsent message stays in the input box.
  Future<Map<String, Object?>> send(String text, {bool vent = false}) async {
    final blocked = await _gate();
    if (blocked != null) return blocked;
    if (vent != _vent) history.clear();
    _vent = vent;
    final said = boClip(text.trim(), boTextMax);
    if (said.isEmpty) return _lines('error', 'curious', const ['Bạn nhắn gì đó cho mình nha.']);
    try {
      final r = await api.post(
        '/companion/chat',
        {'app': 'lima', 'mode': vent ? 'vent' : 'chat', 'text': said, if (history.isNotEmpty) 'history': List.of(history)},
        queueOffline: false,
      );
      if (r is! Map) return _failure(ApiException('SERVER', ''));
      final answer = boReplyAnswer(r, vent: vent);
      if (answer['kind'] == 'reply') {
        history.add({'role': 'user', 'text': boClip(said, _historyChars)});
        final bo = boClip('${r['reply'] ?? ''}', _historyChars);
        if (bo.isNotEmpty) history.add({'role': 'bo', 'text': bo});
        if (history.length > _historyTurns) history.removeRange(0, history.length - _historyTurns);
      }
      return answer;
    } on ApiException catch (e) {
      return _failure(e);
    }
  }

  /// "Hôm nay có gì?": GET /companion/now; offline adds the local line for this time of day.
  Future<Map<String, Object?>> today() async {
    final blocked = await _gate(details: true);
    if (blocked != null) return blocked;
    final d = await _nowOrNull();
    if (d == null) {
      final local = boFallback(_clock());
      return _lines('offline', 'offline', [boOfflineLine, for (final l in local['lines'] as List) '$l']);
    }
    final domain = d['domain'] == 'money' ? 'money' : 'life';
    var state = '${d['mood_state'] ?? ''}';
    if (!boStates.contains(state)) state = 'talking';
    final lines = d['lines'] is List ? [for (final l in d['lines'] as List) ..._split(l)] : _split(d['line']);
    return _answer('reply', state, [for (final l in lines) _text(l)], domain: domain, chips: boChatChips(d['quick_replies'], domain));
  }

  Future<Map<String, Object?>?> _nowOrNull() async {
    try {
      return await BoSync(api, hidden: _hidden).fetch();
    } on ApiException {
      return null;
    }
  }

  /// A quick reply the owner tapped (POST /companion/reply). [ask]: confirm on the phone before anything is sent;
  /// the server may ask too (large amounts). Only "Có" sends confirmed: true.
  Future<Map<String, Object?>> act(String actionJson, String domain, {bool confirmed = false, bool ask = false, String label = ''}) async {
    final blocked = await _gate();
    if (blocked != null) return blocked;
    Object? action;
    try {
      action = jsonDecode(actionJson);
    } catch (_) {}
    if (action is! Map || !boPostTypes.contains(action['type'])) return _failure(ApiException('VALIDATION_FAILED', ''));
    Map<String, Object?> confirm(String question) => _answer('reply', 'curious', [_text(question)], domain: domain, chips: [
          {'label': 'Có', 'kind': 'act', 'action': actionJson, 'domain': domain, 'ask': false, 'confirmed': true},
          {'label': 'Thôi', 'kind': 'dismiss'},
        ]);
    if (ask && !confirmed) return confirm('Xác nhận "$label" nhé?');
    try {
      final r = await api.post('/companion/reply', {...boReplyBody(action, domain), 'confirmed': confirmed}, queueOffline: false);
      if (r is! Map) return _failure(ApiException('SERVER', ''));
      if (r['needs_confirm'] == true) {
        final q = '${r['confirm_text'] ?? ''}'.trim();
        return confirm(q.isEmpty ? 'Xác nhận nhé?' : q);
      }
      final lines = _split(r['line']);
      var state = '${r['mood_state'] ?? ''}';
      if (!boStates.contains(state)) state = 'proud';
      return _answer('reply', state, [for (final l in lines.isEmpty ? const ['Bơ nhận rồi nha!'] : lines) _text(l)],
          domain: domain, chips: boChatChips(r['quick_replies'], domain));
    } on ApiException catch (e) {
      return _failure(e);
    }
  }

  /// "lima/bochat" calls from BoChat.kt; the answer goes back as JSON. Never throws, never logs.
  Future<String> handle(MethodCall call) async {
    final a = call.arguments is Map ? call.arguments as Map : const {};
    try {
      return jsonEncode(switch (call.method) {
        'send' => await send('${a['text'] ?? ''}', vent: a['vent'] == true),
        'today' => await today(),
        'act' => await act('${a['action'] ?? ''}', '${a['domain'] ?? 'life'}', confirmed: a['confirmed'] == true, ask: a['ask'] == true, label: '${a['label'] ?? ''}'),
        _ => _failure(ApiException('VALIDATION_FAILED', '')),
      });
    } catch (_) {
      return jsonEncode(_failure(ApiException('SERVER', '')));
    }
  }
}
