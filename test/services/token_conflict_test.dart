import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/exceptions/pushfire_exceptions.dart';
import 'package:pushfire_sdk/src/models/subscriber.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';
import 'package:pushfire_sdk/src/utils/logger.dart';

import '../support/test_server.dart';

const _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

final _t0 = DateTime.utc(2026, 12, 8, 12);

/// Decision 006: update-device answers 409 `device_token_exists` (option A).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late MemorySecureStore secure;
  late DeviceService devices;
  late SubscriberService subscribers;
  late int detached;

  /// The device `dev-old` had `old-token`; FCM now gives `new-token`, which
  /// the server already has on device `dev-other` of [owner].
  void wire({String owner = 'sub-foreign', Subscriber? subscriber}) {
    SharedPreferences.setMockInitialValues({
      'pushfire_device_id': 'dev-old',
      'pushfire_fcm_token': 'old-token',
      'pushfire_last_permission_status': true,
      'pushfire_notification_preference': true,
      DeviceService.lastRegisteredAtKey: _t0.millisecondsSinceEpoch.toString(),
      if (subscriber != null) ...{
        'pushfire_subscriber_id': subscriber.id!,
        'pushfire_subscriber_data': json.encode(subscriber.toJson()),
      },
    });
    server = TestServer();
    server.defaultBody = (endpoint) {
      switch (endpoint) {
        case 'register-device':
          return {'deviceId': 'dev-other', 'subscriberId': owner};
        case 'login-subscriber':
          return {'id': 'sub-1'};
        default:
          return {'success': true};
      }
    };
    secure = MemorySecureStore();
    devices = DeviceService(
      server.client,
      testConfig,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => testDeviceInfo,
      getFcmTokenOverride: () async => 'new-token',
      clock: () => _t0,
      recoveryDelay: Duration.zero,
    );
    subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    detached = 0;
    subscribers.onSubscriberDetached = () => detached++;
  }

  void conflictOnUpdate() =>
      server.script('update-device', apiError(409, 'device_token_exists'));

  const loggedIn = Subscriber(
    id: 'sub-1',
    deviceId: 'dev-old',
    externalId: 'user-1',
    name: 'Ada',
    email: 'ada@example.com',
  );

  Future<void> storeHash() => secure.write(IdentityHashStore.storageKey,
      json.encode({'externalId': 'user-1', 'hash': _hash}));

  test('409 → register-device → adopt the returned device', () async {
    wire();
    conflictOnUpdate();

    final device = await devices.registerDevice();

    expect(server.endpoints,
        ['update-device', 'register-device', 'logout-subscriber']);
    expect(
        server.callsTo('register-device').single.data['fcmToken'], 'new-token');
    expect(device.id, 'dev-other');
    expect(await devices.getDeviceId(), 'dev-other');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('pushfire_fcm_token'), 'new-token');
  });

  test('a repeated 409 in the same session does not loop', () async {
    wire();
    conflictOnUpdate();
    // register-device fails, so the first attempt keeps the old device.
    server.script('register-device', apiError(500, 'internal_error'));
    await expectLater(
        devices.registerDevice(), throwsA(isA<PushFireApiException>()));
    expect(server.callsTo('register-device'), hasLength(1));

    conflictOnUpdate();
    await expectLater(
        devices.registerDevice(),
        throwsA(isA<PushFireApiException>().having(
            (e) => e.isDeviceTokenExists, 'device_token_exists', true)));

    expect(server.endpoints,
        ['update-device', 'register-device', 'update-device']);
    expect(await devices.getDeviceId(), 'dev-old');
  });

  group('locally anonymous', () {
    test('a foreign subscriber is detached, never taken over', () async {
      wire();
      conflictOnUpdate();

      await devices.registerDevice();

      final logout = server.callsTo('logout-subscriber').single;
      expect(logout.data,
          {'deviceId': 'dev-other', 'subscriberId': 'sub-foreign'});
      expect(logout.identityHash, isNull);
      expect(server.callsTo('login-subscriber'), isEmpty);
      expect(await subscribers.getSubscriberId(), isNull,
          reason: 'the SDK must not store the other subscriber');
      expect(detached, 0);
    });

    test(
        'identity verification refuses the detach (401): use the device, '
        'stay anonymous, warn once, no retry', () async {
      PushFireLogger.initialize(enableLogging: true);
      final warnings = <String>[];
      final sub = Logger('PushFireSDK')
          .onRecord
          .where((r) => r.level == Level.WARNING)
          .listen((r) => warnings.add(r.message));
      addTearDown(sub.cancel);
      wire();
      conflictOnUpdate();
      server.script(
          'logout-subscriber', apiError(401, 'identity_verification_required'));

      final device = await devices.registerDevice();

      expect(server.endpoints,
          ['update-device', 'register-device', 'logout-subscriber']);
      expect(device.id, 'dev-other');
      expect(await devices.getDeviceId(), 'dev-other');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pushfire_fcm_token'), 'new-token');
      expect(server.callsTo('login-subscriber'), isEmpty);
      expect(await subscribers.getSubscriberId(), isNull,
          reason: 'the SDK must not store the other subscriber');
      expect(detached, 0);
      expect(warnings.where((m) => m.contains('stays linked')), hasLength(1));

      // The next registration keeps the adopted device: no second detach.
      await devices.registerDevice();
      expect(server.callsTo('logout-subscriber'), hasLength(1));
      expect(server.callsTo('register-device'), hasLength(1));
      expect(await devices.getDeviceId(), 'dev-other');

      // A later login with a hash goes to the adopted device.
      await subscribers.loginSubscriber(
          externalId: 'user-1', identityHash: _hash);
      final login = server.callsTo('login-subscriber').single;
      expect(login.data['deviceId'], 'dev-other');
      expect(login.identityHash, _hash);
      expect(await subscribers.getSubscriberId(), 'sub-1');
      expect(warnings.where((m) => m.contains('stays linked')), hasLength(1));
    });

    test('a detach that fails for another reason (503) also uses the device',
        () async {
      wire();
      conflictOnUpdate();
      server.script('logout-subscriber', apiError(503, 'unavailable'));

      final device = await devices.registerDevice();

      expect(device.id, 'dev-other');
      expect(server.callsTo('logout-subscriber'), hasLength(1));
      expect(server.callsTo('login-subscriber'), isEmpty);
      expect(await subscribers.getSubscriberId(), isNull);
    });

    test('subscriber_device_not_found on the detach counts as detached',
        () async {
      wire();
      conflictOnUpdate();
      server.script(
          'logout-subscriber', apiError(404, 'subscriber_device_not_found'));
      final device = await devices.registerDevice();
      expect(device.id, 'dev-other');
    });
  });

  group('logged in', () {
    test('another subscriber: detach, then log in again with the hash',
        () async {
      wire(subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();

      final device = await devices.registerDevice();

      expect(server.endpoints, [
        'update-device',
        'register-device',
        'logout-subscriber',
        'login-subscriber',
      ]);
      final logout = server.callsTo('logout-subscriber').single;
      expect(logout.data,
          {'deviceId': 'dev-other', 'subscriberId': 'sub-foreign'});
      expect(logout.identityHash, isNull,
          reason: 'the stored hash belongs to user-1, not to sub-foreign');
      final login = server.callsTo('login-subscriber').single;
      expect(login.identityHash, _hash);
      expect(login.data, {
        'deviceId': 'dev-other',
        'externalId': 'user-1',
        'name': 'Ada',
        'email': 'ada@example.com',
      });
      expect(device.id, 'dev-other');
      final current = await subscribers.getCurrentSubscriber();
      expect(current?.id, 'sub-1');
      expect(current?.deviceId, 'dev-other');
      expect(current?.name, 'Ada');
      expect(detached, 0, reason: 'the session survives the recovery');
    });

    test('the same subscriber: no detach, log in again with the hash',
        () async {
      wire(owner: 'sub-1', subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();

      await devices.registerDevice();

      expect(server.endpoints,
          ['update-device', 'register-device', 'login-subscriber']);
      expect(server.callsTo('login-subscriber').single.identityHash, _hash);
      expect(await devices.getDeviceId(), 'dev-other');
      expect(detached, 0);
    });

    test('a hash for another external ID is not sent', () async {
      wire(owner: 'sub-1', subscriber: loggedIn);
      await secure.write(IdentityHashStore.storageKey,
          json.encode({'externalId': 'someone-else', 'hash': _hash}));
      conflictOnUpdate();
      await devices.registerDevice();
      expect(server.callsTo('login-subscriber').single.identityHash, isNull);
    });

    test('a failed re-login keeps the device and the local session, no retry',
        () async {
      wire(subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();
      server.script('login-subscriber', apiError(503, 'unavailable'));

      final device = await devices.registerDevice();

      expect(device.id, 'dev-other');
      expect(await devices.getDeviceId(), 'dev-other');
      expect(await subscribers.getSubscriberId(), 'sub-1');
      expect(server.callsTo('login-subscriber'), hasLength(1));
      expect(detached, 0);
    });

    test(
        'a refused detach skips the login, which would delete the other '
        'subscriber', () async {
      wire(subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();
      server.script(
          'logout-subscriber', apiError(401, 'identity_verification_required'));
      PushFireLogger.initialize(enableLogging: true);
      final warnings = <String>[];
      final sub = Logger('PushFireSDK')
          .onRecord
          .where((r) => r.level == Level.WARNING)
          .listen((r) => warnings.add(r.message));
      addTearDown(sub.cancel);

      final device = await devices.registerDevice();

      expect(server.endpoints,
          ['update-device', 'register-device', 'logout-subscriber']);
      expect(server.callsTo('login-subscriber'), isEmpty);
      expect(device.id, 'dev-other');
      expect(await devices.getDeviceId(), 'dev-other');
      expect(await subscribers.getSubscriberId(), 'sub-1');
      expect(warnings.where((m) => m.contains('stays linked')), hasLength(1));

      // No retry: the next registration sends no detach and no login.
      await devices.registerDevice();
      expect(server.callsTo('logout-subscriber'), hasLength(1));
      expect(server.callsTo('login-subscriber'), isEmpty);
    });

    test('a logout during the detach wins: no login again', () async {
      wire(subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();
      final gate = server.hold('logout-subscriber');

      final registration = devices.registerDevice();
      // The detach is out and held.
      await server.waitForCall('logout-subscriber');
      final generation = subscribers.generation;
      final logout = subscribers.logoutSubscriber();
      // The logout has started: it moved the session generation on.
      await pumpUntil(() => subscribers.generation != generation,
          reason: 'the logout never started');
      gate.complete();
      await registration;
      await logout;

      expect(server.callsTo('login-subscriber'), isEmpty);
      expect(await subscribers.getSubscriberId(), isNull);
      expect(await devices.getDeviceId(), 'dev-other');
    }, timeout: const Timeout(Duration(seconds: 5)));

    test('a login waiting on the recovery runs after it, without deadlock',
        () async {
      wire(subscriber: loggedIn);
      await storeHash();
      conflictOnUpdate();

      final registration = devices.registerDevice();
      final login = subscribers.loginSubscriber(externalId: 'user-2');
      await registration;
      await login;

      expect(server.endpoints.last, 'login-subscriber');
      expect(server.callsTo('login-subscriber').last.data['deviceId'],
          'dev-other');
    }, timeout: const Timeout(Duration(seconds: 5)));
  });

  test('other update-device errors do not start the recovery', () async {
    wire();
    server.script('update-device', apiError(409, 'conflict'));
    await expectLater(devices.registerDevice(), throwsA(anything));
    expect(server.callsTo('register-device'), isEmpty);
  });
}
