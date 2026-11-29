import 'integrations_api.dart';
import 'native_bridge.dart';

/// Geofence auto check-in. Places live on the server (max 20); the phone registers them with Android's geofencing
/// (needs location "always" - asked only when the owner turns this on). Transitions are queued natively (encrypted) and
/// posted here; the server turns a first ENTER into a LiMa check-in. Turning it off removes the geofences, the queue and
/// the server's place events.
class GeofenceSync {
  GeofenceSync(this.api, this.native);
  final IntegrationsApi api;
  final IntegrationsNative native;

  static const kinds = {'HOME': 'Nhà', 'WORK': 'Nơi làm việc', 'SCHOOL': 'Trường', 'OTHER': 'Khác'};

  /// Registers every place. Returns false (nothing registered) without location "always".
  Future<bool> register() async {
    if (!await native.locationAlways()) return false;
    final places = await api.places();
    await native.setGeofences([for (final p in places) p.toNative()]);
    return true;
  }

  /// Posts queued transitions; each carries its own id so a retry never creates a second check-in.
  Future<int> drain() async {
    var n = 0;
    for (final e in await native.drainGeofence()) {
      final kind = '${e['kind']}';
      final placeId = '${e['placeId']}';
      final id = '${e['id']}';
      if ((kind != 'ENTER' && kind != 'EXIT') || placeId.isEmpty || id.isEmpty) continue;
      await api.placeEvent(id: id, placeId: placeId, kind: kind, at: DateTime.fromMillisecondsSinceEpoch((e['at'] as num?)?.toInt() ?? 0));
      n++;
    }
    return n;
  }

  Future<void> disable() async {
    await native.clearGeofences();
    await native.wipe('geofence');
    await api.setEnabled(IntKind.geofence, false);
  }
}
