import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/config/pushfire_config.dart';
import 'package:pushfire_sdk/src/exceptions/pushfire_exceptions.dart';
import 'package:pushfire_sdk/src/models/subscriber.dart';
import 'package:pushfire_sdk/src/pushfire_sdk_impl.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';

const _config = PushFireConfig(apiKey: 'k', baseUrl: 'http://test/');

/// One recorded request.
class _Call {
  final String method;
  final String endpoint;
  final Map<String, dynamic> data;
  _Call(this.method, this.endpoint, this.body)
      : data = (body['data'] as Map).cast<String, dynamic>();
  final Map<String, dynamic> body;
  @override
  String toString() => '$method $endpoint';
}

/// A real [PushFireApiClient] over a [MockClient], so the error parsing under
/// test is the production code. Each request takes the next scripted response
/// for its endpoint; with none left, it answers 200 with [defaultBody].
class _Server {
  final calls = <_Call>[];
  final _scripts = <String, List<http.Response>>{};
  late final PushFireApiClient client;

  _Server() {
    client = PushFireApiClient(_config, httpClient: MockClient((req) async {
      final endpoint = req.url.path.substring(1);
      calls.add(_Call(req.method, endpoint,
          (json.decode(req.body) as Map).cast<String, dynamic>()));
      final queue = _scripts[endpoint];
      if (queue != null && queue.isNotEmpty) return queue.removeAt(0);
      return http.Response(json.encode(defaultBody(endpoint)), 200);
    }));
  }

  void script(String endpoint, http.Response response) =>
      (_scripts[endpoint] ??= []).add(response);

  Map<String, dynamic> Function(String endpoint) defaultBody = (endpoint) {
    switch (endpoint) {
      case 'register-device':
        return {
          'message': 'Device registered',
          'deviceId': 'dev-new',
          'subscriberId': 'sub-anon'
        };
      case 'login-subscriber':
        return {'id': 'sub-1'};
      default:
        return {'success': true};
    }
  };

  List<String> get endpoints => calls.map((c) => c.endpoint).toList();
}

http.Response _newShape(int status, String code, String message) =>
    http.Response(
        json.encode({
          'error': message,
          'errors': [
            {'code': code, 'message': message}
          ]
        }),
        status);

http.Response _oldShape(int status, String message) =>
    http.Response(json.encode({'error': message}), status);

const _deviceInfo = {
  'os': 'android',
  'osVersion': '14',
  'language': 'en',
  'manufacturer': 'Google',
  'model': 'Pixel',
  'appVersion': '1.0.0',
};

final _t0 = DateTime.utc(2026, 12, 1, 12);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late DateTime now;
  late DeviceService devices;
  late SubscriberService subscribers;

  void wire({String token = 'fcm-token'}) {
    server = _Server();
    devices = DeviceService(
      server.client,
      _config,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => _deviceInfo,
      getFcmTokenOverride: () async => token,
      clock: () => now,
      recoveryDelay: Duration.zero,
    );
    subscribers = SubscriberService(server.client, devices);
  }

  /// A device registered at [registeredAt], optionally with a subscriber.
  void seed({
    DateTime? registeredAt,
    bool? preference = true,
    Subscriber? subscriber,
  }) {
    SharedPreferences.setMockInitialValues({
      'pushfire_device_id': 'dev-old',
      'pushfire_fcm_token': 'fcm-token',
      'pushfire_last_permission_status': true,
      if (preference != null) 'pushfire_notification_preference': preference,
      if (registeredAt != null)
        DeviceService.lastRegisteredAtKey:
            registeredAt.millisecondsSinceEpoch.toString(),
      if (subscriber != null) ...{
        'pushfire_subscriber_id': subscriber.id!,
        'pushfire_subscriber_data': json.encode(subscriber.toJson()),
      },
    });
  }

  const loggedIn = Subscriber(
      id: 'sub-1', deviceId: 'dev-old', externalId: 'user-1', name: 'Ada');

  setUp(() => now = _t0);

  group('daily re-register', () {
    test('is not due within 24 hours: no request', () async {
      seed(registeredAt: _t0.subtract(const Duration(hours: 23)));
      wire();

      final device = await devices.registerDevice();

      expect(server.calls, isEmpty);
      expect(device.id, 'dev-old');
    });

    test('is due after 24 hours: POST register-device with the same token',
        () async {
      seed(registeredAt: _t0.subtract(const Duration(hours: 25)));
      wire();
      server.defaultBody =
          (_) => {'deviceId': 'dev-old', 'subscriberId': 'sub-anon'};

      final device = await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
      expect(server.calls.single.method, 'POST');
      expect(server.calls.single.data['fcmToken'], 'fcm-token');
      expect(server.calls.single.data.containsKey('id'), isFalse);
      expect(device.id, 'dev-old');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceService.lastRegisteredAtKey),
          _t0.millisecondsSinceEpoch.toString());
    });

    test('is due when no registration time is stored (upgrade from 0.3.x)',
        () async {
      seed();
      wire();
      server.defaultBody = (_) => {'deviceId': 'dev-old'};

      await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
    });

    test('is due when the stored time is in the future', () async {
      seed(registeredAt: _t0.add(const Duration(days: 3)));
      wire();
      server.defaultBody = (_) => {'deviceId': 'dev-old'};

      await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
    });

    test('runs once: the next call on the same day sends nothing', () async {
      seed(registeredAt: _t0.subtract(const Duration(days: 2)));
      wire();
      server.defaultBody = (_) => {'deviceId': 'dev-old'};

      await devices.registerDevice();
      now = _t0.add(const Duration(hours: 5));
      await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
    });

    test('a changed token PATCHes, never POSTs a second device', () async {
      seed(registeredAt: _t0.subtract(const Duration(days: 2)));
      wire(token: 'new-token');

      await devices.registerDevice();

      expect(server.endpoints, ['update-device']);
      expect(server.calls.single.data['id'], 'dev-old');
    });

    test('stores a new device id from the response', () async {
      seed(registeredAt: _t0.subtract(const Duration(days: 2)));
      wire();
      server.defaultBody = (_) => {'deviceId': 'dev-2'};

      final device = await devices.registerDevice();

      expect(device.id, 'dev-2');
      expect(await devices.getDeviceId(), 'dev-2');
    });

    test('clears a cached subscriber the device no longer belongs to',
        () async {
      seed(
          registeredAt: _t0.subtract(const Duration(days: 2)),
          subscriber: loggedIn);
      wire();
      var detached = 0;
      subscribers.onSubscriberDetached = () => detached++;
      server.defaultBody =
          (_) => {'deviceId': 'dev-old', 'subscriberId': 'sub-anon'};

      await devices.registerDevice();

      expect(await subscribers.getCurrentSubscriber(), isNull);
      expect(await subscribers.getSubscriberId(), isNull);
      expect(detached, 1);
    });

    test('keeps the cached subscriber when the ids match', () async {
      seed(
          registeredAt: _t0.subtract(const Duration(days: 2)),
          subscriber: loggedIn);
      wire();
      server.defaultBody =
          (_) => {'deviceId': 'dev-old', 'subscriberId': 'sub-1'};

      await devices.registerDevice();

      expect((await subscribers.getCurrentSubscriber())?.id, 'sub-1');
    });

    test('clearDeviceData removes the registration time', () async {
      seed(registeredAt: _t0);
      wire();

      await devices.clearDeviceData();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceService.lastRegisteredAtKey), isNull);
    });
  });

  group('404 device_not_found recovery', () {
    test('update: register, then one retry with the new id', () async {
      seed(registeredAt: _t0);
      wire();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found with id: x'));

      final result = await devices.setNotificationEnabled(false);

      expect(result.name, 'success');
      expect(server.endpoints,
          ['update-device', 'register-device', 'update-device']);
      expect(server.calls[0].data['id'], 'dev-old');
      expect(server.calls[1].data.containsKey('id'), isFalse);
      expect(server.calls[2].data['id'], 'dev-new');
      expect(server.calls[2].data['pushNotificationEnabled'], isFalse);
      expect(await devices.getDeviceId(), 'dev-new');
    });

    test('update inside registration recovers without deadlock', () async {
      // The permission changed, so registration PATCHes. A 404 there must not
      // call registerDevice() again: it would join itself and never finish.
      SharedPreferences.setMockInitialValues({
        'pushfire_device_id': 'dev-old',
        'pushfire_fcm_token': 'fcm-token',
        'pushfire_last_permission_status': false,
        'pushfire_notification_preference': true,
        DeviceService.lastRegisteredAtKey:
            _t0.millisecondsSinceEpoch.toString(),
      });
      wire();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device does not exist'));

      final device =
          await devices.registerDevice().timeout(const Duration(seconds: 5));

      expect(device.id, 'dev-new');
      expect(server.endpoints,
          ['update-device', 'register-device', 'update-device']);
      expect(server.calls[2].data['id'], 'dev-new');
    });

    test('recovery keeps a saved opt-out', () async {
      seed(registeredAt: _t0, preference: false);
      wire();

      await devices.recoverAndRetry(
          const PushFireApiException('Device not found',
              code: 'device_not_found', statusCode: 404),
          (_) async {});

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('pushfire_notification_preference'), isFalse);
      expect(server.calls.single.data['pushNotificationEnabled'], isFalse);
    });

    test('no loop when register-device also fails', () async {
      seed(registeredAt: _t0);
      wire();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));
      server.script(
          'register-device', _newShape(500, 'internal_error', 'Internal'));

      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));

      expect(server.endpoints, ['update-device', 'register-device']);
    });

    test('no loop when the retry also returns 404', () async {
      seed(registeredAt: _t0);
      wire();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));

      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));

      expect(server.endpoints,
          ['update-device', 'register-device', 'update-device']);
    });

    test('backs off after a failed recovery, then tries again', () async {
      seed(registeredAt: _t0);
      wire();
      final notFound = _newShape(404, 'device_not_found', 'Device not found');
      // Register succeeds, but the retry 404s again: the recovery failed.
      server.script('update-device', notFound);
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));
      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));
      expect(await devices.getDeviceId(), 'dev-new');

      // Within the backoff: the 404 comes back, with no register-device.
      server.calls.clear();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));
      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));
      expect(server.endpoints, ['update-device']);

      // After the backoff: recovery runs again and succeeds.
      now = _t0.add(DeviceService.initialRecoveryBackoff);
      server.calls.clear();
      server.script('update-device',
          _newShape(404, 'device_not_found', 'Device not found'));
      expect((await devices.setNotificationEnabled(false)).name, 'success');
      expect(server.endpoints,
          ['update-device', 'register-device', 'update-device']);
    });

    test('backoff: 30s, doubles on each failure, caps at 1h', () async {
      seed(registeredAt: _t0);
      wire();
      const notFound = PushFireApiException('Device not found',
          code: 'device_not_found', statusCode: 404);
      // Every recovery fails: register-device answers 500.
      for (var i = 0; i < 40; i++) {
        server.script(
            'register-device', _newShape(500, 'internal_error', 'Internal'));
      }

      /// True when the recovery ran (called register-device), false when the
      /// backoff skipped it. Both throw.
      Future<bool> attempt() async {
        final before = server.endpoints.length;
        await expectLater(
            devices.recoverAndRetry(notFound, (_) async {}), throwsA(anything));
        return server.endpoints.length > before;
      }

      expect(await attempt(), isTrue, reason: 'the first recovery runs');
      var expected = DeviceService.initialRecoveryBackoff;
      expect(expected, const Duration(seconds: 30));
      final waits = <Duration>[];
      for (var failures = 1; failures <= 10; failures++) {
        final failedAt = now;
        now = failedAt.add(expected - const Duration(seconds: 1));
        expect(await attempt(), isFalse,
            reason: 'still backing off ${expected - const Duration(seconds: 1)}'
                ' after failure $failures');
        now = failedAt.add(expected);
        expect(await attempt(), isTrue,
            reason: 'runs again $expected after failure $failures');
        waits.add(expected);
        expected = expected * 2 > DeviceService.maxRecoveryBackoff
            ? DeviceService.maxRecoveryBackoff
            : expected * 2;
      }
      expect(waits.map((d) => d.inSeconds), [
        30, 60, 120, 240, 480, 960, 1920, 3600, 3600, 3600, //
      ]);
      expect(DeviceService.maxRecoveryBackoff, const Duration(hours: 1));
    });

    test('a successful recovery resets the backoff to 30s', () async {
      seed(registeredAt: _t0);
      wire();
      const notFound = PushFireApiException('Device not found',
          code: 'device_not_found', statusCode: 404);
      Future<void> fail() async {
        server.script(
            'register-device', _newShape(500, 'internal_error', 'Internal'));
        await expectLater(
            devices.recoverAndRetry(notFound, (_) async {}), throwsA(anything));
      }

      await fail();
      now = now.add(const Duration(seconds: 30));
      await fail(); // backoff now 60s
      now = now.add(const Duration(seconds: 60));
      await devices.recoverAndRetry(notFound, (_) async {}); // succeeds

      await fail();
      final calls = server.calls.length;
      now = now.add(const Duration(seconds: 30));
      await fail();
      expect(server.calls.length, calls + 1,
          reason: 'after a success the next wait is 30s again, not 120s');
    });

    test('a gateway 404 does not start a recovery', () async {
      seed(registeredAt: _t0);
      wire();
      server.script(
          'update-device',
          http.Response(
              '{"code":"NOT_FOUND","message":"Requested function was not found"}',
              404));

      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));
      expect(server.endpoints, ['update-device']);
    });

    test('subscriber_not_found does not start a recovery', () async {
      seed(registeredAt: _t0);
      wire();
      server.script('update-device',
          _newShape(404, 'subscriber_not_found', 'Subscriber not found'));

      await expectLater(devices.setNotificationEnabled(false),
          throwsA(isA<PushFireApiException>()));
      expect(server.endpoints, ['update-device']);
    });

    test('login: old backend "Device not found" re-registers and retries',
        () async {
      seed(registeredAt: _t0);
      wire();
      server.script('login-subscriber', _oldShape(404, 'Device not found'));

      final subscriber = await subscribers.loginSubscriber(externalId: 'u1');

      expect(server.endpoints,
          ['login-subscriber', 'register-device', 'login-subscriber']);
      expect(server.calls[0].data['deviceId'], 'dev-old');
      expect(server.calls[2].data['deviceId'], 'dev-new');
      expect(subscriber.id, 'sub-1');
      expect(subscriber.deviceId, 'dev-new');
    });

    test('login: new backend not_found code with device message recovers',
        () async {
      seed(registeredAt: _t0);
      wire();
      server.script(
          'login-subscriber', _newShape(404, 'not_found', 'Device not found'));

      await subscribers.loginSubscriber(externalId: 'u1');

      expect(server.endpoints,
          ['login-subscriber', 'register-device', 'login-subscriber']);
    });

    test('login: a second 404 is thrown, not retried again', () async {
      seed(registeredAt: _t0);
      wire();
      server.script('login-subscriber', _oldShape(404, 'Device not found'));
      server.script('login-subscriber', _oldShape(404, 'Device not found'));

      await expectLater(subscribers.loginSubscriber(externalId: 'u1'),
          throwsA(isA<PushFireApiException>()));
      expect(server.endpoints,
          ['login-subscriber', 'register-device', 'login-subscriber']);
    });

    test('logout: device gone re-registers and ends logged out', () async {
      seed(registeredAt: _t0, subscriber: loggedIn);
      wire();
      server.script('logout-subscriber',
          _newShape(404, 'device_not_found', 'Device not found'));

      await subscribers.logoutSubscriber();

      expect(server.endpoints, ['logout-subscriber', 'register-device']);
      expect(await subscribers.getCurrentSubscriber(), isNull);
      expect(await devices.getDeviceId(), 'dev-new');
    });

    test('logout: subscriber_device_not_found clears locally, no error',
        () async {
      seed(registeredAt: _t0, subscriber: loggedIn);
      wire();
      server.script(
          'logout-subscriber',
          _newShape(404, 'subscriber_device_not_found',
              'Subscriber device not found'));

      await subscribers.logoutSubscriber();

      expect(server.endpoints, ['logout-subscriber']);
      expect(await subscribers.getCurrentSubscriber(), isNull);
    });
  });

  group('after a server-side subscriber erase', () {
    test('device kept: login works with the cached device id', () async {
      seed(registeredAt: _t0, subscriber: loggedIn);
      wire();
      server.defaultBody =
          (e) => e == 'login-subscriber' ? {'id': 'sub-2'} : {'success': true};

      final subscriber =
          await subscribers.loginSubscriber(externalId: 'user-1');

      expect(server.endpoints, ['login-subscriber']);
      expect(server.calls.single.data['deviceId'], 'dev-old');
      expect(subscriber.id, 'sub-2');
      expect(await subscribers.getSubscriberId(), 'sub-2');
    });

    test('device deleted: login re-registers, retries, stores new ids',
        () async {
      seed(registeredAt: _t0, subscriber: loggedIn);
      wire();
      server.script(
          'login-subscriber', _newShape(404, 'not_found', 'Device not found'));
      server.defaultBody = (e) => switch (e) {
            'register-device' => {
                'deviceId': 'dev-new',
                'subscriberId': 'sub-anon'
              },
            'login-subscriber' => {'id': 'sub-2'},
            _ => {'success': true},
          };

      final subscriber =
          await subscribers.loginSubscriber(externalId: 'user-1');

      expect(subscriber.id, 'sub-2');
      expect(subscriber.deviceId, 'dev-new');
      expect(await subscribers.getSubscriberId(), 'sub-2');
    });
  });

  group('error parsing', () {
    Future<PushFireApiException> errorFor(http.Response response) async {
      final client = PushFireApiClient(_config,
          httpClient: MockClient((_) async => response));
      try {
        await client.post('x', {'data': {}});
      } on PushFireApiException catch (e) {
        return e;
      }
      fail('no exception');
    }

    test('new shape: errors[].code and errors[].message', () async {
      final e = await errorFor(
          _newShape(404, 'device_not_found', 'Device does not exist'));
      expect(e.code, 'device_not_found');
      expect(e.message, 'Device does not exist');
      expect(e.isDeviceNotFound, isTrue);
    });

    test('old shape: top-level error string', () async {
      final e = await errorFor(_oldShape(404, 'Device does not exist'));
      expect(e.code, isNull);
      expect(e.message, 'Device does not exist');
      expect(e.isDeviceNotFound, isTrue);
    });

    test('top-level message and code', () async {
      final e = await errorFor(http.Response(
          '{"message":"Device not found","code":"device_not_found"}', 404));
      expect(e.code, 'device_not_found');
      expect(e.isDeviceNotFound, isTrue);
    });

    test('unknown shapes never throw a cast error', () async {
      for (final body in [
        '{"error":{}}',
        '{"errors":"nope","error":42}',
        '{"errors":[1,null,{"code":7}]}',
        '[]',
        'null',
        '',
      ]) {
        final e = await errorFor(http.Response(body, 500));
        expect(e.statusCode, 500, reason: body);
        expect(e.message, isNotEmpty, reason: body);
      }
    });

    test('isDeviceNotFound needs a 404', () {
      const e = PushFireApiException('Device not found',
          code: 'device_not_found', statusCode: 400);
      expect(e.isDeviceNotFound, isFalse);
    });

    test('"Subscriber device not found" is not a missing device', () {
      const e =
          PushFireApiException('Subscriber device not found', statusCode: 404);
      expect(e.isDeviceNotFound, isFalse);
      expect(e.isSubscriberDeviceNotFound, isTrue);
    });
  });

  group('auto-login from an auth listener', () {
    test('a failing login is caught and logged, not an uncaught error',
        () async {
      final uncaught = <Object>[];
      final done = Completer<void>();
      runZonedGuarded(() {
        // The listeners call this without a caller to receive an error.
        unawaited(PushFireSDKImpl.runGuardedAuthAction('Auto-login', () async {
          throw const PushFireApiException('Device not found', statusCode: 404);
        }).whenComplete(done.complete));
      }, (error, _) => uncaught.add(error));

      await done.future;
      await Future<void>.delayed(Duration.zero);
      expect(uncaught, isEmpty);
    });

    test('a failing logout is caught too', () async {
      final uncaught = <Object>[];
      final done = Completer<void>();
      runZonedGuarded(() {
        unawaited(PushFireSDKImpl.runGuardedAuthAction(
                'Auto-logout', () async => throw StateError('boom'))
            .whenComplete(done.complete));
      }, (error, _) => uncaught.add(error));

      await done.future;
      await Future<void>.delayed(Duration.zero);
      expect(uncaught, isEmpty);
    });

    test('the guard can fail: an unguarded action escapes', () async {
      // Proves the zone check above can see an escaped error.
      final uncaught = <Object>[];
      final done = Completer<void>();
      runZonedGuarded(() {
        Future<void>(() => throw StateError('escaped'))
            .whenComplete(done.complete);
      }, (error, _) => uncaught.add(error));

      await done.future.catchError((_) {});
      await Future<void>.delayed(Duration.zero);
      expect(uncaught, isNotEmpty);
    });
  });
}
