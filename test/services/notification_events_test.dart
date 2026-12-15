import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/models/notification_opened.dart';
import 'package:pushfire_sdk/src/pushfire_sdk_impl.dart';
import 'package:pushfire_sdk/src/services/message_analytics_service.dart';
import 'package:pushfire_sdk/src/services/notification_events_service.dart';

import '../support/test_server.dart';

const _mid = 'pfm_b_6f1c2d3e-0000-4000-8000-000000000001';

/// Issue #22 (tap callback with the push link) and push receipts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late StreamController<RemoteMessage> onMessage;
  late StreamController<RemoteMessage> onOpened;
  late NotificationEventsService events;
  RemoteMessage? initial;
  var initialReads = 0;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = TestServer();
    onMessage = StreamController<RemoteMessage>.broadcast();
    onOpened = StreamController<RemoteMessage>.broadcast();
    initial = null;
    initialReads = 0;
    events = NotificationEventsService(
      MessageAnalyticsService(server.client,
          getDeviceId: () async => null, isIOS: false),
      onMessage: onMessage.stream,
      onMessageOpenedApp: onOpened.stream,
      getInitialMessage: () async {
        initialReads++;
        final message = initial;
        initial = null; // Firebase returns it once.
        return message;
      },
    );
  });

  tearDown(() => events.dispose());

  List<Map<String, dynamic>> sentEvents() => [
        for (final call in server.callsTo('track-message-events'))
          ...(call.data['events'] as List).cast<Map<String, dynamic>>(),
      ];

  // The fakes answer through microtasks, so draining the queue reaches a
  // quiet state with no wall-clock wait.
  Future<void> settle() => drainEventQueue();

  group('PushFireNotificationOpened', () {
    test('reads link, data and pf_mid', () {
      final opened = PushFireNotificationOpened.fromData(
          {'link': 'myapp://workout/42', 'pf_mid': _mid, 'screen': 'home'});
      expect(opened.link, 'myapp://workout/42');
      expect(opened.messageId, _mid);
      expect(opened.data['screen'], 'home');
    });

    test('no link, an empty link or a non-string link gives null', () {
      expect(PushFireNotificationOpened.fromData({}).link, isNull);
      expect(PushFireNotificationOpened.fromData({'link': '  '}).link, isNull);
      expect(PushFireNotificationOpened.fromData({'link': 42}).link, isNull);
    });
  });

  group('tap while in the background (onMessageOpenedApp)', () {
    test('emits link and data, and reports opened', () async {
      final received = <PushFireNotificationOpened>[];
      final sub = events.onNotificationOpened.listen(received.add);

      onOpened.add(const RemoteMessage(
          data: {'link': 'https://example.com/a', 'pf_mid': _mid}));
      await settle();

      expect(received.single.link, 'https://example.com/a');
      expect(received.single.data['pf_mid'], _mid);
      expect(sentEvents().single, containsPair('type', 'opened'));
      expect(sentEvents().single['messageId'], _mid);
      await sub.cancel();
    });

    test('a push from another sender is emitted but not reported', () async {
      final received = <PushFireNotificationOpened>[];
      final sub = events.onNotificationOpened.listen(received.add);
      onOpened.add(const RemoteMessage(data: {'link': 'myapp://x'}));
      await settle();
      expect(received.single.messageId, isNull);
      expect(server.calls, isEmpty);
      await sub.cancel();
    });
  });

  group('tap that started the app (read at initialize, decision 007)', () {
    test('start reads it once, reports opened, and emits it', () async {
      initial = const RemoteMessage(
          data: {'link': 'myapp://workout/42', 'pf_mid': _mid});
      final received = <PushFireNotificationOpened>[];
      final sub = events.onNotificationOpened.listen(received.add);

      await events.start();
      await settle();

      expect(initialReads, 1);
      expect(received.single.link, 'myapp://workout/42');
      expect(sentEvents().single, containsPair('type', 'opened'));
      expect(sentEvents().single['messageId'], _mid);
      await sub.cancel();
    });

    test('getInitialNotification after start: same value, no second receipt',
        () async {
      initial = const RemoteMessage(
          data: {'link': 'myapp://workout/42', 'pf_mid': _mid});

      await events.start();
      final first = await events.initialNotification();
      final second = await events.initialNotification();
      await events.reportOpened(const RemoteMessage(
          data: {'link': 'myapp://workout/42', 'pf_mid': _mid}));
      await settle();

      expect(first?.link, 'myapp://workout/42');
      expect(identical(first, second), isTrue);
      expect(initialReads, 1);
      expect(sentEvents(), hasLength(1));
    });

    test('a listener that subscribes after start still gets it, once',
        () async {
      initial = const RemoteMessage(
          data: {'link': 'myapp://workout/42', 'pf_mid': _mid});
      await events.start();
      await settle();

      final late = <PushFireNotificationOpened>[];
      final sub = events.onNotificationOpened.listen(late.add);
      await settle();
      expect(late.single.link, 'myapp://workout/42');

      // A second listener gets later taps only.
      final second = <PushFireNotificationOpened>[];
      final sub2 = events.onNotificationOpened.listen(second.add);
      onOpened.add(const RemoteMessage(data: {'link': 'myapp://later'}));
      await settle();
      expect(second.map((e) => e.link), ['myapp://later']);
      expect(late.map((e) => e.link), ['myapp://workout/42', 'myapp://later']);
      await sub.cancel();
      await sub2.cancel();
    });

    test('null when the app did not start from a tap', () async {
      final received = <PushFireNotificationOpened>[];
      final sub = events.onNotificationOpened.listen(received.add);
      await events.start();
      await settle();
      expect(await events.initialNotification(), isNull);
      expect(received, isEmpty);
      expect(server.calls, isEmpty);
      await sub.cancel();
    });

    test('a failing Firebase call gives null, not an error', () async {
      final failing = NotificationEventsService(
        MessageAnalyticsService(server.client,
            getDeviceId: () async => null, isIOS: false),
        onMessage: const Stream.empty(),
        onMessageOpenedApp: const Stream.empty(),
        getInitialMessage: () async => throw StateError('no Firebase'),
      );
      await failing.start();
      expect(await failing.initialNotification(), isNull);
      failing.dispose();
    });

    test('reportOpened for a message the app read itself is deduplicated',
        () async {
      const message = RemoteMessage(data: {'pf_mid': _mid});
      await events.reportOpened(message);
      await events.reportOpened(message);
      expect(sentEvents(), hasLength(1));
    });
  });

  group('delivered', () {
    test('a push in the foreground (onMessage) reports delivered, origin app',
        () async {
      onMessage.add(const RemoteMessage(data: {'pf_mid': _mid}));
      await settle();
      expect(
          sentEvents().single,
          allOf(containsPair('type', 'delivered'),
              containsPair('origin', 'app')));
    });

    test('403 feature_disabled stops sending for the session, no error',
        () async {
      server.script('track-message-events',
          apiError(403, 'feature_disabled', 'Push analytics is off'));
      onMessage.add(const RemoteMessage(data: {'pf_mid': _mid}));
      await settle();
      onMessage.add(const RemoteMessage(
          data: {'pf_mid': 'pfm_a_6f1c2d3e-0000-4000-8000-000000000002'}));
      onOpened.add(const RemoteMessage(data: {'pf_mid': _mid}));
      await settle();
      expect(server.callsTo('track-message-events'), hasLength(1));
    });
  });

  group('background handler', () {
    test('sends delivered with the stored device id and closes', () async {
      SharedPreferences.setMockInitialValues(
          {'pushfire_device_id': '6f1c2d3e-0000-4000-8000-0000000000aa'});
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        bodies.add((json.decode(req.body) as Map).cast<String, dynamic>());
        return http.Response('{"data":{"accepted":1}}', 200);
      });

      await PushFireSDKImpl.handleBackgroundMessage(
          const RemoteMessage(data: {'pf_mid': _mid}), testConfig,
          httpClient: client);

      final data = bodies.single['data'] as Map;
      expect(data['deviceId'], '6f1c2d3e-0000-4000-8000-0000000000aa');
      expect((data['events'] as List).single['type'], 'delivered');
    });

    test('a push without pf_mid sends nothing', () async {
      var requests = 0;
      await PushFireSDKImpl.handleBackgroundMessage(
          const RemoteMessage(data: {'other': 'x'}), testConfig,
          httpClient: MockClient((_) async {
        requests++;
        return http.Response('{}', 200);
      }));
      expect(requests, 0);
    });

    test('a failed send keeps the receipt for the next launch', () async {
      await PushFireSDKImpl.handleBackgroundMessage(
          const RemoteMessage(data: {'pf_mid': _mid}), testConfig,
          httpClient:
              MockClient((_) async => http.Response('{"error":"down"}', 503)));
      final prefs = await SharedPreferences.getInstance();
      final queue = json
          .decode(prefs.getString(MessageAnalyticsService.queueKey)!) as List;
      expect(queue.single['messageId'], _mid);
    });
  });
}
