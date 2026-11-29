import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lima/core/api.dart';
import 'package:lima/core/reminders.dart';

import 'support.dart';

void main() {
  const event = '11111111-1111-4111-8111-111111111111';
  final payload = LimaReminders.actionPayload(route: '/day/2026-11-29', event: event, title: 'Ăn tối', body: '18:30');

  test('the manifest declares the receivers scheduled reminders need', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    for (final r in ['ScheduledNotificationReceiver', 'ScheduledNotificationBootReceiver', 'ActionBroadcastReceiver']) {
      expect(m, contains('com.dexterous.flutterlocalnotifications.$r'));
    }
  });

  test('"Xong" marks the block done; a forged payload does nothing', () async {
    final sent = <http.Request>[];
    final api = LimaApi(FakeStore(), cache: MemCache(), base: 'https://api.test/v1', token: () => 't', client: MockClient((r) async {
      sent.add(r);
      return http.Response(jsonEncode({'data': {}}), 200, headers: {'content-type': 'application/json'});
    }));
    await LimaReminders.handleAction(api, LimaReminders.actionDone, '{"route":"/x","event":"../admin"}', 1);
    await LimaReminders.handleAction(api, LimaReminders.actionDone, '/day/2026-11-29', 1);
    expect(sent, isEmpty);
    await LimaReminders.handleAction(api, LimaReminders.actionDone, payload, 1);
    expect(sent.single.url.path, '/v1/life/events');
    expect(jsonDecode(sent.single.body), {'id': event, 'status': 'DONE'});
  });

  test('"Nhắc lại sau" keeps the reminder for 10 minutes without touching the calendar', () async {
    final store = FakeStore();
    final api = LimaApi(store, cache: MemCache(), base: 'https://api.test/v1', token: () => 't', client: MockClient((r) async => fail('nothing is sent')));
    final now = DateTime(2026, 11, 29, 18, 20);
    await LimaReminders.handleAction(api, LimaReminders.actionLater, payload, 7, now: now);
    final saved = (jsonDecode(store.m['reminders_later']!) as List).single as Map;
    expect(saved['id'], 7);
    expect(saved['at'], now.add(const Duration(minutes: 10)).millisecondsSinceEpoch);
  });
}
