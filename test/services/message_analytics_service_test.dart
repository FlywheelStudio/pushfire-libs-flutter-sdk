import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/config/pushfire_config.dart';
import 'package:pushfire_sdk/src/services/message_analytics_service.dart';

const _config = PushFireConfig(apiKey: 'k', baseUrl: 'http://test/');
const _endpoint = MessageAnalyticsService.endpoint;
const _queueKey = MessageAnalyticsService.queueKey;
const _capabilitiesKey = MessageAnalyticsService.reportedCapabilitiesKey;

/// A real [PushFireApiClient] over a [MockClient], so the 403 parsing under
/// test is the production code. Each request takes the next scripted response;
/// with none left, it answers 200.
class _Server {
  final bodies = <Map<String, dynamic>>[];
  final headers = <Map<String, String>>[];
  final paths = <String>[];
  final _script = <http.Response>[];
  Object? networkError;
  late final PushFireApiClient client;

  _Server() {
    client = PushFireApiClient(_config, httpClient: MockClient((req) async {
      paths.add(req.url.path.substring(1));
      headers.add(req.headers);
      bodies.add((json.decode(req.body) as Map).cast<String, dynamic>());
      if (networkError != null) throw networkError!;
      if (_script.isNotEmpty) return _script.removeAt(0);
      return http.Response(
          json.encode({
            'message': 'Events recorded',
            'data': {'accepted': 1, 'duplicate': 0, 'rejected': 0}
          }),
          200);
    }));
  }

  void script(http.Response response) => _script.add(response);

  Map<String, dynamic> data(int call) =>
      (bodies[call]['data'] as Map).cast<String, dynamic>();

  List<Map<String, dynamic>> events(int call) => (data(call)['events'] as List)
      .map((e) => (e as Map).cast<String, dynamic>())
      .toList();
}

http.Response _error(int status, String code, String message) => http.Response(
    json.encode({
      'error': message,
      'errors': [
        {'code': code, 'message': message}
      ]
    }),
    status);

Future<List<Map<String, dynamic>>> _storedQueue() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_queueKey);
  if (raw == null) return [];
  return (json.decode(raw) as List)
      .map((e) => (e as Map).cast<String, dynamic>())
      .toList();
}

String _queueOf(int count, {String type = 'opened'}) => json.encode([
      for (var i = 0; i < count; i++)
        {
          'messageId': 'pfm_b_$i',
          'type': type,
          'occurredAt': '2026-12-02T10:00:00.000Z',
          'origin': 'app',
        }
    ]);

void main() {
  late _Server server;
  String? deviceId;
  bool? extension;
  var detectCalls = 0;

  MessageAnalyticsService service({bool isIOS = false}) =>
      MessageAnalyticsService(
        server.client,
        getDeviceId: () async => deviceId,
        detectNotificationExtension: () async {
          detectCalls++;
          return extension;
        },
        isIOS: isIOS,
        clock: () => DateTime.utc(2026, 12, 2, 10, 0, 0, 123, 456),
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _Server();
    deviceId = null;
    extension = null;
    detectCalls = 0;
  });

  group('messageIdFrom', () {
    test('reads pf_mid from the data of a push', () {
      expect(
          MessageAnalyticsService.messageIdFrom(
              {'pf_mid': 'pfm_b_123', 'screen': 'home'}),
          'pfm_b_123');
    });

    test('trims the value', () {
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': ' pfm_a_1 '}),
          'pfm_a_1');
    });

    test('returns null for a push that is not from PushFire', () {
      expect(MessageAnalyticsService.messageIdFrom(null), isNull);
      expect(MessageAnalyticsService.messageIdFrom({}), isNull);
      expect(MessageAnalyticsService.messageIdFrom({'other': 'x'}), isNull);
    });

    test('returns null for a value that is not a usable string', () {
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': ''}), isNull);
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': '   '}), isNull);
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': 42}), isNull);
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': null}), isNull);
      expect(
          MessageAnalyticsService.messageIdFrom({'pf_mid': 'x' * 101}), isNull);
      expect(MessageAnalyticsService.messageIdFrom({'pf_mid': 'x' * 100}),
          'x' * 100);
    });
  });

  group('request', () {
    test('posts the contract body to track-message-events', () async {
      deviceId = 'dev-1';
      await service().recordOpened({'pf_mid': 'pfm_b_1'});

      expect(server.paths, [_endpoint]);
      expect(server.headers.single['authorization'], 'Bearer k');
      expect(server.data(0)['deviceId'], 'dev-1');
      expect(server.events(0), [
        {
          'messageId': 'pfm_b_1',
          'type': 'opened',
          'occurredAt': '2026-12-02T10:00:00.123Z',
          'origin': 'app',
        }
      ]);
      expect(await _storedQueue(), isEmpty);
    });

    test('reports delivered with origin app', () async {
      await service().recordDelivered({'pf_mid': 'pfm_w_9'});

      expect(server.events(0).single['type'], 'delivered');
      expect(server.events(0).single['origin'], 'app');
      expect(server.data(0).containsKey('deviceId'), isFalse);
      expect(server.data(0).containsKey('capabilities'), isFalse);
    });

    test('sends nothing for a push without pf_mid', () async {
      final s = service();
      await s.recordOpened({'screen': 'home'});
      await s.recordDelivered(null);

      expect(server.paths, isEmpty);
      expect(await _storedQueue(), isEmpty);
    });
  });

  group('queue', () {
    test('keeps one event per message and type', () async {
      server.networkError = Exception('offline');
      final s = service();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      await s.recordDelivered({'pf_mid': 'pfm_b_1'});
      await s.recordOpened({'pf_mid': 'pfm_b_2'});

      final queue = await _storedQueue();
      expect(queue.map((e) => '${e['type']} ${e['messageId']}'),
          ['opened pfm_b_1', 'delivered pfm_b_1', 'opened pfm_b_2']);
    });

    test('does not send an accepted event again in the same launch', () async {
      final s = service();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      await s.recordOpened({'pf_mid': 'pfm_b_1'});

      expect(server.paths.length, 1);
    });

    test('keeps the newest 200 events and drops the oldest', () async {
      server.networkError = Exception('offline');
      final s = service();
      for (var i = 0; i < 205; i++) {
        await s.record('pfm_b_$i', 'opened');
      }

      final queue = await _storedQueue();
      expect(queue.length, 200);
      expect(queue.first['messageId'], 'pfm_b_5');
      expect(queue.last['messageId'], 'pfm_b_204');
    });

    test('sends at most 100 events per call', () async {
      SharedPreferences.setMockInitialValues({_queueKey: _queueOf(150)});
      await service().flush();

      expect(server.events(0).length, 100);
      expect(server.events(1).length, 50);
      expect(server.events(0).first['messageId'], 'pfm_b_0');
      expect(server.events(1).first['messageId'], 'pfm_b_100');
      expect(await _storedQueue(), isEmpty);
    });

    test('drops a corrupt stored queue', () async {
      SharedPreferences.setMockInitialValues({_queueKey: '{not json'});
      final s = service();
      await s.flush();
      expect(server.paths, isEmpty);

      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      expect(server.events(0).single['messageId'], 'pfm_b_1');
    });

    test('an empty queue with no device makes no request', () async {
      await service().flush();
      expect(server.paths, isEmpty);
    });
  });

  group('403 feature_disabled', () {
    test('drops the queue and stops until the next launch', () async {
      SharedPreferences.setMockInitialValues({_queueKey: _queueOf(3)});
      server.script(_error(403, 'feature_disabled', 'Push analytics is off'));
      final s = service();

      await s.flush();
      expect(server.paths.length, 1);
      expect(await _storedQueue(), isEmpty);
      expect(s.isDisabled, isTrue);

      // No retry and no new event in this launch.
      await s.flush();
      await s.recordOpened({'pf_mid': 'pfm_b_new'});
      expect(server.paths.length, 1);
      expect(await _storedQueue(), isEmpty);

      // The next launch creates a new service, which sends again.
      final next = service();
      await next.recordOpened({'pf_mid': 'pfm_b_next'});
      expect(server.paths.length, 2);
    });

    test('stores the capability report: the server records it anyway',
        () async {
      deviceId = 'dev-1';
      server.script(_error(403, 'feature_disabled', 'Push analytics is off'));
      await service().flush();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_capabilitiesKey), isNotNull);

      // The next launch does not send the same report again.
      await service().flush();
      expect(server.paths.length, 1);
    });

    test('another 403 keeps the events', () async {
      SharedPreferences.setMockInitialValues({_queueKey: _queueOf(2)});
      server.script(_error(403, 'forbidden', 'No access'));
      final s = service();
      await s.flush();

      expect((await _storedQueue()).length, 2);
      expect(s.isDisabled, isFalse);
    });
  });

  group('retry', () {
    test('a server error keeps the events for the next flush', () async {
      server.script(_error(500, 'internal_error', 'Boom'));
      final s = service();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      expect((await _storedQueue()).length, 1);

      await s.flush();
      expect(server.paths.length, 2);
      expect(server.events(1).single['messageId'], 'pfm_b_1');
      expect(await _storedQueue(), isEmpty);
    });

    test('a network error keeps the events for the next launch', () async {
      server.networkError = Exception('offline');
      await service().recordDelivered({'pf_mid': 'pfm_a_1'});
      expect((await _storedQueue()).length, 1);

      server.networkError = null;
      await service().flush();
      expect(server.events(1).single['messageId'], 'pfm_a_1');
      expect(server.events(1).single['occurredAt'], '2026-12-02T10:00:00.123Z');
      expect(await _storedQueue(), isEmpty);
    });

    test('a failed send sends the new event with the old ones', () async {
      server.script(_error(503, 'unavailable', 'Down'));
      final s = service();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      await s.recordOpened({'pf_mid': 'pfm_b_2'});

      expect(
          server.events(1).map((e) => e['messageId']), ['pfm_b_1', 'pfm_b_2']);
    });

    test('record and flush do not throw when the request fails', () async {
      server.networkError = StateError('socket closed');
      final s = service();
      await expectLater(s.recordOpened({'pf_mid': 'pfm_b_1'}), completes);
      await expectLater(s.flush(), completes);
    });

    test('record and flush do not throw when the device lookup fails',
        () async {
      final s = MessageAnalyticsService(server.client,
          getDeviceId: () async => throw StateError('no storage'),
          isIOS: false);
      await expectLater(s.recordOpened({'pf_mid': 'pfm_b_1'}), completes);
      expect((await _storedQueue()).length, 1);
    });
  });

  group('capabilities', () {
    test('are not sent before the device is registered', () async {
      await service(isIOS: true).recordOpened({'pf_mid': 'pfm_b_1'});
      expect(server.data(0).containsKey('capabilities'), isFalse);
      expect(detectCalls, 0);
    });

    test('are sent once with the device id, with no event', () async {
      deviceId = 'dev-1';
      extension = false;
      final s = service(isIOS: true);

      await s.flush();
      expect(server.data(0), {
        'deviceId': 'dev-1',
        'capabilities': {'pushAnalytics': true, 'notificationExtension': false},
        'events': [],
      });

      await s.flush();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      expect(server.paths.length, 2);
      expect(server.data(1).containsKey('capabilities'), isFalse);
    });

    test('are not sent again at the next launch when unchanged', () async {
      deviceId = 'dev-1';
      extension = true;
      await service(isIOS: true).flush();
      await service(isIOS: true).flush();

      expect(server.paths.length, 1);
    });

    test('are sent again when the extension value changes', () async {
      deviceId = 'dev-1';
      extension = false;
      await service(isIOS: true).flush();

      extension = true; // the app update added the extension
      await service(isIOS: true).flush();

      expect(server.paths.length, 2);
      expect(server.data(1)['capabilities'],
          {'pushAnalytics': true, 'notificationExtension': true});
    });

    test('are sent again when the device id changes', () async {
      deviceId = 'dev-1';
      await service().flush();
      deviceId = 'dev-2';
      await service().flush();

      expect(server.paths.length, 2);
      expect(server.data(1)['deviceId'], 'dev-2');
    });

    test('are sent again after a failed send', () async {
      deviceId = 'dev-1';
      server.script(_error(500, 'internal_error', 'Boom'));
      final s = service();
      await s.flush();
      await s.flush();

      expect(server.paths.length, 2);
      expect(server.data(1)['capabilities'], {'pushAnalytics': true});
    });

    test('Android sends pushAnalytics only', () async {
      deviceId = 'dev-1';
      extension = true;
      await service(isIOS: false).flush();

      expect(server.data(0)['capabilities'], {'pushAnalytics': true});
      expect(detectCalls, 0);
    });

    test('iOS leaves notificationExtension out when detection fails', () async {
      deviceId = 'dev-1';
      extension = null;
      await service(isIOS: true).flush();

      expect(server.data(0)['capabilities'], {'pushAnalytics': true});
    });

    test('detects the extension once per launch', () async {
      deviceId = 'dev-1';
      extension = true;
      final s = service(isIOS: true);
      await s.flush();
      await s.recordOpened({'pf_mid': 'pfm_b_1'});
      await s.recordOpened({'pf_mid': 'pfm_b_2'});

      expect(detectCalls, 1);
    });
  });

  group('clear', () {
    test('removes the queue and the capability report', () async {
      deviceId = 'dev-1';
      final s = service();
      await s.flush();
      server.networkError = Exception('offline');
      await s.recordOpened({'pf_mid': 'pfm_b_1'});

      await s.clear();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_queueKey), isNull);
      expect(prefs.getString(_capabilitiesKey), isNull);
    });
  });
}
