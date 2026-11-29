import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../core/api.dart';
import '../checkin/geo.dart';
import 'place_engine.dart';

/// Bridge to kotlin/vn/lima/app/places (an interface so tests use a fake).
abstract class PlacesNative {
  /// Starts / stops background sampling (no-op natively without location "always").
  Future<void> configure({required bool enabled});

  /// {enabled, permission, mode}
  Future<Map<String, Object?>> status();

  /// Raw samples (t >= [fromMs], at most the last 7 days), decrypted on the phone; never sent anywhere.
  Future<List<LocSample>> samples(int fromMs);

  /// Deletes every raw sample on the phone.
  Future<void> wipe();

  /// Android Geocoder short address, or null.
  Future<String?> geocode(double lat, double lon);
}

class ChannelPlacesNative implements PlacesNative {
  const ChannelPlacesNative();
  static const _ch = MethodChannel('lima/places');

  Future<T?> _call<T>(String m, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> configure({required bool enabled}) => _call<void>('configure', {'enabled': enabled});
  @override
  Future<Map<String, Object?>> status() async => (await _call<Map<Object?, Object?>>('status'))?.cast<String, Object?>() ?? const {};
  @override
  Future<List<LocSample>> samples(int fromMs) async => [
        for (final x in await _call<List<Object?>>('samples', {'from': fromMs}) ?? const [])
          if (x is List && x.length >= 4) LocSample((x[0] as num).toInt(), (x[1] as num).toDouble(), (x[2] as num).toDouble(), (x[3] as num).toDouble()),
      ];
  @override
  Future<void> wipe() => _call<void>('wipe');
  @override
  Future<String?> geocode(double lat, double lon) => _call<String>('geocode', {'lat': lat, 'lon': lon});
}

/// Owner settings (on the phone). Automatic detection is ON by default; it only runs once location "always" is granted.
class AutoPlacesSettings {
  const AutoPlacesSettings({this.enabled = true, this.precise = false});
  factory AutoPlacesSettings.fromJson(Map<String, dynamic> j) => AutoPlacesSettings(enabled: j['enabled'] != false, precise: j['precise'] == true);
  final bool enabled;

  /// Send exact coordinates (default: rounded to ~100 m).
  final bool precise;
  Map<String, Object?> toJson() => {'enabled': enabled, 'precise': precise};
}

/// A Hôm nay card: [type] 'applied' (auto-labelled, with Hoàn tác / Đổi) or 'confirm' (one tap).
class PlaceCard {
  const PlaceCard({required this.id, required this.clusterId, required this.label, required this.type, required this.at});
  factory PlaceCard.fromJson(Map<String, dynamic> j) =>
      PlaceCard(id: '${j['id']}', clusterId: '${j['c']}', label: '${j['label']}', type: '${j['type']}', at: (j['at'] as num).toInt());
  final String id;
  final String clusterId;
  final String label;
  final String type;
  final int at;
  bool get applied => type == 'applied';
  Map<String, Object?> toJson() => {'id': id, 'c': clusterId, 'label': label, 'type': type, 'at': at};
}

/// Everything the detector keeps on the phone (Keystore-encrypted storage). Raw samples live natively (7 days).
class AutoPlacesState {
  AutoPlacesState({Map<String, PlaceCluster>? clusters, List<Visit>? visits, List<PlaceCard>? cards, this.cursor = 0, this.lastEval = 0, this.geofenceDirty = false})
      : clusters = clusters ?? {},
        visits = visits ?? [],
        cards = cards ?? [];
  factory AutoPlacesState.fromJson(Map<String, dynamic> j) => AutoPlacesState(
        clusters: {
          for (final c in (j['clusters'] as List?) ?? const [])
            '${(c as Map)['id']}': PlaceCluster.fromJson(c.cast<String, dynamic>()),
        },
        visits: [for (final v in (j['visits'] as List?) ?? const []) Visit.fromJson((v as Map).cast<String, dynamic>())],
        cards: [for (final c in (j['cards'] as List?) ?? const []) PlaceCard.fromJson((c as Map).cast<String, dynamic>())],
        cursor: (j['cursor'] as num?)?.toInt() ?? 0,
        lastEval: (j['last_eval'] as num?)?.toInt() ?? 0,
        geofenceDirty: j['geo_dirty'] == true,
      );
  final Map<String, PlaceCluster> clusters;
  List<Visit> visits;
  final List<PlaceCard> cards;

  /// End of the last finished visit: samples after it are read next time.
  int cursor;
  int lastEval;

  /// Labels changed where the geofences could not be re-registered (background engine).
  bool geofenceDirty;

  PlaceCluster? labelled(String label) => clusters.values.where((c) => c.label == label).firstOrNull;

  Map<String, Object?> toJson() => {
        'clusters': [for (final c in clusters.values) c.toJson()],
        'visits': [for (final v in visits) v.toJson()],
        'cards': [for (final c in cards) c.toJson()],
        'cursor': cursor,
        'last_eval': lastEval,
        'geo_dirty': geofenceDirty,
      };
}

/// OSM / Geocoder results cached forever on the phone (per ~100 m cell), bounded.
class StoreGeoCache implements GeoCache {
  StoreGeoCache(this.store, {this.max = 3000});
  final LimaStore store;
  final int max;
  static const key = 'ap_geo';
  Map<String, dynamic>? _m;

  Future<Map<String, dynamic>> _load() async {
    if (_m != null) return _m!;
    try {
      final s = await store.read(key);
      _m = s == null ? {} : (jsonDecode(s) as Map).cast<String, dynamic>();
    } catch (_) {
      _m = {};
    }
    return _m!;
  }

  @override
  Future<GeoPlace?> get(String k) async {
    final v = (await _load())[k];
    return v is Map ? GeoPlace.fromJson(v.cast<String, dynamic>()) : null;
  }

  @override
  Future<void> put(String k, GeoPlace value) async {
    final m = await _load();
    m[k] = value.toJson();
    while (m.length > max) {
      m.remove(m.keys.first);
    }
    await store.write(key, jsonEncode(m));
  }
}

String labelName(String label) => switch (label) { 'HOME' => 'Nhà', 'WORK' => 'Nơi làm việc', 'SCHOOL' => 'Trường', _ => 'Nơi khác' };

/// Geofence place kinds (/v1/integrations/places).
String _intKind(String label) => const {'HOME', 'WORK', 'SCHOOL'}.contains(label) ? label : 'OTHER';

/// Runs the pipeline: native samples → stay points → places → labels → finished visits posted as check-ins.
class AutoPlacesService {
  AutoPlacesService({
    required this.api,
    required this.native,
    required this.geo,
    this.geofenceOn,
    this.registerGeofences,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final LimaApi api;
  final PlacesNative native;
  final NominatimClient geo;

  /// Geofence auto check-in is on: visits at a saved HOME / WORK / SCHOOL are then posted by the geofence instead.
  final Future<bool> Function()? geofenceOn;

  /// Re-registers the geofences after Home / Work changed (null in the background engine).
  final Future<void> Function()? registerGeofences;
  final DateTime Function() clock;

  static const _settingsKey = 'ap_settings';
  static const _stateKey = 'ap_state';

  LimaStore get store => api.store;

  Future<AutoPlacesSettings> settings() async {
    try {
      final s = await store.read(_settingsKey);
      return s == null ? const AutoPlacesSettings() : AutoPlacesSettings.fromJson((jsonDecode(s) as Map).cast());
    } catch (_) {
      return const AutoPlacesSettings();
    }
  }

  Future<void> saveSettings(AutoPlacesSettings s) => store.write(_settingsKey, jsonEncode(s.toJson()));

  /// Turns detection on / off. Permissions are asked by the UI (with a reason) before turning it on.
  Future<void> setEnabled(bool on) async {
    final s = await settings();
    await saveSettings(AutoPlacesSettings(enabled: on, precise: s.precise));
    await native.configure(enabled: on);
  }

  Future<void> setPrecise(bool on) async {
    final s = await settings();
    await saveSettings(AutoPlacesSettings(enabled: s.enabled, precise: on));
  }

  Future<AutoPlacesState> load() async {
    try {
      final s = await store.read(_stateKey);
      return s == null ? AutoPlacesState() : AutoPlacesState.fromJson((jsonDecode(s) as Map).cast());
    } catch (_) {
      return AutoPlacesState();
    }
  }

  Future<void> save(AutoPlacesState st) => store.write(_stateKey, jsonEncode(st.toJson()));

  /// "Xóa lịch sử vị trí trên máy": raw samples, visits and unlabelled places. Nhà / nơi làm / trường stay (the
  /// geofence check-ins rely on them); the check-ins already on the server are not touched.
  Future<void> wipeLocal() async {
    await native.wipe();
    final st = await load();
    st.clusters.removeWhere((_, c) => c.label == null);
    st.visits = [];
    st.cards.clear();
    st.cursor = clock().millisecondsSinceEpoch;
    await save(st);
  }

  /// One pass. Returns how many visits were posted. Never throws for network trouble (retried next pass).
  Future<int> process() async {
    final s = await settings();
    if (!s.enabled) return 0;
    final st = await load();
    final now = clock();
    final from = math.max(st.cursor + 1, now.subtract(const Duration(days: 7)).millisecondsSinceEpoch);
    final stays = detectStays(await native.samples(from));
    for (final stay in stays) {
      if (stay.open || stay.end <= st.cursor) continue;
      if (st.visits.any((v) => v.start < stay.end && stay.start < v.end)) continue;
      var c = nearestCluster(st.clusters.values, stay.lat, stay.lon);
      if (c == null) {
        final id = const Uuid().v4();
        c = st.clusters[id] = PlaceCluster(id: id, lat: stay.lat, lon: stay.lon);
      }
      c.absorb(stay);
      st.visits.add(Visit(id: visitId(stay.start, stay.lat, stay.lon), start: stay.start, end: stay.end, lat: stay.lat, lon: stay.lon, clusterId: c.id));
      st.cursor = math.max(st.cursor, stay.end);
    }
    await _lookupNames(st);
    await _evaluate(st, now);
    final sent = await _send(st, s, now);
    if (st.geofenceDirty && registerGeofences != null && await _geofenceOn()) {
      try {
        await registerGeofences!();
        st.geofenceDirty = false;
      } catch (_) {}
    }
    st.visits = pruneVisits(st.visits, now);
    st.cards.removeWhere((c) => now.millisecondsSinceEpoch - c.at > const Duration(days: 7).inMilliseconds || !st.clusters.containsKey(c.clusterId));
    await save(st);
    return sent;
  }

  Future<bool> _geofenceOn() async {
    try {
      return await geofenceOn?.call() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// OSM name + category (≤ 1 request / second, cached forever), Geocoder address as the fallback. At most 5 per pass.
  Future<void> _lookupNames(AutoPlacesState st) async {
    for (final c in st.clusters.values.where((c) => !c.looked).take(5)) {
      final g = await geo.lookup(c.lat, c.lon);
      String? addr;
      try {
        addr = await native.geocode(c.lat, c.lon);
      } catch (_) {}
      if (g == null && addr == null) continue; // offline: try again next pass
      c.name = g?.name;
      c.osmCategory = g?.category;
      c.osmType = g?.type;
      c.address = addr;
      c.looked = true;
    }
  }

  /// Weekly re-evaluation (daily while Nhà or nơi làm / trường is still unknown).
  Future<void> _evaluate(AutoPlacesState st, DateTime now) async {
    final since = now.millisecondsSinceEpoch - st.lastEval;
    final missing = st.labelled('HOME') == null || (st.labelled('WORK') == null && st.labelled('SCHOOL') == null);
    if (st.lastEval != 0 && since < const Duration(days: 7).inMilliseconds && !(missing && since >= const Duration(days: 1).inMilliseconds)) return;
    st.lastEval = now.millisecondsSinceEpoch;
    for (final p in proposeLabels(st.visits, st.clusters, now)) {
      switch (decideLabel(p, st.clusters)) {
        case LabelAction.autoApply:
          await applyLabel(st, p.clusterId, p.label, auto: true);
          _card(st, p, 'applied', now);
        case LabelAction.confirm:
          if (!st.cards.any((c) => c.clusterId == p.clusterId && c.label == p.label)) _card(st, p, 'confirm', now);
        case LabelAction.none:
          break;
      }
    }
  }

  void _card(AutoPlacesState st, LabelProposal p, String type, DateTime now) {
    st.cards.removeWhere((c) => c.label == p.label || c.clusterId == p.clusterId);
    st.cards.add(PlaceCard(id: const Uuid().v4(), clusterId: p.clusterId, label: p.label, type: type, at: now.millisecondsSinceEpoch));
  }

  ({double lat, double lon}) _coords(PlaceCluster c, bool precise) => precise ? (lat: c.lat, lon: c.lon) : (lat: round3(c.lat), lon: round3(c.lon));

  /// Finished visits → POST /life/checkins (idempotent ids). Not sent while the place name is still unknown (up to a
  /// day), nor when a geofence at that place already records the arrival.
  Future<int> _send(AutoPlacesState st, AutoPlacesSettings s, DateTime now) async {
    var n = 0;
    final geofence = await _geofenceOn();
    for (final v in st.visits.where((v) => !v.sent).take(30)) {
      final c = st.clusters[v.clusterId];
      if (c == null) {
        v.sent = true;
        continue;
      }
      if (geofence && c.intPlaceId != null) {
        v.sent = true;
        continue;
      }
      if (!c.looked && now.millisecondsSinceEpoch - v.end < const Duration(days: 1).inMilliseconds) continue;
      final at = _coords(c, s.precise);
      final name = c.label != null ? c.displayName : (c.name ?? c.address);
      try {
        await api.post('/life/checkins', {
          'id': v.id,
          'at': DateTime.fromMillisecondsSinceEpoch(v.start).toUtc().toIso8601String(),
          'lat': at.lat,
          'lon': at.lon,
          'precise': s.precise,
          'place_name': ?name,
          'place_type': c.serverType,
        });
        v.sent = true;
        n++;
      } on ApiException catch (e) {
        if (e.offline || e.serverTrouble || e.code == 'RATE_LIMITED' || e.signedOut) break; // retried next pass
        v.sent = true; // refused (validation): never retried forever
      }
    }
    return n;
  }

  /// Labels [clusterId] as HOME / WORK / SCHOOL: saved as a geofence place (so arrivals check in by themselves) and
  /// the memories place is renamed. A place already holding that slot hands it over (moved house, new job).
  Future<void> applyLabel(AutoPlacesState st, String clusterId, String label, {required bool auto}) async {
    final c = st.clusters[clusterId];
    if (c == null) return;
    final slot = label == 'HOME' ? const {'HOME'} : const {'WORK', 'SCHOOL'};
    final holder = st.clusters.values.where((x) => x.id != c.id && x.label != null && slot.contains(x.label)).firstOrNull;
    final intId = holder?.intPlaceId ?? c.intPlaceId ?? const Uuid().v4();
    if (holder != null) {
      holder.label = null;
      holder.labelAuto = false;
      holder.intPlaceId = null;
    }
    c.label = label;
    c.labelAuto = auto;
    c.rejected.remove(label);
    final s = await settings();
    final at = _coords(c, s.precise);
    try {
      await api.put('/integrations/places/$intId', {'name': labelName(label), 'kind': _intKind(label), 'lat': at.lat, 'lon': at.lon, 'radius_m': 150});
      c.intPlaceId = intId;
    } on ApiException {
      // offline: the label still applies on the phone; saved as a place next time it is changed
    }
    await _afterGeofenceChange(st);
    await _renameMemoriesPlace(c, labelName(label), label);
  }

  Future<void> _afterGeofenceChange(AutoPlacesState st) async {
    if (registerGeofences == null) {
      st.geofenceDirty = true;
      return;
    }
    if (await _geofenceOn()) {
      try {
        await registerGeofences!();
      } catch (_) {
        st.geofenceDirty = true;
      }
    }
  }

  /// "Không phải" / "Hoàn tác": the label goes away and is never proposed again for this place.
  Future<void> rejectLabel(AutoPlacesState st, String clusterId) async {
    final c = st.clusters[clusterId];
    if (c == null || c.label == null) return;
    final label = c.label!;
    c.rejected.add(label);
    c.label = null;
    c.labelAuto = false;
    final intId = c.intPlaceId;
    c.intPlaceId = null;
    if (intId != null) {
      try {
        await api.delete('/integrations/places/$intId');
      } on ApiException {
        // already gone / offline
      }
    }
    await _afterGeofenceChange(st);
    final back = c.name ?? c.address;
    await _renameMemoriesPlace(c, back, kindFromOsm(c.osmCategory, c.osmType));
  }

  /// Best-effort: the memories place (created from earlier visits under the OSM name) gets the new name / kind.
  Future<void> _renameMemoriesPlace(PlaceCluster c, String? name, String kind) async {
    try {
      final d = await api.get('/life/places', query: {'limit': '100', 'sort': 'visits', 'include_hidden': 'true'});
      final items = [for (final x in ((d as Map?)?['items'] as List?) ?? const []) (x as Map).cast<String, dynamic>()];
      Map<String, dynamic>? best;
      var bestD = 150.0;
      for (final p in items) {
        final dd = distanceM(c.lat, c.lon, (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble());
        if (dd <= bestD) {
          best = p;
          bestD = dd;
        }
      }
      if (best == null) return;
      await api.post('/life/places/${best['id']}', {'name': ?name, 'kind': kind, 'expected_version': best['version']}, queueOffline: false);
    } catch (_) {}
  }

  // ---- owner actions (Hôm nay cards, Cài đặt → Kết nối → Địa điểm)

  Future<void> confirmCard(String cardId) => _mutate((st) async {
        final card = st.cards.where((c) => c.id == cardId).firstOrNull;
        if (card == null) return;
        st.cards.remove(card);
        if (card.type == 'confirm') await applyLabel(st, card.clusterId, card.label, auto: false);
      });

  /// Hoàn tác (an auto-applied label) / Không phải (a proposal).
  Future<void> rejectCard(String cardId) => _mutate((st) async {
        final card = st.cards.where((c) => c.id == cardId).firstOrNull;
        if (card == null) return;
        st.cards.remove(card);
        final c = st.clusters[card.clusterId];
        if (c == null) return;
        if (card.type == 'applied' && c.label == card.label) {
          await rejectLabel(st, c.id);
        } else {
          c.rejected.add(card.label);
        }
      });

  Future<void> dismissCard(String cardId) => _mutate((st) async => st.cards.removeWhere((c) => c.id == cardId));

  /// "Đổi": the owner picks what this place is (null = "Nơi khác": just remove the label).
  Future<void> changeLabel(String clusterId, String? label) => _mutate((st) async {
        st.cards.removeWhere((c) => c.clusterId == clusterId);
        final c = st.clusters[clusterId];
        if (c == null) return;
        if (label == null) return rejectLabel(st, clusterId);
        if (c.label == label) return;
        await applyLabel(st, clusterId, label, auto: false);
      });

  Future<void> notThis(String clusterId) => _mutate((st) async {
        st.cards.removeWhere((c) => c.clusterId == clusterId);
        await rejectLabel(st, clusterId);
      });

  Future<void> _mutate(Future<void> Function(AutoPlacesState st) f) async {
    final st = await load();
    await f(st);
    await save(st);
  }
}
