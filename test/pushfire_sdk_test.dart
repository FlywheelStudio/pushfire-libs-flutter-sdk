import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/pushfire_sdk.dart';
import 'package:pushfire_sdk/src/pushfire_sdk_impl.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/message_analytics_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';

import 'support/test_server.dart';

const _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _mid = 'pfm_b_6f1c2d3e-0000-4000-8000-000000000001';
const _mid2 = 'pfm_b_6f1c2d3e-0000-4000-8000-000000000002';

final _t0 = DateTime.utc(2026, 12, 8, 12);

/// The public [PushFireSDK] facade on the real SDK wiring (listeners,
/// lifecycle observer, event streams), with fakes for Firebase and the API.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late MemorySecureStore secure;
  late DeviceService devices;
  late SubscriberService subscribers;
  late StreamController<String> tokenRefresh;
  late StreamController<RemoteMessage> onMessage;
  late String fcmToken;
  late DateTime now;
  late List<void> loggedOut;

  PushFireSDK sdk() => PushFireSDK.instance;

  /// Starts the SDK the way `initialize` does, on [server] and [secure].
  /// SharedPreferences and [secure] keep what an earlier start left, as on a
  /// real device.
  Future<void> start() async {
    devices = DeviceService(
      server.client,
      testConfig,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => testDeviceInfo,
      getFcmTokenOverride: () async => fcmToken,
      getTimezoneOverride: () async => 'Europe/Berlin',
      clock: () => now,
      recoveryDelay: Duration.zero,
    );
    subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    tokenRefresh = StreamController<String>.broadcast();
    onMessage = StreamController<RemoteMessage>.broadcast();
    await PushFireSDKImpl.initializeForTesting(
      testConfig,
      apiClient: server.client,
      deviceService: devices,
      subscriberService: subscribers,
      onMessage: onMessage.stream,
      onTokenRefresh: tokenRefresh.stream,
    );
    loggedOut = [];
    sdk().onSubscriberLoggedOut.listen(loggedOut.add);
    // Initialize leaves the receipt flush and the pending-logout retry
    // running. Let them finish.
    await drainEventQueue();
  }

  /// Simulates the app coming back to the foreground through the binding,
  /// the way the platform reports it.
  void resume() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  List<Map<String, dynamic>> sentEvents() => [
        for (final call in server.callsTo('track-message-events'))
          ...(call.data['events'] as List).cast<Map<String, dynamic>>(),
      ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = TestServer();
    secure = MemorySecureStore();
    fcmToken = 'fcm-token-0123456789-abcdefghij-0123456789';
    now = _t0;
  });

  tearDown(PushFireSDK.dispose);

  group('initialize', () {
    test('registers the device and reports its capabilities', () async {
      await start();

      expect(PushFireSDK.isInitialized, isTrue);
      expect(
          server.callsTo('register-device').single.data['fcmToken'], fcmToken);
      expect(await sdk().getDeviceId(), 'dev-new');
      expect(sdk().currentDevice?.id, 'dev-new');
      final report = server.callsTo('track-message-events').single.data;
      expect(report['deviceId'], 'dev-new');
      expect(report['capabilities'], {'pushAnalytics': true});
    });

    test('calls before initialize throw PushFireNotInitializedException',
        () async {
      expect(() => sdk().getDeviceId(),
          throwsA(isA<PushFireNotInitializedException>()));
      // The notification helpers never throw, before initialize too.
      await sdk().handleNotificationOpened(
          const RemoteMessage(data: {'pf_mid': _mid}));
      expect(await sdk().getInitialNotification(), isNull);
      expect(server.calls, isEmpty);
    });
  });

  group('onSubscriberLoggedOut', () {
    test('emits once on logout, not on login', () async {
      await start();
      final loggedIn = <Subscriber>[];
      sdk().onSubscriberLoggedIn.listen(loggedIn.add);

      await sdk().loginSubscriber(externalId: 'user-1');
      await drainEventQueue();
      expect(loggedIn.single.id, 'sub-1');
      expect(loggedOut, isEmpty);

      await sdk().logoutSubscriber();
      await drainEventQueue();
      expect(loggedOut, hasLength(1));
      expect(await sdk().getCurrentSubscriber(), isNull);
    });

    test('emits when the logout request fails, and the error still throws',
        () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1');
      server.script('logout-subscriber', apiError(503, 'unavailable'));

      await expectLater(
          sdk().logoutSubscriber(), throwsA(isA<PushFireApiException>()));
      await drainEventQueue();

      expect(loggedOut, hasLength(1));
      expect(await sdk().isSubscriberLoggedIn(), isFalse);
    });

    test('emits when the server moves the device to another subscriber',
        () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1');

      // The daily re-register answers with another subscriber.
      server.defaultBody = (endpoint) => endpoint == 'register-device'
          ? {'deviceId': 'dev-new', 'subscriberId': 'sub-other'}
          : {'success': true};
      now = _t0.add(const Duration(hours: 25));
      await devices.registerDevice();
      await drainEventQueue();

      expect(loggedOut, hasLength(1));
      expect(await sdk().getCurrentSubscriber(), isNull);
    });

    test('does not emit when the server confirms the cached subscriber',
        () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1');

      server.defaultBody = (endpoint) => endpoint == 'register-device'
          ? {'deviceId': 'dev-new', 'subscriberId': 'sub-1'}
          : {'success': true};
      now = _t0.add(const Duration(hours: 25));
      await devices.registerDevice();
      await drainEventQueue();

      expect(loggedOut, isEmpty);
      expect((await sdk().getCurrentSubscriber())?.id, 'sub-1');
    });

    test('reset while logged in emits once', () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1');

      await sdk().reset();
      await drainEventQueue();

      expect(loggedOut, hasLength(1));
    });
  });

  group('identity hash', () {
    test('reset clears it: the next login sends no hash', () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1', identityHash: _hash);
      expect(secure.values, contains(IdentityHashStore.storageKey));

      await sdk().reset();

      expect(secure.values, isNot(contains(IdentityHashStore.storageKey)));
      expect(await subscribers.currentIdentityHash(), isNull);

      // Reset cleared the device too: register again, then log in.
      await devices.registerDevice();
      await sdk().loginSubscriber(externalId: 'user-1');
      expect(server.callsTo('login-subscriber').last.identityHash, isNull);
    });

    test('a server move clears it, and nothing logs in again with it',
        () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1', identityHash: _hash);

      server.defaultBody = (endpoint) => switch (endpoint) {
            'register-device' => {
                'deviceId': 'dev-other',
                'subscriberId': 'sub-other'
              },
            'login-subscriber' => {'id': 'sub-1'},
            _ => {'success': true},
          };
      now = _t0.add(const Duration(hours: 25));
      await devices.registerDevice();
      await drainEventQueue();
      final afterMove = server.calls.length;

      expect(secure.values, isNot(contains(IdentityHashStore.storageKey)));
      expect(await subscribers.currentIdentityHash(), isNull);

      // A token change whose new token another device has (decision 006)
      // must not log the old subscriber in again either.
      server.script('update-device', apiError(409, 'device_token_exists'));
      fcmToken = 'fcm-token-rotated-0123456789-abcdefghij';
      tokenRefresh.add(fcmToken);
      await server.waitForCall('logout-subscriber');
      await drainEventQueue();
      // A resume does nothing with it either.
      resume();
      await drainEventQueue();

      final later = server.calls.skip(afterMove).toList();
      expect(later.where((c) => c.endpoint == 'login-subscriber'), isEmpty);
      expect(later.map((c) => c.identityHash), everyElement(isNull));

      // The app's own login without a hash sends none.
      await sdk().loginSubscriber(externalId: 'user-1');
      expect(server.callsTo('login-subscriber').last.identityHash, isNull);
    });
  });

  group('pending logout', () {
    test('a failed logout is sent again, with its hash, at the next start',
        () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1', identityHash: _hash);
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(sdk().logoutSubscriber(), throwsA(anything));
      expect(await subscribers.pendingLogout(), isNotNull);
      PushFireSDK.dispose();

      // The next launch: a new process, same storage.
      server = TestServer();
      await start();
      await server.waitForCall('logout-subscriber');
      await subscribers.retryPendingLogout();

      final retried = server.callsTo('logout-subscriber').single;
      expect(retried.data, {'deviceId': 'dev-new', 'subscriberId': 'sub-1'});
      expect(retried.identityHash, _hash);
      expect(await subscribers.pendingLogout(), isNull);
      expect(
          secure.values, isNot(contains(SubscriberService.pendingLogoutKey)));
    });

    test('a failed logout is sent again on the next resume', () async {
      await start();
      await sdk().loginSubscriber(externalId: 'user-1');
      server.script('logout-subscriber', apiError(429, 'rate_limited'));
      await expectLater(sdk().logoutSubscriber(), throwsA(anything));

      resume();
      await server.waitForCall('logout-subscriber', count: 2);
      await subscribers.retryPendingLogout();
      resume();
      await drainEventQueue();

      expect(await subscribers.pendingLogout(), isNull);
      // The failed call and one resend: a confirmed logout is not sent again.
      expect(server.callsTo('logout-subscriber'), hasLength(2));
    });
  });

  group('push receipts', () {
    test('handleNotificationOpened reports opened once, with the device',
        () async {
      await start();
      const message = RemoteMessage(data: {'pf_mid': _mid});

      await sdk().handleNotificationOpened(message);
      await sdk().handleNotificationOpened(message);
      await sdk()
          .handleNotificationOpened(const RemoteMessage(data: {'x': 'y'}));

      final event = sentEvents().single;
      expect(event['type'], 'opened');
      expect(event['messageId'], _mid);
      expect(server.callsTo('track-message-events').last.data['deviceId'],
          'dev-new');
    });

    test('a receipt that failed to send goes out on the next resume', () async {
      await start();
      server.script('track-message-events', apiError(503, 'unavailable'));
      await sdk().handleNotificationOpened(
          const RemoteMessage(data: {'pf_mid': _mid}));
      await drainEventQueue();
      final before = server.callsTo('track-message-events').length;
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(MessageAnalyticsService.queueKey), contains(_mid));

      resume();
      await server.waitForCall('track-message-events', count: before + 1);
      await drainEventQueue();

      final resent = server.callsTo('track-message-events').last.data;
      expect((resent['events'] as List).single['messageId'], _mid);
      expect(prefs.getString(MessageAnalyticsService.queueKey), isNull);
    });

    test('403 feature_disabled stops all receipts silently for the session',
        () async {
      await start();
      server.script('track-message-events',
          apiError(403, 'feature_disabled', 'Push analytics is off'));

      await expectLater(
          sdk().handleNotificationOpened(
              const RemoteMessage(data: {'pf_mid': _mid})),
          completes);
      final calls = server.callsTo('track-message-events').length;

      await sdk().handleNotificationOpened(
          const RemoteMessage(data: {'pf_mid': _mid2}));
      onMessage.add(const RemoteMessage(data: {'pf_mid': _mid2}));
      resume();
      await drainEventQueue();

      expect(server.callsTo('track-message-events'), hasLength(calls));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(MessageAnalyticsService.queueKey), isNull);
    });
  });

  group('FCM token refresh', () {
    test('a new token PATCHes update-device and emits onFcmTokenRefresh',
        () async {
      await start();
      final refreshed = sdk().onFcmTokenRefresh.first;
      final registered = sdk().onDeviceRegistered.first;

      fcmToken = 'fcm-token-rotated-0123456789-abcdefghij';
      tokenRefresh.add(fcmToken);

      expect(await refreshed, fcmToken);
      expect((await registered).fcmToken, fcmToken);
      final update = server.callsTo('update-device').single;
      expect(update.method, 'PATCH');
      expect(update.data['id'], 'dev-new');
      expect(update.data['fcmToken'], fcmToken);
      expect(server.callsTo('register-device'), hasLength(1),
          reason: 'a changed token updates the device, never adds one');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pushfire_fcm_token'), fcmToken);
    });

    test('after dispose, a refresh sends nothing', () async {
      await start();
      final stream = tokenRefresh;
      PushFireSDK.dispose();
      final before = server.calls.length;

      stream.add('fcm-token-after-dispose-0123456789-abcdef');
      await drainEventQueue();

      expect(server.calls, hasLength(before));
      expect(json.encode(server.calls.map((c) => c.body).toList()),
          isNot(contains('after-dispose')));
    });
  });
}
