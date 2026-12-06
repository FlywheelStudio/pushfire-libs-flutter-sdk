import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/config/pushfire_config.dart';
import 'package:pushfire_sdk/src/models/device.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _config = PushFireConfig(apiKey: 'k', baseUrl: 'http://test/');

class _Call {
  final String method;
  final String endpoint;
  final Map<String, dynamic> data;
  _Call(this.method, this.endpoint, Map<String, dynamic> body)
      : data = (body['data'] as Map).cast<String, dynamic>();
}

/// A real [PushFireApiClient] over a [MockClient]. Each request takes the
/// next scripted response for its endpoint, else 200 with a default body.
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
      return http.Response(
          json.encode(endpoint == 'register-device'
              ? {'deviceId': 'dev-1', 'subscriberId': 'sub-anon'}
              : {'success': true}),
          200);
    }));
  }

  void script(String endpoint, http.Response response) =>
      (_scripts[endpoint] ??= []).add(response);

  List<String> get endpoints => calls.map((c) => c.endpoint).toList();
}

const _deviceInfo = {
  'os': 'android',
  'osVersion': '14',
  'language': 'en',
  'manufacturer': 'Google',
  'model': 'Pixel',
  'appVersion': '1.0.0',
};

final _t0 = DateTime.utc(2026, 12, 5, 9);

/// A `TimezoneInfo`-shaped value, as flutter_timezone 5.x returns.
class _InfoLike {
  final String identifier;
  _InfoLike(this.identifier);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late DateTime now;
  late DeviceService devices;
  var osPermission = true;

  void wire({Future<String?> Function()? timezone}) {
    server = _Server();
    devices = DeviceService(
      server.client,
      _config,
      isPushNotificationEnabledOverride: () async => osPermission,
      getDeviceInfoOverride: () async => _deviceInfo,
      getFcmTokenOverride: () async => 'fcm-token',
      getTimezoneOverride: timezone ?? () async => 'Europe/Madrid',
      clock: () => now,
      recoveryDelay: Duration.zero,
    );
  }

  /// A registered device. [activityAt] is the last successful device call.
  void seed({
    DateTime? activityAt,
    bool preference = true,
    bool registeredToday = true,
  }) {
    SharedPreferences.setMockInitialValues({
      'pushfire_device_id': 'dev-1',
      'pushfire_fcm_token': 'fcm-token',
      'pushfire_last_permission_status': true,
      'pushfire_notification_preference': preference,
      if (registeredToday)
        DeviceService.lastRegisteredAtKey: _t0
            .subtract(const Duration(hours: 1))
            .millisecondsSinceEpoch
            .toString(),
      if (activityAt != null)
        DeviceService.lastDeviceActivityAtKey:
            activityAt.millisecondsSinceEpoch.toString(),
    });
  }

  setUp(() {
    now = _t0;
    osPermission = true;
  });

  group('Device JSON', () {
    const base = Device(
      fcmToken: 't',
      os: 'ios',
      osVersion: '18',
      language: 'en',
      manufacturer: 'Apple',
      model: 'iPhone',
      appVersion: '1.0.0',
      pushNotificationEnabled: true,
    );

    test('includes timezone when set', () {
      final json = base.copyWith(timezone: 'Europe/Madrid').toJson();
      expect(json['timezone'], 'Europe/Madrid');
    });

    test('omits timezone when null', () {
      expect(base.toJson().containsKey('timezone'), isFalse);
    });

    test('round-trips timezone through fromJson', () {
      final device =
          Device.fromJson(base.copyWith(timezone: 'Asia/Tokyo').toJson());
      expect(device.timezone, 'Asia/Tokyo');
      expect(device, base.copyWith(timezone: 'Asia/Tokyo'));
    });
  });

  group('timezoneIdentifier', () {
    test('reads a String (flutter_timezone 4.x)', () {
      expect(DeviceService.timezoneIdentifier('America/New_York'),
          'America/New_York');
    });

    test('reads an object with identifier (flutter_timezone 5.x)', () {
      expect(DeviceService.timezoneIdentifier(_InfoLike('Europe/Madrid')),
          'Europe/Madrid');
    });

    test('returns null for null, empty or unknown values', () {
      expect(DeviceService.timezoneIdentifier(null), isNull);
      expect(DeviceService.timezoneIdentifier('  '), isNull);
      expect(DeviceService.timezoneIdentifier(42), isNull);
    });
  });

  group('timezone on device calls', () {
    test('register-device body carries the timezone', () async {
      SharedPreferences.setMockInitialValues({});
      wire();

      await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
      expect(server.calls.single.data['timezone'], 'Europe/Madrid');
      expect(server.calls.single.data.containsKey('id'), isFalse);
    });

    test('update-device body carries the timezone (token change)', () async {
      SharedPreferences.setMockInitialValues({
        'pushfire_device_id': 'dev-1',
        'pushfire_fcm_token': 'old-token',
        DeviceService.lastRegisteredAtKey:
            _t0.millisecondsSinceEpoch.toString(),
      });
      wire();

      await devices.registerDevice();

      expect(server.endpoints, ['update-device']);
      expect(server.calls.single.method, 'PATCH');
      expect(server.calls.single.data['id'], 'dev-1');
      expect(server.calls.single.data['timezone'], 'Europe/Madrid');
    });

    test('a failing timezone lookup leaves the field out', () async {
      SharedPreferences.setMockInitialValues({});
      wire(timezone: () async => throw Exception('no plugin'));

      await devices.registerDevice();

      expect(server.endpoints, ['register-device']);
      expect(server.calls.single.data.containsKey('timezone'), isFalse);
    });

    test('a null timezone leaves the field out', () async {
      SharedPreferences.setMockInitialValues({});
      wire(timezone: () async => null);

      await devices.registerDevice();

      expect(server.calls.single.data.containsKey('timezone'), isFalse);
    });

    test('setNotificationEnabled sends the timezone', () async {
      seed();
      wire();

      await devices.setNotificationEnabled(false);

      expect(server.endpoints, ['update-device']);
      expect(server.calls.single.data['timezone'], 'Europe/Madrid');
    });
  });

  group('session ping', () {
    test('sends the full device body to update-device', () async {
      seed();
      wire();

      final sent = await devices.sessionPing();

      expect(sent, isTrue);
      expect(server.endpoints, ['update-device']);
      final data = server.calls.single.data;
      expect(server.calls.single.method, 'PATCH');
      expect(data, {
        'id': 'dev-1',
        'fcmToken': 'fcm-token',
        'os': 'android',
        'osVersion': '14',
        'language': 'en',
        'manufacturer': 'Google',
        'model': 'Pixel',
        'appVersion': '1.0.0',
        'pushNotificationEnabled': true,
        'timezone': 'Europe/Madrid',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceService.lastDeviceActivityAtKey),
          _t0.millisecondsSinceEpoch.toString());
    });

    test('sends nothing when no device is registered', () async {
      SharedPreferences.setMockInitialValues({});
      wire();

      expect(await devices.sessionPing(), isFalse);
      expect(server.calls, isEmpty);
    });

    test('sends nothing within 30 minutes of the last ping', () async {
      seed();
      wire();

      await devices.sessionPing();
      now = _t0.add(const Duration(minutes: 29));
      expect(await devices.sessionPing(), isFalse);

      expect(server.endpoints, ['update-device']);
    });

    test('sends again after 30 minutes', () async {
      seed();
      wire();

      await devices.sessionPing();
      now = _t0.add(const Duration(minutes: 30));
      expect(await devices.sessionPing(), isTrue);

      expect(server.endpoints, ['update-device', 'update-device']);
    });

    test('a recent register-device counts as the ping', () async {
      SharedPreferences.setMockInitialValues({});
      wire();

      await devices.registerDevice();
      now = _t0.add(const Duration(minutes: 10));
      expect(await devices.sessionPing(), isFalse);

      expect(server.endpoints, ['register-device']);
    });

    test('a recent update-device counts as the ping', () async {
      seed(activityAt: _t0.subtract(const Duration(minutes: 5)));
      wire();

      expect(await devices.sessionPing(), isFalse);
      expect(server.calls, isEmpty);
    });

    test('is due when the stored time is in the future', () async {
      seed(activityAt: _t0.add(const Duration(days: 1)));
      wire();

      expect(await devices.sessionPing(), isTrue);
    });

    test('sends the effective permission, not the raw OS value', () async {
      seed(preference: false);
      wire();

      await devices.sessionPing();

      expect(server.calls.single.data['pushNotificationEnabled'], isFalse);
    });

    test('concurrent pings send one request', () async {
      seed();
      wire();

      final results =
          await Future.wait([devices.sessionPing(), devices.sessionPing()]);

      expect(server.endpoints, ['update-device']);
      expect(results.where((r) => r), hasLength(1));
    });

    test('a server error never throws and does not reset the throttle',
        () async {
      seed();
      wire();
      server.script('update-device', http.Response('{"error":"boom"}', 500));

      expect(await devices.sessionPing(), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceService.lastDeviceActivityAtKey), isNull);

      // The next resume tries again.
      expect(await devices.sessionPing(), isTrue);
    });

    test('a 404 device_not_found re-registers and retries once', () async {
      seed();
      wire();
      server.script(
          'update-device',
          http.Response(
              json.encode({
                'errors': [
                  {'code': 'device_not_found', 'message': 'Device not found'}
                ]
              }),
              404));

      expect(await devices.sessionPing(), isTrue);

      expect(server.endpoints,
          ['update-device', 'register-device', 'update-device']);
      expect(server.calls.last.data['id'], 'dev-1');
      expect(server.calls.last.data['timezone'], 'Europe/Madrid');
    });

    test('clearDeviceData removes the activity time', () async {
      seed(activityAt: _t0);
      wire();

      await devices.clearDeviceData();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DeviceService.lastDeviceActivityAtKey), isNull);
    });
  });
}
