import '../core/api.dart';

/// Server toggles (int_setting kinds). Every one starts OFF.
enum IntKind {
  geofence('GEOFENCE'),
  calendarImport('CALENDAR_IMPORT'),
  calendarExport('CALENDAR_EXPORT'),
  weather('WEATHER'),
  lunar('LUNAR'),
  receipts('RECEIPTS'),
  mailDigest('MAIL_DIGEST'),
  replyReminder('REPLY_REMINDER'),
  replySuggest('REPLY_SUGGEST'),
  voice('VOICE');

  const IntKind(this.wire);
  final String wire;
}

class IntSettings {
  const IntSettings(this.enabled, this.config, {this.ai = false, this.secrets = false, this.icalHint});

  factory IntSettings.fromJson(Map<String, dynamic> j) {
    final s = (j['settings'] as Map?)?.cast<String, dynamic>() ?? const {};
    final enabled = <IntKind, bool>{};
    final config = <IntKind, Map<String, dynamic>>{};
    for (final k in IntKind.values) {
      final v = (s[k.wire] as Map?)?.cast<String, dynamic>();
      enabled[k] = v?['enabled'] == true;
      config[k] = (v?['config'] as Map?)?.cast<String, dynamic>() ?? const {};
    }
    final caps = (j['capabilities'] as Map?)?.cast<String, dynamic>() ?? const {};
    final secrets = (j['secrets'] as Map?)?.cast<String, dynamic>() ?? const {};
    return IntSettings(enabled, config, ai: caps['ai'] == true, secrets: caps['secrets'] == true, icalHint: (secrets['ICAL_URL'] as Map?)?['hint'] as String?);
  }

  final Map<IntKind, bool> enabled;
  final Map<IntKind, Map<String, dynamic>> config;
  final bool ai;
  final bool secrets;

  /// Masked iCal address ("calendar.google.com/…/basic.ics"): the full secret never comes back.
  final String? icalHint;

  bool on(IntKind k) => enabled[k] ?? false;
}

class Place {
  const Place({required this.id, required this.name, required this.kind, required this.lat, required this.lon, this.radiusM = 150});
  factory Place.fromJson(Map<String, dynamic> j) => Place(
    id: '${j['id']}',
    name: '${j['name']}',
    kind: '${j['kind']}',
    lat: (j['lat'] as num).toDouble(),
    lon: (j['lon'] as num).toDouble(),
    radiusM: (j['radius_m'] as num?)?.toInt() ?? 150,
  );
  final String id;
  final String name;
  final String kind; // HOME | WORK | SCHOOL | OTHER
  final double lat;
  final double lon;
  final int radiusM;
  Map<String, Object?> toNative() => {'id': id, 'lat': lat, 'lon': lon, 'radius': radiusM};
}

class Receipt {
  const Receipt({required this.id, required this.merchant, required this.amount, required this.at, required this.method, this.suggestedTx, this.state = 'PROPOSED'});
  factory Receipt.fromJson(Map<String, dynamic> j) => Receipt(
    id: '${j['id']}',
    merchant: '${j['merchant'] ?? ''}',
    amount: int.tryParse('${j['total'] ?? ''}') ?? 0,
    at: DateTime.tryParse('${j['occurred_at'] ?? j['created_at'] ?? ''}')?.toLocal() ?? DateTime.now(),
    method: '${j['method'] ?? 'RULE'}',
    suggestedTx: j['suggested_tx'] as String?,
    state: '${j['state'] ?? 'PROPOSED'}',
  );
  final String id;
  final String merchant;
  final int amount;
  final DateTime at;
  final String method; // RULE (deterministic parser) | AI (proposal from the fallback)
  final String? suggestedTx;
  final String state;
}

class WeatherAdvice {
  const WeatherAdvice({required this.place, this.rainMessage, this.runSuggestion, this.commuteBufferMin = 0});
  factory WeatherAdvice.fromJson(Map<String, dynamic> j) => WeatherAdvice(
    place: '${j['place'] ?? ''}',
    rainMessage: j['rainMessage'] as String?,
    runSuggestion: j['runSuggestion'] as String?,
    commuteBufferMin: (j['commuteBufferMin'] as num?)?.toInt() ?? 0,
  );
  final String place;
  final String? rainMessage;
  final String? runSuggestion;
  final int commuteBufferMin;
}

/// Typed calls to /v1/integrations/* (server: apps/api/src/entrypoints/routes-integrations.ts).
class IntegrationsApi {
  IntegrationsApi(this.api);
  final LimaApi api;

  Map<String, dynamic> _m(Object? o) => (o as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
  List<Map<String, dynamic>> _l(Object? o) => [for (final x in (o as List?) ?? const []) (x as Map).cast<String, dynamic>()];

  Future<IntSettings> settings() async => IntSettings.fromJson(_m(await api.get('/integrations')));

  /// Turning a toggle off deletes that feature's server data (secret, events, feed, proposals, place events).
  Future<void> setEnabled(IntKind k, bool on, {Map<String, Object?>? config}) =>
      api.put('/integrations/${k.wire}', {'enabled': on, 'config': ?config});

  Future<String?> saveIcal(String url, {List<String> confirmHosts = const []}) async =>
      _m(await api.put('/integrations/calendar/ical', {'url': url, if (confirmHosts.isNotEmpty) 'confirm_hosts': confirmHosts}))['hint'] as String?;
  Future<void> syncCalendar() => api.post('/integrations/calendar/sync', const {}, queueOffline: false);
  Future<List<Map<String, dynamic>>> calendarEvents(DateTime from, DateTime to) async =>
      _l(await api.get('/integrations/calendar/events', query: {'from': from.toUtc().toIso8601String(), 'to': to.toUtc().toIso8601String()}));

  /// The feed URL is shown once (only its hash is stored); creating a new one revokes the old.
  Future<String> createFeed() async => '${_m(await api.post('/integrations/calendar/feed', const {}, queueOffline: false))['url']}';
  Future<void> revokeFeed() => api.delete('/integrations/calendar/feed');

  /// AI reads the pasted / OCR text and PROPOSES classes; nothing is saved until [importTimetable].
  Future<List<Map<String, dynamic>>> parseTimetable(String text) async =>
      _l(_m(await api.post('/integrations/timetable/parse', {'text': text}, queueOffline: false))['classes']);
  Future<int> importTimetable({required String from, required String to, List<Map<String, Object?>>? classes, String? ics}) async =>
      (_m(await api.post('/integrations/timetable/import', {'from': from, 'to': to, 'classes': ?classes, 'ics': ?ics}, queueOffline: false))['count'] as num?)?.toInt() ?? 0;

  Future<List<Place>> places() async => [for (final p in _l(await api.get('/integrations/places'))) Place.fromJson(p)];
  Future<void> savePlace(String id, {required String name, required String kind, required double lat, required double lon, int? radiusM}) =>
      api.put('/integrations/places/$id', {'name': name, 'kind': kind, 'lat': lat, 'lon': lon, 'radius_m': ?radiusM});
  Future<void> deletePlace(String id) => api.delete('/integrations/places/$id');

  /// Idempotent by [id]; a first ENTER becomes a LiMa check-in (place_type `GEOFENCE_<kind>`, not precise).
  Future<void> placeEvent({required String id, required String placeId, required String kind, required DateTime at}) =>
      api.post('/integrations/places/events', {'id': id, 'place_id': placeId, 'kind': kind, 'at': at.toUtc().toIso8601String()});

  Future<WeatherAdvice> weather(String placeId, {String? date}) async =>
      WeatherAdvice.fromJson(_m(await api.get('/integrations/weather', query: {'place_id': placeId, 'date': ?date})));

  Future<List<Receipt>> receipts({String state = 'PROPOSED'}) async => [for (final r in _l(await api.get('/integrations/receipts', query: {'state': state}))) Receipt.fromJson(r)];
  Future<void> decideReceipt(String id, {required bool accept}) => api.post('/integrations/receipts/$id/decide', {'accept': accept}, queueOffline: false);

  /// One model call; the server refuses groups and returns no replies for OTP / banking / security text.
  Future<({List<String> replies, String? reason})> suggestReplies({
    required String app,
    required String sender,
    required List<String> messages,
    Map<String, Object?>? style,
    Map<String, Object?>? context,
  }) async {
    final r = _m(await api.post('/integrations/reply/suggest', {
      'app': app,
      'sender': sender,
      'is_group': false,
      'messages': messages,
      'style': ?style,
      'context': ?context,
    }, queueOffline: false));
    return (replies: [for (final x in (r['replies'] as List?) ?? const []) '$x'], reason: r['reason'] as String?);
  }
}
