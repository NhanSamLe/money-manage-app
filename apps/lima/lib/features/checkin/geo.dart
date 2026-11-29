import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

/// Free reverse geocoding with OpenStreetMap Nominatim, following its usage policy: at most 1 request per second,
/// an identifying User-Agent without personal data, results cached (rounded to ~100 m), no bulk use.
class NominatimClient {
  NominatimClient({http.Client? client, DateTime Function()? clock, Future<void> Function(Duration)? sleep})
      : _http = client ?? http.Client(),
        _clock = clock ?? DateTime.now,
        _sleep = sleep ?? Future<void>.delayed;
  final http.Client _http;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _sleep;
  static const userAgent = 'LiMa/1.0 (personal life manager app)';
  static const minGap = Duration(seconds: 1);
  final _cache = <String, String?>{};
  DateTime? _last;
  Future<void> _chain = Future.value();

  static String cacheKey(double lat, double lon) => '${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';

  /// Place name or null (offline, rate-limited, nothing found). Never throws.
  Future<String?> reverse(double lat, double lon) {
    final key = cacheKey(lat, lon);
    if (_cache.containsKey(key)) return Future.value(_cache[key]);
    final c = Completer<String?>();
    _chain = _chain.then((_) async {
      if (_cache.containsKey(key)) return c.complete(_cache[key]);
      final now = _clock();
      if (_last != null) {
        final wait = minGap - now.difference(_last!);
        if (wait > Duration.zero) await _sleep(wait);
      }
      _last = _clock();
      try {
        final r = await _http.get(
          Uri.https('nominatim.openstreetmap.org', '/reverse', {'format': 'jsonv2', 'lat': lat.toStringAsFixed(5), 'lon': lon.toStringAsFixed(5), 'zoom': '18', 'accept-language': 'vi'}),
          headers: {'User-Agent': userAgent},
        ).timeout(const Duration(seconds: 8));
        String? name;
        if (r.statusCode == 200) {
          final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
          final a = (j['address'] as Map?) ?? const {};
          name = (j['name'] as String?)?.trim().isNotEmpty == true
              ? j['name'] as String
              : [a['road'], a['suburb'] ?? a['quarter'], a['city'] ?? a['town'] ?? a['county']].whereType<String>().join(', ');
          if (name.isEmpty) name = null;
        }
        _cache[key] = name;
        c.complete(name);
      } catch (_) {
        c.complete(null);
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
