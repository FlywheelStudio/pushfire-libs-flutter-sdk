import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/exceptions/pushfire_exceptions.dart';
import 'package:pushfire_sdk/src/models/device.dart';
import 'package:pushfire_sdk/src/models/subscriber.dart';
import 'package:pushfire_sdk/src/pushfire_sdk_impl.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';

import '../support/test_server.dart';

const _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

final _t0 = DateTime.utc(2026, 12, 8, 12);

/// Issue #23: late register-device reply, failed logout, unretried first
/// registration.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late MemorySecureStore secure;
  late DeviceService devices;
  late SubscriberService subscribers;
  late int detached;

  void wire() {
    server = TestServer();
    secure = MemorySecureStore();
    devices = DeviceService(
      server.client,
      testConfig,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => testDeviceInfo,
      getFcmTokenOverride: () async => 'fcm-token',
      clock: () => _t0,
      recoveryDelay: Duration.zero,
    );
    subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    detached = 0;
    subscribers.onSubscriberDetached = () => detached++;
  }

  /// A registered device. [due]: the daily re-register is due.
  void seed({bool due = false, Subscriber? subscriber}) {
    SharedPreferences.setMockInitialValues({
      'pushfire_device_id': 'dev-1',
      'pushfire_fcm_token': 'fcm-token',
      'pushfire_last_permission_status': true,
      'pushfire_notification_preference': true,
      if (!due)
        DeviceService.lastRegisteredAtKey:
            _t0.millisecondsSinceEpoch.toString(),
      if (subscriber != null) ...{
        'pushfire_subscriber_id': subscriber.id!,
        'pushfire_subscriber_data': json.encode(subscriber.toJson()),
      },
    });
  }

  const loggedIn =
      Subscriber(id: 'sub-1', deviceId: 'dev-1', externalId: 'user-1');

  group('late register-device reply', () {
    test('login waits for a registration in flight', () async {
      seed(due: true);
      wire();
      final release = server.hold('register-device');

      final registration = devices.registerDevice();
      await Future<void>.delayed(Duration.zero);
      final login = subscribers.loginSubscriber(externalId: 'user-1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(server.endpoints, ['register-device'],
          reason: 'login must not start before the registration ends');

      release.complete();
      await registration;
      await login;
      expect(server.endpoints, ['register-device', 'login-subscriber']);
      expect(await subscribers.getSubscriberId(), 'sub-1');
      expect(detached, 0);
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a reply sent during a login does not clear the new subscriber',
        () async {
      seed(due: true);
      wire();
      final releaseLogin = server.hold('login-subscriber');
      final releaseRegister = server.hold('register-device');

      final login = subscribers.loginSubscriber(externalId: 'user-1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // A token refresh or resume starts a registration while the login
      // request is out. Its reply names the old anonymous subscriber.
      final registration = devices.registerDevice();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      releaseLogin.complete();
      await login;
      releaseRegister.complete();
      await registration;

      expect(await subscribers.getSubscriberId(), 'sub-1');
      expect(detached, 0);
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a current reply with another subscriber still clears the cache',
        () async {
      seed(due: true, subscriber: loggedIn);
      wire();
      await devices.registerDevice();
      expect(await subscribers.getSubscriberId(), isNull);
      expect(detached, 1);
    });

    test('logout waits for a registration in flight', () async {
      seed(due: true, subscriber: loggedIn);
      wire();
      server.defaultBody = (endpoint) => endpoint == 'register-device'
          ? {'deviceId': 'dev-1', 'subscriberId': 'sub-1'}
          : {'success': true};
      final release = server.hold('register-device');

      final registration = devices.registerDevice();
      await Future<void>.delayed(Duration.zero);
      final logout = subscribers.logoutSubscriber();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(server.endpoints, ['register-device']);

      release.complete();
      await registration;
      await logout;
      expect(server.endpoints, ['register-device', 'logout-subscriber']);
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('login and logout each change the generation', () async {
      seed(subscriber: loggedIn);
      wire();
      final before = subscribers.generation;
      await subscribers.logoutSubscriber();
      final afterLogout = subscribers.generation;
      await subscribers.loginSubscriber(externalId: 'user-1');
      expect(afterLogout, greaterThan(before));
      expect(subscribers.generation, greaterThan(afterLogout));
    });
  });

  group('failed logout', () {
    test('a 503 is saved in secure storage, local state is cleared', () async {
      seed(subscriber: loggedIn);
      wire();
      await secure.write(IdentityHashStore.storageKey,
          json.encode({'externalId': 'user-1', 'hash': _hash}));
      server.script('logout-subscriber', apiError(503, 'unavailable'));

      await expectLater(
          subscribers.logoutSubscriber(), throwsA(isA<PushFireApiException>()));

      expect(await subscribers.getSubscriberId(), isNull);
      expect(await subscribers.pendingLogout(),
          (deviceId: 'dev-1', subscriberId: 'sub-1'));
      final stored = json
          .decode(secure.values[SubscriberService.pendingLogoutKey]!) as Map;
      expect(stored['hash'], _hash);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().where((k) => k.contains('pending')), isEmpty,
          reason: 'the pending logout lives in secure storage only');
    });

    test('a network error is saved', () async {
      seed(subscriber: loggedIn);
      wire();
      final offline = PushFireApiClient(testConfig,
          httpClient:
              MockClient((_) async => throw const SocketException('offline')));
      final failing = SubscriberService(offline, devices,
          identityHashStore: IdentityHashStore(secure), secureStore: secure);
      await expectLater(
          failing.logoutSubscriber(), throwsA(isA<PushFireNetworkException>()));
      expect(await failing.pendingLogout(), isNotNull);
    });

    for (final (status, code) in [
      (401, 'identity_verification_required'),
      (400, 'validation_error'),
    ]) {
      test('a final $status is not saved', () async {
        seed(subscriber: loggedIn);
        wire();
        server.script('logout-subscriber', apiError(status, code));
        await expectLater(subscribers.logoutSubscriber(), throwsA(anything));
        expect(await subscribers.pendingLogout(), isNull);
      });
    }

    test('the retry sends the same logout with the hash, then forgets it',
        () async {
      seed(subscriber: loggedIn);
      wire();
      await secure.write(IdentityHashStore.storageKey,
          json.encode({'externalId': 'user-1', 'hash': _hash}));
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      await subscribers.retryPendingLogout();

      final retried = server.callsTo('logout-subscriber').last;
      expect(retried.data, {'deviceId': 'dev-1', 'subscriberId': 'sub-1'});
      expect(retried.identityHash, _hash);
      expect(await subscribers.pendingLogout(), isNull);
    });

    test('the retry keeps it on another 5xx and drops it on a final error',
        () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      server.script('logout-subscriber', apiError(500, 'internal_error'));
      await subscribers.retryPendingLogout();
      expect(await subscribers.pendingLogout(), isNotNull);

      server.script(
          'logout-subscriber', apiError(401, 'identity_verification_failed'));
      await subscribers.retryPendingLogout();
      expect(await subscribers.pendingLogout(), isNull);
    });

    test('subscriber_device_not_found ends the retry', () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));
      server.script(
          'logout-subscriber', apiError(404, 'subscriber_device_not_found'));
      await subscribers.retryPendingLogout();
      expect(await subscribers.pendingLogout(), isNull);
    });

    test('a later login sends the pending logout first, then logs in',
        () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      await subscribers.loginSubscriber(externalId: 'user-2');

      expect(
          server.endpoints.skip(1), ['logout-subscriber', 'login-subscriber'],
          reason: 'login-subscriber on a device that the old subscriber '
              'still has deletes or renames that subscriber');
      expect(server.callsTo('logout-subscriber').last.data,
          {'deviceId': 'dev-1', 'subscriberId': 'sub-1'});
      expect(await subscribers.pendingLogout(), isNull);
      await subscribers.retryPendingLogout();
      expect(server.callsTo('logout-subscriber'), hasLength(2));
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a login goes on when the pending logout still fails', () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));
      server.script('logout-subscriber', apiError(503, 'unavailable'));

      await subscribers.loginSubscriber(externalId: 'user-2');

      expect(
          server.endpoints.skip(1), ['logout-subscriber', 'login-subscriber']);
      expect(await subscribers.pendingLogout(), isNull);
      expect(await subscribers.getSubscriberId(), 'sub-1');
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a login goes on when the pending logout is refused for good',
        () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));
      server.script(
          'logout-subscriber', apiError(401, 'identity_verification_failed'));

      await subscribers.loginSubscriber(externalId: 'user-2');

      expect(server.callsTo('login-subscriber'), hasLength(1));
      expect(await subscribers.pendingLogout(), isNull);
    });

    test('a register reply that names the old subscriber sends it again',
        () async {
      seed(due: true, subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      server.defaultBody = (endpoint) => endpoint == 'register-device'
          ? {'deviceId': 'dev-1', 'subscriberId': 'sub-1'}
          : {'success': true};
      await devices.registerDevice();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(server.callsTo('logout-subscriber'), hasLength(2));
      expect(await subscribers.pendingLogout(), isNull);
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a register reply with another subscriber drops it unsent', () async {
      seed(due: true, subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      await devices.registerDevice(); // answers sub-anon
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(server.callsTo('logout-subscriber'), hasLength(1));
      expect(await subscribers.pendingLogout(), isNull);
    });
  });

  group('app resume', () {
    Future<List<Device>> resume() async {
      final emitted = <Device>[];
      await PushFireSDKImpl.runResumeChecks(
        deviceService: devices,
        subscriberService: subscribers,
        permissionCheck: devices.checkAndHandlePermissionStatusChange,
        onDeviceRegistered: emitted.add,
      );
      return emitted;
    }

    test('registers a device whose first registration failed', () async {
      SharedPreferences.setMockInitialValues({});
      wire();
      server.script('register-device', apiError(503, 'unavailable'));
      await expectLater(devices.registerDevice(), throwsA(anything));
      expect(await devices.getDeviceId(), isNull);

      final emitted = await resume();

      expect(server.callsTo('register-device'), hasLength(2));
      expect(await devices.getDeviceId(), 'dev-new');
      expect(emitted.single.id, 'dev-new');
    });

    test('sends a pending logout', () async {
      seed(subscriber: loggedIn);
      wire();
      server.script('logout-subscriber', apiError(503, 'unavailable'));
      await expectLater(subscribers.logoutSubscriber(), throwsA(anything));

      await resume();

      expect(server.callsTo('logout-subscriber'), hasLength(2));
      expect(await subscribers.pendingLogout(), isNull);
    });

    test('does not register again when a device id is stored', () async {
      seed();
      wire();
      await resume();
      expect(server.callsTo('register-device'), isEmpty);
    });
  });
}
