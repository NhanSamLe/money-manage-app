import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/app/theme/lima_theme.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/providers.dart';
import 'package:lima/features/checkin/geo.dart';
import 'package:lima/features/places/auto_places.dart';
import 'package:lima/features/places/place_engine.dart';
import 'package:lima/features/places/places_pages.dart';
import 'package:lima/ui/lima_basics.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

// Synthetic places (Ho Chi Minh City).
const home = (lat: 10.7769, lon: 106.7009);
const office = (lat: 10.7880, lon: 106.7050);
const cafe = (lat: 10.7725, lon: 106.6980);
const newHome = (lat: 10.8010, lon: 106.6650);

/// Deterministic jitter of about ±25 m.
double _j(int i, int salt) => (((i * 7919 + salt * 104729) % 1000) / 1000 - .5) * .00045;

/// Samples every [step] at a place between two local times (GPS jitter included).
List<LocSample> at(({double lat, double lon}) p, DateTime from, DateTime to, {Duration step = const Duration(minutes: 10), double acc = 30}) {
  final out = <LocSample>[];
  var i = 0;
  for (var t = from; !t.isAfter(to); t = t.add(step), i++) {
    out.add(LocSample(t.millisecondsSinceEpoch, p.lat + _j(i, 1), p.lon + _j(i, 2), acc));
  }
  return out;
}

/// A few fixes on the way between two places.
List<LocSample> travel(({double lat, double lon}) a, ({double lat, double lon}) b, DateTime from, {int n = 3}) => [
      for (var k = 1; k <= n; k++)
        LocSample(from.add(Duration(minutes: 5 * k)).millisecondsSinceEpoch, a.lat + (b.lat - a.lat) * k / (n + 1), a.lon + (b.lon - a.lon) * k / (n + 1), 40),
    ];

/// [days] days from Monday [start]: home at night, office 08:40-17:30 on weekdays, café 18:00-18:45, home again.
List<LocSample> week(DateTime start, {int days = 7, ({double lat, double lon}) house = home}) {
  final s = <LocSample>[];
  for (var d = 0; d < days; d++) {
    final day = DateTime(start.year, start.month, start.day + d);
    DateTime h(int hh, [int mm = 0]) => DateTime(day.year, day.month, day.day, hh, mm);
    final weekday = day.weekday <= DateTime.friday;
    s.addAll(at(house, h(0), h(8)));
    if (weekday) {
      s.addAll(travel(house, office, h(8)));
      s.addAll(at(office, h(8, 40), h(17, 30)));
      s.addAll(travel(office, cafe, h(17, 30), n: 2));
    } else {
      s.addAll(travel(house, cafe, h(17, 30), n: 2));
    }
    s.addAll(at(cafe, h(18), h(18, 45)));
    s.addAll(travel(cafe, house, h(18, 45)));
    s.addAll(at(house, h(19, 15), h(23, 50)));
  }
  return s;
}

class FakePlacesNative implements PlacesNative {
  FakePlacesNative(this.all);
  List<LocSample> all;
  final froms = <int>[];
  bool? configured;
  bool wiped = false;
  @override
  Future<void> configure({required bool enabled}) async => configured = enabled;
  @override
  Future<Map<String, Object?>> status() async => {'enabled': configured, 'permission': true};
  @override
  Future<List<LocSample>> samples(int fromMs) async {
    froms.add(fromMs);
    return all.where((s) => s.t >= fromMs).toList();
  }

  @override
  Future<void> wipe() async {
    wiped = true;
    all = [];
  }

  @override
  Future<String?> geocode(double lat, double lon) async => 'Đường số ${lat.toStringAsFixed(2)}';
}

/// /v1 fake with path prefixes (ids in paths).
class Server {
  final requests = <http.Request>[];
  late final client = MockClient((r) async {
    requests.add(r);
    final path = r.url.path.replaceFirst('/v1', '');
    Object? data;
    if (r.method == 'GET' && path == '/life/places') {
      data = {'items': <Object>[], 'total': 0};
    } else if (r.method == 'GET' && path == '/integrations') {
      data = {'settings': {}, 'capabilities': {}};
    } else {
      data = r.body.isEmpty ? {} : jsonDecode(r.body);
    }
    return http.Response.bytes(utf8.encode(jsonEncode({'data': data})), 200, headers: {'content-type': 'application/json'});
  });
  LimaApi api() => LimaApi(FakeStore(), client: client, base: 'https://api.test/v1', token: () => 't');
  List<Map<String, dynamic>> bodies(String method, String prefix) => [
        for (final r in requests)
          if (r.method == method && r.url.path.replaceFirst('/v1', '').startsWith(prefix)) r.body.isEmpty ? <String, dynamic>{} : (jsonDecode(r.body) as Map).cast<String, dynamic>(),
      ];
}

NominatimClient fakeOsm({List<http.Request>? calls, GeoCache? cache, void Function(Duration)? onSleep}) => NominatimClient(
      cache: cache,
      sleep: (d) async => onSleep?.call(d),
      client: MockClient((r) async {
        calls?.add(r);
        final lat = double.parse(r.url.queryParameters['lat']!), lon = double.parse(r.url.queryParameters['lon']!);
        Map<String, Object?> j;
        if (distanceM(lat, lon, office.lat, office.lon) < 200) {
          j = {'name': 'Tòa nhà Bitexco', 'category': 'office', 'type': 'company'};
        } else if (distanceM(lat, lon, cafe.lat, cafe.lon) < 200) {
          j = {'name': 'Highlands Coffee', 'category': 'amenity', 'type': 'cafe'};
        } else {
          j = {'name': '', 'category': 'place', 'type': 'house', 'address': {'road': 'Hẻm 12', 'suburb': 'Bến Nghé'}};
        }
        return http.Response.bytes(utf8.encode(jsonEncode(j)), 200);
      }),
    );

void main() {
  final monday = DateTime(2026, 11, 2);

  group('stay points', () {
    test('a night at home is one finished visit; the trace still inside is open', () {
      final s = [...at(home, DateTime(2026, 11, 2, 22), DateTime(2026, 11, 3, 7, 30), step: const Duration(minutes: 15)), ...travel(home, office, DateTime(2026, 11, 3, 7, 30))];
      final stays = detectStays(s);
      expect(stays, hasLength(1));
      expect(stays.single.open, isFalse);
      expect(stays.single.duration, const Duration(hours: 9, minutes: 30));
      expect(distanceM(stays.single.lat, stays.single.lon, home.lat, home.lon), lessThan(30));
      final open = detectStays(at(home, DateTime(2026, 11, 2, 22), DateTime(2026, 11, 2, 23)));
      expect(open.single.open, isTrue);
    });

    test('a stop shorter than 10 minutes is ignored', () {
      final t = DateTime(2026, 11, 2, 9);
      final s = [
        ...travel(home, cafe, t),
        ...at(cafe, t.add(const Duration(minutes: 20)), t.add(const Duration(minutes: 28)), step: const Duration(minutes: 4)),
        ...travel(cafe, office, t.add(const Duration(minutes: 28))),
      ];
      expect(detectStays(s), isEmpty);
    });

    test('GPS jitter: one stray fix 400 m away and noisy fixes keep a single stay', () {
      final s = at(office, DateTime(2026, 11, 2, 9), DateTime(2026, 11, 2, 12));
      s.insert(8, LocSample(s[7].t + 60000, office.lat + .0036, office.lon, 35)); // ~400 m north, once
      final inaccurate = LocSample(s[3].t + 30000, office.lat + .02, office.lon, 900); // cell fix: ignored
      final stays = detectStays([...s, inaccurate, ...travel(office, home, DateTime(2026, 11, 2, 12))]);
      expect(stays, hasLength(1));
      expect(stays.single.duration, const Duration(hours: 3));
    });

    test('a café visit between two places', () {
      final t = DateTime(2026, 11, 2, 18);
      final stays = detectStays([...at(office, t.subtract(const Duration(hours: 1)), t.subtract(const Duration(minutes: 30))), ...travel(office, cafe, t.subtract(const Duration(minutes: 30)), n: 2), ...at(cafe, t, t.add(const Duration(minutes: 45))), ...travel(cafe, home, t.add(const Duration(minutes: 45)))]);
      expect(stays, hasLength(2));
      expect(stays[1].duration, const Duration(minutes: 40)); // fixes every 10 minutes: 18:00 to 18:40
      expect(kindFromOsm('amenity', 'cafe'), 'CAFE');
      expect(kindFromOsm('amenity', 'restaurant'), 'FOOD');
      expect(kindFromOsm('amenity', 'fast_food'), 'FOOD');
      expect(kindFromOsm('shop', 'clothes'), 'SHOP');
      expect(kindFromOsm('amenity', 'marketplace'), 'SHOP');
      expect(kindFromOsm('amenity', 'university'), 'SCHOOL');
      expect(kindFromOsm('leisure', 'park'), 'OTHER');
    });
  });

  group('clustering and labels', () {
    test('visits within ~120 m are the same place, farther ones are not', () {
      final a = PlaceCluster(id: 'a', lat: home.lat, lon: home.lon);
      expect(nearestCluster([a], home.lat + .0006, home.lon)?.id, 'a'); // ~67 m
      expect(nearestCluster([a], home.lat + .0027, home.lon), isNull); // ~300 m
    });

    ({List<Visit> visits, Map<String, PlaceCluster> clusters}) build(List<LocSample> samples, {Map<String, ({double lat, double lon, String? type})> meta = const {}}) {
      final clusters = <String, PlaceCluster>{};
      final visits = <Visit>[];
      for (final s in detectStays(samples).where((s) => !s.open)) {
        var c = nearestCluster(clusters.values, s.lat, s.lon);
        if (c == null) {
          final id = 'c${clusters.length}';
          c = clusters[id] = PlaceCluster(id: id, lat: s.lat, lon: s.lon);
          for (final m in meta.values) {
            if (distanceM(m.lat, m.lon, s.lat, s.lon) < 150) c.osmType = m.type;
          }
        }
        c.absorb(s);
        visits.add(Visit(id: visitId(s.start, s.lat, s.lon), start: s.start, end: s.end, lat: s.lat, lon: s.lon, clusterId: c.id));
      }
      return (visits: visits, clusters: clusters);
    }

    String? near(Map<String, PlaceCluster> cs, ({double lat, double lon}) p) => nearestCluster(cs.values, p.lat, p.lon)?.id;

    test('home = most nights, work = most weekday office hours, café = its own place', () {
      final b = build(week(monday));
      expect(b.clusters, hasLength(3));
      final props = proposeLabels(b.visits, b.clusters, DateTime(2026, 11, 9));
      final homeP = props.firstWhere((p) => p.label == 'HOME');
      expect(homeP.clusterId, near(b.clusters, home));
      expect(homeP.confidence, Confidence.high);
      final work = props.firstWhere((p) => p.label == 'WORK');
      expect(work.clusterId, near(b.clusters, office));
      expect(work.evidenceDays, 5);
      expect(work.confidence, Confidence.high);
      expect(decideLabel(homeP, b.clusters), LabelAction.autoApply);
    });

    test('a university gives SCHOOL; 3 nights only is a question, not an auto label', () {
      final b = build(week(monday, days: 3), meta: {'office': (lat: office.lat, lon: office.lon, type: 'university')});
      final props = proposeLabels(b.visits, b.clusters, DateTime(2026, 11, 5));
      final homeP = props.firstWhere((p) => p.label == 'HOME');
      expect(homeP.confidence, Confidence.medium);
      expect(decideLabel(homeP, b.clusters), LabelAction.confirm);
      expect(props.firstWhere((p) => p.label != 'HOME').label, 'SCHOOL');
    });

    test('rejected labels are never proposed again; an owner label is kept', () {
      final b = build(week(monday));
      final homeP = proposeLabels(b.visits, b.clusters, DateTime(2026, 11, 9)).firstWhere((p) => p.label == 'HOME');
      b.clusters[homeP.clusterId]!.rejected.add('HOME');
      expect(decideLabel(homeP, b.clusters), LabelAction.none);
      b.clusters[homeP.clusterId]!
        ..rejected.clear()
        ..label = 'WORK';
      expect(decideLabel(homeP, b.clusters), LabelAction.none);
    });

    test('moving house: the new home wins recent nights and is asked in one tap', () {
      final old = week(DateTime(2026, 10, 5), days: 21);
      final moved = week(DateTime(2026, 10, 26), days: 18, house: newHome);
      final b = build([...old, ...moved]);
      b.clusters[near(b.clusters, home)!]!.label = 'HOME';
      final props = proposeLabels(b.visits, b.clusters, DateTime(2026, 11, 13));
      final homeP = props.firstWhere((p) => p.label == 'HOME');
      expect(homeP.clusterId, near(b.clusters, newHome));
      expect(decideLabel(homeP, b.clusters), LabelAction.confirm);
    });
  });

  group('privacy rules', () {
    test('rounding to ~100 m (3 decimals)', () {
      expect(round3(10.776889), 10.777);
      expect(round3(106.700406), 106.7);
      expect(distanceM(10.776889, 106.700406, round3(10.776889), round3(106.700406)), lessThan(80));
    });

    test('raw samples: 7-day prune (today counts as day 1); visits kept 90 days', () {
      final now = DateTime(2026, 11, 29, 10);
      expect(sampleDayExpired(DateTime(2026, 11, 29), now), isFalse);
      expect(sampleDayExpired(DateTime(2026, 11, 23), now), isFalse);
      expect(sampleDayExpired(DateTime(2026, 11, 22), now), isTrue);
      final v = [
        Visit(id: 'a', start: DateTime(2026, 8, 1).millisecondsSinceEpoch, end: DateTime(2026, 8, 1, 1).millisecondsSinceEpoch, lat: 0, lon: 0, clusterId: 'x'),
        Visit(id: 'b', start: DateTime(2026, 11, 1).millisecondsSinceEpoch, end: DateTime(2026, 11, 1, 1).millisecondsSinceEpoch, lat: 0, lon: 0, clusterId: 'x'),
      ];
      expect(pruneVisits(v, now).map((x) => x.id), ['b']);
    });

    test('visit ids are stable (idempotent check-ins)', () {
      expect(visitId(1, 10.7769, 106.7009), visitId(1, 10.77691, 106.70092));
      expect(visitId(1, 10.7769, 106.7009), isNot(visitId(2, 10.7769, 106.7009)));
      expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(visitId(1, 1, 1)), isTrue);
    });
  });

  group('Nominatim', () {
    test('≤ 1 request per second, category + type, cached forever on the phone, no personal data', () async {
      final calls = <http.Request>[];
      final waits = <Duration>[];
      final store = FakeStore();
      final cache = StoreGeoCache(store);
      final n = fakeOsm(calls: calls, cache: cache, onSleep: waits.add);
      final a = await n.lookup(cafe.lat, cafe.lon);
      final b = await n.lookup(office.lat, office.lon);
      expect(a?.name, 'Highlands Coffee');
      expect(a?.type, 'cafe');
      expect(b?.category, 'office');
      expect(calls, hasLength(2));
      expect(waits, hasLength(1));
      expect(waits.single.inMilliseconds, greaterThan(900));
      expect(calls.first.headers['User-Agent'], 'LiMa/1.0 (personal app)');
      expect(calls.first.url.queryParameters.keys.toSet(), {'format', 'lat', 'lon', 'zoom', 'accept-language'});
      // A new client (next app start) reads the stored cache: no network.
      final again = fakeOsm(calls: calls, cache: StoreGeoCache(store));
      expect((await again.lookup(cafe.lat + .0001, cafe.lon))?.name, 'Highlands Coffee');
      expect(calls, hasLength(2));
      expect(NominatimClient.attribution, '© OpenStreetMap contributors');
    });
  });

  group('service', () {
    AutoPlacesService svc(Server server, FakePlacesNative native, DateTime now, {bool precise = false}) =>
        AutoPlacesService(api: server.api(), native: native, geo: fakeOsm(), clock: () => now, geofenceOn: () async => false);

    test('a week of life: visits posted rounded, Nhà and nơi làm labelled, Undo removes Nhà', () async {
      final server = Server();
      final native = FakePlacesNative(week(monday));
      final now = DateTime(2026, 11, 9, 9);
      final s = svc(server, native, now);
      final sent = await s.process();
      expect(native.froms.single, now.subtract(const Duration(days: 7)).millisecondsSinceEpoch); // never older than 7 days
      expect(sent, greaterThan(10));
      final checkins = server.bodies('POST', '/life/checkins');
      for (final c in checkins) {
        expect(c.keys.toSet(), {'id', 'at', 'lat', 'lon', 'precise', 'place_name', 'place_type'});
        expect(c['precise'], isFalse);
        expect(c['lat'], round3(c['lat'] as double));
        expect(c['lon'], round3(c['lon'] as double));
      }
      expect(checkins.where((c) => c['place_name'] == 'Highlands Coffee').first['place_type'], 'amenity:cafe');
      expect(checkins.where((c) => c['place_name'] == 'Nhà').first['place_type'], 'home');
      expect(checkins.where((c) => c['place_name'] == 'Nơi làm việc').first['place_type'], 'office');
      final saved = server.bodies('PUT', '/integrations/places/');
      expect(saved.map((p) => p['kind']).toSet(), {'HOME', 'WORK'});
      expect(saved.first['lat'], round3(saved.first['lat'] as double));
      final st = await s.load();
      expect(st.labelled('HOME'), isNotNull);
      expect(st.cards.where((c) => c.applied).map((c) => c.label).toSet(), {'HOME', 'WORK'});
      // Second pass: nothing new, nothing re-sent.
      server.requests.clear();
      expect(await s.process(), 0);
      expect(server.bodies('POST', '/life/checkins'), isEmpty);
      // Hoàn tác on "Bơ nhận ra đây là Nhà của bạn".
      final card = st.cards.firstWhere((c) => c.label == 'HOME');
      await s.rejectCard(card.id);
      expect(server.bodies('DELETE', '/integrations/places/'), hasLength(1));
      final after = await s.load();
      expect(after.labelled('HOME'), isNull);
      expect(after.clusters[card.clusterId]!.rejected, contains('HOME'));
      expect(after.cards.any((c) => c.label == 'HOME'), isFalse);
    });

    test('off → nothing read, nothing sent; precise opt-in sends exact coordinates', () async {
      final server = Server();
      final native = FakePlacesNative(week(monday, days: 2));
      final now = DateTime(2026, 11, 4, 9);
      final s = svc(server, native, now);
      await s.setEnabled(false);
      expect(native.configured, isFalse);
      expect(await s.process(), 0);
      expect(native.froms, isEmpty);
      await s.setEnabled(true);
      await s.setPrecise(true);
      expect(await s.process(), greaterThan(0));
      final c = server.bodies('POST', '/life/checkins').first;
      expect(c['precise'], isTrue);
      expect((c['lat'] as double).toString().split('.').last.length, greaterThan(3));
    });

    test('Xóa lịch sử vị trí: raw samples and visits gone, Nhà kept', () async {
      final server = Server();
      final native = FakePlacesNative(week(monday));
      final s = svc(server, native, DateTime(2026, 11, 9, 9));
      await s.process();
      await s.wipeLocal();
      expect(native.wiped, isTrue);
      final st = await s.load();
      expect(st.visits, isEmpty);
      expect(st.clusters.values.every((c) => c.label != null), isTrue);
      expect(st.labelled('HOME'), isNotNull);
    });

    test('3 nights: a confirm card becomes a label in one tap', () async {
      final server = Server();
      final native = FakePlacesNative(week(monday, days: 3));
      final s = svc(server, native, DateTime(2026, 11, 5, 9));
      await s.process();
      final st = await s.load();
      final ask = st.cards.firstWhere((c) => c.label == 'HOME');
      expect(ask.applied, isFalse); // 3 nights: medium confidence → asked
      await s.confirmCard(ask.id);
      final after = await s.load();
      expect(after.labelled('HOME')?.id, ask.clusterId);
      expect(after.labelled('HOME')?.labelAuto, isFalse);
    });
  });

  group('screens', () {
    Widget host(LimaApi api, PlacesNative native, Widget child) => ProviderScope(
          overrides: [limaApiProvider.overrideWithValue(api), placesNativeProvider.overrideWithValue(native)],
          retry: (_, _) => null,
          child: MaterialApp(theme: buildLimaTheme(), home: Scaffold(body: child)),
        );

    test('Google Maps links are free intents / URLs (no API key)', () {
      expect(mapsGeoUri(10.777, 106.7, 'Phở').toString(), 'geo:10.777,106.7?q=10.777,106.7(Ph%E1%BB%9F)');
      expect(mapsWebUri(10.777, 106.7).toString(), 'https://www.google.com/maps/search/?api=1&query=10.777%2C106.7');
    });

    testWidgets('Nơi đã đến: empty state, then one place per card with OSM attribution', (t) async {
      final items = <Object>[];
      final api = LimaApi(FakeStore(),
          client: MockClient((r) async => http.Response.bytes(utf8.encode(jsonEncode({'data': {'items': items, 'total': items.length}})), 200)),
          base: 'https://api.test/v1',
          token: () => 't');
      await t.pumpWidget(host(api, FakePlacesNative([]), const VisitedPlacesPage()));
      await t.pumpAndSettle();
      expect(find.text('LiMa sẽ tự ghi lại nơi bạn đến'), findsOneWidget);
      items.add({'id': 'p1', 'name': 'Phở Thìn', 'kind': 'FOOD', 'lat': 21.019, 'lon': 105.851, 'visits': 4, 'visit_count': 4, 'last_visit': '2026-11-29'});
      await t.pumpWidget(const SizedBox()); // fresh provider container
      await t.pumpWidget(host(api, FakePlacesNative([]), const VisitedPlacesPage()));
      await t.pumpAndSettle();
      expect(find.text('Phở Thìn'), findsOneWidget);
      expect(find.text('Quán ăn'), findsOneWidget);
      expect(find.text('4 lần ghé'), findsOneWidget);
      expect(find.text('Lần cuối 29/11/2026'), findsOneWidget);
      expect(find.text('Mở trong Google Maps'), findsOneWidget);
      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
    });

    testWidgets('Hôm nay card: "Bơ nhận ra đây là Nhà của bạn" with Hoàn tác and Đổi; Hoàn tác removes it', (t) async {
      final server = Server();
      final api = server.api();
      final native = FakePlacesNative(week(monday));
      await t.runAsync(() => AutoPlacesService(api: api, native: native, geo: fakeOsm(), clock: () => DateTime(2026, 11, 9, 9), geofenceOn: () async => false).process());
      await t.pumpWidget(host(api, native, const SingleChildScrollView(child: AutoPlaceCards())));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pumpAndSettle();
      expect(find.text('Bơ nhận ra đây là Nhà của bạn'), findsOneWidget);
      expect(find.text('Bơ nhận ra đây là Nơi làm việc của bạn'), findsOneWidget);
      expect(find.widgetWithText(LimaButton, 'Đổi'), findsNWidgets(2));
      await t.runAsync(() async {
        await t.tap(find.byKey(const ValueKey('place-undo')).first);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await t.pumpAndSettle();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pumpAndSettle();
      expect(find.text('Bơ nhận ra đây là Nhà của bạn'), findsNothing);
      expect(server.bodies('DELETE', '/integrations/places/'), hasLength(1));
    });
  });
}
