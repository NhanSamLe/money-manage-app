import 'dart:math' as math;

import 'package:uuid/uuid.dart';

/// Automatic place detection (on the phone, pure Dart so it is unit-tested with synthetic traces).
///
/// 1. Stay points: raw samples within [StayRules.radiusM] of a running centroid for at least [StayRules.minStay] make a
///    visit (arrival, leave, centroid). One stray fix (GPS jitter) between two inside fixes is ignored.
/// 2. Clustering: visits within [clusterRadiusM] of a place's centroid belong to that place.
/// 3. Labels: HOME = most nights (00:00-05:00 presence) over at least 3 nights; WORK / SCHOOL = most weekday
///    08:00-18:00 dwell over at least 3 days, excluding HOME (SCHOOL when OSM says university / school / college).
///    Everything else gets its kind from the OSM category (FOOD, CAFE, SHOP, OTHER).
///
/// Raw samples never leave the phone. Only finished visits (stay >= 10 minutes), rounded to ~100 m, are sent.

class LocSample {
  const LocSample(this.t, this.lat, this.lon, [this.acc = 30]);

  /// Milliseconds since epoch.
  final int t;
  final double lat;
  final double lon;

  /// Horizontal accuracy in metres.
  final double acc;
}

class StayRules {
  const StayRules({this.radiusM = 100, this.minStay = const Duration(minutes: 10), this.maxAccuracyM = 250, this.outlierGap = const Duration(minutes: 20)});
  final double radiusM;
  final Duration minStay;

  /// Fixes less accurate than this are ignored (cell-tower fixes).
  final double maxAccuracyM;

  /// A single fix outside the radius is treated as jitter when the next fix (within this time) is back inside.
  final Duration outlierGap;
}

/// A detected stay. [open] = the owner may still be there (the trace ends inside it): not finished, not sent yet.
class StayPoint {
  StayPoint({required this.start, required this.end, required this.lat, required this.lon, required this.n, this.open = false});
  final int start;
  final int end;
  final double lat;
  final double lon;
  final int n;
  final bool open;
  Duration get duration => Duration(milliseconds: end - start);
}

const clusterRadiusM = 120.0;

/// Great-circle distance in metres.
double distanceM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1), dLon = rad(lon2 - lon1);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.sin(dLon / 2) * math.sin(dLon / 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(a)));
}

/// ~100 m: 3 decimals (what the server stores for a non-precise check-in).
double round3(double v) => (v * 1000).roundToDouble() / 1000;

class _Group {
  _Group(LocSample s)
      : start = s.t,
        end = s.t,
        lat = s.lat,
        lon = s.lon,
        n = 1;
  int start, end, n;
  double lat, lon;
  void add(LocSample s) {
    n++;
    lat += (s.lat - lat) / n;
    lon += (s.lon - lon) / n;
    end = s.t;
  }

  bool inside(LocSample s, double r) => distanceM(lat, lon, s.lat, s.lon) <= r;
}

/// Stay points of [samples] (any order). The last one is [StayPoint.open] when the trace ends inside it.
List<StayPoint> detectStays(List<LocSample> samples, {StayRules rules = const StayRules()}) {
  final s = samples.where((x) => x.acc <= rules.maxAccuracyM).toList()..sort((a, b) => a.t.compareTo(b.t));
  final out = <StayPoint>[];
  if (s.isEmpty) return out;
  void close(_Group g, {required bool open}) {
    if (g.n >= 2 && g.end - g.start >= rules.minStay.inMilliseconds) {
      out.add(StayPoint(start: g.start, end: g.end, lat: g.lat, lon: g.lon, n: g.n, open: open));
    }
  }

  var g = _Group(s.first);
  for (var i = 1; i < s.length; i++) {
    final p = s[i];
    if (g.inside(p, rules.radiusM)) {
      g.add(p);
      continue;
    }
    // Jitter: one stray fix, and the next one is back inside soon after.
    if (i + 1 < s.length && g.n >= 2 && g.inside(s[i + 1], rules.radiusM) && s[i + 1].t - p.t <= rules.outlierGap.inMilliseconds) continue;
    close(g, open: false);
    g = _Group(p);
  }
  close(g, open: true);
  return out;
}

/// Kinds the memories backend knows (lf_place.kind).
const placeKinds = ['HOME', 'WORK', 'SCHOOL', 'FOOD', 'CAFE', 'SHOP', 'OTHER'];

/// Kind from the OSM category / type of a place (Nominatim `category` + `type`).
String kindFromOsm(String? category, String? type) {
  final c = (category ?? '').toLowerCase(), t = (type ?? '').toLowerCase();
  if (const {'restaurant', 'fast_food', 'food_court', 'bbq'}.contains(t)) return 'FOOD';
  if (t == 'cafe' || t == 'coffee') return 'CAFE';
  if (c == 'shop' || const {'mall', 'supermarket', 'marketplace', 'department_store', 'convenience'}.contains(t)) return 'SHOP';
  if (isSchoolType(t)) return 'SCHOOL';
  return 'OTHER';
}

bool isSchoolType(String? type) => const {'university', 'school', 'college', 'kindergarten'}.contains((type ?? '').toLowerCase());

/// A place the phone learned (a cluster of visits). Stays on the phone (encrypted storage).
class PlaceCluster {
  PlaceCluster({
    required this.id,
    required this.lat,
    required this.lon,
    this.visits = 0,
    this.name,
    this.address,
    this.osmCategory,
    this.osmType,
    this.label,
    this.labelAuto = false,
    Set<String>? rejected,
    this.intPlaceId,
    this.looked = false,
  }) : rejected = rejected ?? {};

  factory PlaceCluster.fromJson(Map<String, dynamic> j) => PlaceCluster(
        id: '${j['id']}',
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        visits: (j['visits'] as num?)?.toInt() ?? 0,
        name: j['name'] as String?,
        address: j['address'] as String?,
        osmCategory: j['cat'] as String?,
        osmType: j['type'] as String?,
        label: j['label'] as String?,
        labelAuto: j['auto'] == true,
        rejected: {for (final x in (j['rejected'] as List?) ?? const []) '$x'},
        intPlaceId: j['int_id'] as String?,
        looked: j['looked'] == true,
      );

  final String id;
  double lat;
  double lon;
  int visits;

  /// OSM name (or the Geocoder address when OSM has none).
  String? name;
  String? address;
  String? osmCategory;
  String? osmType;

  /// HOME | WORK | SCHOOL once labelled.
  String? label;

  /// Labelled automatically (high confidence) rather than confirmed by the owner.
  bool labelAuto;

  /// Labels the owner said "Không phải" to: never proposed again for this place.
  final Set<String> rejected;

  /// The geofence place (/v1/integrations/places) saved for HOME / WORK / SCHOOL.
  String? intPlaceId;

  /// Name lookup done (OSM / Geocoder), successful or not.
  bool looked;

  String get kind => label ?? kindFromOsm(osmCategory, osmType);

  /// Name shown in lists and sent with visits.
  String get displayName => switch (label) {
        'HOME' => 'Nhà',
        'WORK' => 'Nơi làm việc',
        'SCHOOL' => 'Trường',
        _ => name ?? address ?? 'Nơi chưa rõ tên',
      };

  /// check-in `place_type`: lets the memories backend pick the same kind (pf_private.mem_kind).
  String get serverType {
    switch (label) {
      case 'HOME':
        return 'home';
      case 'WORK':
        return 'office';
      case 'SCHOOL':
        return 'school';
    }
    final t = [osmCategory, osmType].whereType<String>().join(':');
    final s = t.isEmpty ? 'auto' : t;
    return s.length > 40 ? s.substring(0, 40) : s;
  }

  void absorb(StayPoint v) {
    visits++;
    lat += (v.lat - lat) / visits;
    lon += (v.lon - lon) / visits;
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'lat': lat,
        'lon': lon,
        'visits': visits,
        'name': ?name,
        'address': ?address,
        'cat': ?osmCategory,
        'type': ?osmType,
        'label': ?label,
        'auto': labelAuto,
        'rejected': rejected.toList(),
        'int_id': ?intPlaceId,
        'looked': looked,
      };
}

/// The nearest cluster within [clusterRadiusM], else null.
PlaceCluster? nearestCluster(Iterable<PlaceCluster> clusters, double lat, double lon, {double radiusM = clusterRadiusM}) {
  PlaceCluster? best;
  var bestD = double.infinity;
  for (final c in clusters) {
    final d = distanceM(c.lat, c.lon, lat, lon);
    if (d <= radiusM && d < bestD) {
      best = c;
      bestD = d;
    }
  }
  return best;
}

/// A finished visit kept on the phone (for labelling); [sent] once posted as a check-in.
class Visit {
  Visit({required this.id, required this.start, required this.end, required this.lat, required this.lon, required this.clusterId, this.sent = false});
  factory Visit.fromJson(Map<String, dynamic> j) => Visit(
        id: '${j['id']}',
        start: (j['s'] as num).toInt(),
        end: (j['e'] as num).toInt(),
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        clusterId: '${j['c']}',
        sent: j['sent'] == true,
      );
  final String id;
  final int start;
  final int end;
  final double lat;
  final double lon;
  String clusterId;
  bool sent;
  Map<String, Object?> toJson() => {'id': id, 's': start, 'e': end, 'lat': lat, 'lon': lon, 'c': clusterId, 'sent': sent};
}

/// Deterministic UUID (v5) for a visit: the same visit always gets the same id, so re-posting the check-in is
/// idempotent on the server.
String visitId(int start, double lat, double lon) => const Uuid().v5(Namespace.url.value, 'lima:visit:$start:${round3(lat)}:${round3(lon)}');

enum Confidence { medium, high }

class LabelProposal {
  const LabelProposal(this.clusterId, this.label, this.confidence, this.evidenceDays);
  final String clusterId;
  final String label; // HOME | WORK | SCHOOL
  final Confidence confidence;

  /// Nights (HOME) or weekdays (WORK / SCHOOL) seen there.
  final int evidenceDays;
  @override
  String toString() => '$label@$clusterId(${confidence.name},$evidenceDays)';
}

int _overlapMin(int s, int e, DateTime a, DateTime b) {
  final lo = math.max(s, a.millisecondsSinceEpoch), hi = math.min(e, b.millisecondsSinceEpoch);
  return hi > lo ? (hi - lo) ~/ 60000 : 0;
}

/// Local days between two instants (inclusive), as midnight DateTimes.
Iterable<DateTime> _days(int s, int e) sync* {
  final a = DateTime.fromMillisecondsSinceEpoch(s), b = DateTime.fromMillisecondsSinceEpoch(e);
  var d = DateTime(a.year, a.month, a.day);
  final last = DateTime(b.year, b.month, b.day);
  var guard = 0;
  while (!d.isAfter(last) && guard++ < 400) {
    yield d;
    d = DateTime(d.year, d.month, d.day + 1);
  }
}

/// Label proposals from the visits of the last [window] (recent evidence wins, so a move is noticed).
///
/// HOME: the place with the most nights (>= 60 minutes between 00:00 and 05:00), at least 3; high confidence from 5
/// nights and 70 % of the nights seen. WORK / SCHOOL: the place with the most weekday 08:00-18:00 dwell, at least 3
/// days with >= 60 minutes, excluding HOME; high from 5 days and 60 % of that dwell. SCHOOL when OSM says so.
List<LabelProposal> proposeLabels(List<Visit> visits, Map<String, PlaceCluster> clusters, DateTime now, {Duration window = const Duration(days: 28)}) {
  final from = now.subtract(window).millisecondsSinceEpoch;
  final nights = <String, Set<DateTime>>{};
  final allNights = <DateTime>{};
  final dwellDays = <String, Set<DateTime>>{};
  final dwell = <String, int>{};
  for (final v in visits) {
    if (v.end < from || !clusters.containsKey(v.clusterId)) continue;
    for (final d in _days(v.start, v.end)) {
      if (_overlapMin(v.start, v.end, d, DateTime(d.year, d.month, d.day, 5)) >= 60) {
        nights.putIfAbsent(v.clusterId, () => {}).add(d);
        allNights.add(d);
      }
      if (d.weekday <= DateTime.friday) {
        final m = _overlapMin(v.start, v.end, DateTime(d.year, d.month, d.day, 8), DateTime(d.year, d.month, d.day, 18));
        if (m > 0) {
          dwell[v.clusterId] = (dwell[v.clusterId] ?? 0) + m;
          if (m >= 60) dwellDays.putIfAbsent(v.clusterId, () => {}).add(d);
        }
      }
    }
  }
  final out = <LabelProposal>[];
  String? home;
  final byNights = nights.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
  if (byNights.isNotEmpty && byNights.first.value.length >= 3) {
    final n = byNights.first.value.length;
    home = byNights.first.key;
    final high = n >= 5 && n / allNights.length >= .7;
    out.add(LabelProposal(home, 'HOME', high ? Confidence.high : Confidence.medium, n));
  }
  final currentHome = clusters.values.where((c) => c.label == 'HOME').map((c) => c.id).toSet();
  final work = dwell.entries.where((e) => e.key != home && !currentHome.contains(e.key) && (dwellDays[e.key]?.length ?? 0) >= 3).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  if (work.isNotEmpty) {
    final w = work.first;
    final days = dwellDays[w.key]!.length;
    final total = dwell.entries.where((e) => e.key != home && !currentHome.contains(e.key)).fold<int>(0, (s, e) => s + e.value);
    final high = days >= 5 && w.value / total >= .6;
    final c = clusters[w.key]!;
    out.add(LabelProposal(w.key, isSchoolType(c.osmType) ? 'SCHOOL' : 'WORK', high ? Confidence.high : Confidence.medium, days));
  }
  return out;
}

/// What to do with a proposal given the places already labelled.
enum LabelAction { none, autoApply, confirm }

/// HOME and WORK / SCHOOL are one slot each. High confidence on an empty slot → apply (with Undo); medium → ask.
/// A different place winning an already-filled slot (moved house, new job) → ask, one tap. Rejected → never again.
LabelAction decideLabel(LabelProposal p, Map<String, PlaceCluster> clusters) {
  final c = clusters[p.clusterId];
  if (c == null || c.rejected.contains(p.label)) return LabelAction.none;
  final slot = p.label == 'HOME' ? const {'HOME'} : const {'WORK', 'SCHOOL'};
  if (c.label != null && slot.contains(c.label)) return LabelAction.none; // already that
  if (c.label != null) return LabelAction.none; // labelled as something else (the owner decided)
  final holder = clusters.values.where((x) => x.label != null && slot.contains(x.label)).firstOrNull;
  if (holder != null) return LabelAction.confirm;
  return p.confidence == Confidence.high ? LabelAction.autoApply : LabelAction.confirm;
}

/// Visits older than [keep] are dropped (the clusters keep their counts). Raw samples are pruned natively after 7 days.
List<Visit> pruneVisits(List<Visit> visits, DateTime now, {Duration keep = const Duration(days: 90), int max = 1500}) {
  final from = now.subtract(keep).millisecondsSinceEpoch;
  final kept = visits.where((v) => v.end >= from).toList()..sort((a, b) => a.start.compareTo(b.start));
  return kept.length > max ? kept.sublist(kept.length - max) : kept;
}

/// The local days whose raw-sample files are older than [keepDays] (today counts as day 1). Mirrors the native prune
/// (LocStore.expired) so both are tested with the same rule.
bool sampleDayExpired(DateTime day, DateTime now, {int keepDays = 7}) {
  final today = DateTime(now.year, now.month, now.day);
  return DateTime(day.year, day.month, day.day).isBefore(DateTime(today.year, today.month, today.day - (keepDays - 1)));
}
