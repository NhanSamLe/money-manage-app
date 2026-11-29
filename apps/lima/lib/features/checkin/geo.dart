import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

/// What OSM knows about a point: its name (or a short address) and its category / type (amenity:cafe, shop:mall...).
class GeoPlace {
  const GeoPlace({this.name, this.category, this.type});
  factory GeoPlace.fromJson(Map<String, dynamic> j) => GeoPlace(name: j['n'] as String?, category: j['c'] as String?, type: j['t'] as String?);
  final String? name;
  final String? category;
  final String? type;
  Map<String, Object?> toJson() => {'n': ?name, 'c': ?category, 't': ?type};
}

/// Persistent cache for reverse-geocoding results (kept forever on the phone, keyed per ~100 m cell).
abstract class GeoCache {
  Future<GeoPlace?> get(String key);
  Future<void> put(String key, GeoPlace value);
}

/// Free reverse geocoding with OpenStreetMap Nominatim, following its usage policy: at most 1 request per second,
/// an identifying User-Agent without personal data, results cached (rounded to ~100 m), no bulk use.
/// Names shown from it carry the attribution "© OpenStreetMap contributors".
class NominatimClient {
  NominatimClient({http.Client? client, DateTime Function()? clock, Future<void> Function(Duration)? sleep, this.cache})
      : _http = client ?? http.Client(),
        _clock = clock ?? DateTime.now,
        _sleep = sleep ?? Future<void>.delayed;
  final http.Client _http;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;

  /// Optional persistent cache (on-device, encrypted storage); the in-memory one always applies.
  final GeoCache? cache;
  static const userAgent = 'LiMa/1.0 (personal app)';
  static const attribution = '© OpenStreetMap contributors';
  static const minGap = Duration(seconds: 1);
  final _mem = <String, GeoPlace?>{};
  DateTime? _last;
  Future<void> _chain = Future.value();

  static String cacheKey(double lat, double lon) => '${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';

  /// Place name or null (offline, rate-limited, nothing found). Never throws.
  Future<String?> reverse(double lat, double lon) async => (await lookup(lat, lon))?.name;

  /// Name + OSM category / type, or null (offline, nothing found). Never throws. Requests are serialized and spaced
  /// at least [minGap] apart; a cached cell never hits the network again.
  Future<GeoPlace?> lookup(double lat, double lon) {
    final key = cacheKey(lat, lon);
    if (_mem.containsKey(key)) return Future.value(_mem[key]);
    final c = Completer<GeoPlace?>();
    _chain = _chain.then((_) async {
      try {
        if (_mem.containsKey(key)) return c.complete(_mem[key]);
        final stored = await cache?.get(key);
        if (stored != null) {
          _mem[key] = stored;
          return c.complete(stored);
        }
        final now = _clock();
        if (_last != null) {
          final wait = minGap - now.difference(_last!);
          if (wait > Duration.zero) await _sleep(wait);
        }
        _last = _clock();
        final r = await _http.get(
          Uri.https('nominatim.openstreetmap.org', '/reverse', {'format': 'jsonv2', 'lat': lat.toStringAsFixed(5), 'lon': lon.toStringAsFixed(5), 'zoom': '18', 'accept-language': 'vi'}),
          headers: {'User-Agent': userAgent},
        ).timeout(const Duration(seconds: 8));
        if (r.statusCode != 200) return c.complete(null); // 429 / 5xx: not cached, tried again later
        final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
        final a = (j['address'] as Map?) ?? const {};
        String? name = (j['name'] as String?)?.trim().isNotEmpty == true
            ? (j['name'] as String).trim()
            : [a['road'], a['suburb'] ?? a['quarter'], a['city'] ?? a['town'] ?? a['county']].whereType<String>().join(', ');
        if (name.isEmpty) name = null;
        if (name != null && name.length > 160) name = name.substring(0, 160);
        final place = GeoPlace(name: name, category: j['category'] as String?, type: j['type'] as String?);
        _mem[key] = place;
        await cache?.put(key, place);
        c.complete(place);
      } catch (_) {
        if (!c.isCompleted) c.complete(null);
      }
    });
    return c.future;
  }
}

/// Location source (fake in tests).
abstract class LocationSource {
  /// Asks permission with the app's explanation already shown; null when denied / unavailable.
  Future<({double lat, double lon})?> current();
}

class DeviceLocation implements LocationSource {
  @override
  Future<({double lat, double lon})?> current() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
      final pos = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 15)));
      return (lat: pos.latitude, lon: pos.longitude);
    } catch (_) {
      return null;
    }
  }
}
