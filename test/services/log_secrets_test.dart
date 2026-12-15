import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/services/tag_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';
import 'package:pushfire_sdk/src/utils/logger.dart';

import '../support/test_server.dart';

const _hash =
    'b1946ac92492d2347c6235b4d2611184b1946ac92492d2347c6235b4d2611184';
const _rotatedHash =
    'c2a5d3e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6c7d8e9f0a1b2c3';
const _token = 'fcmtok-AAAA-0123456789-SECRETMIDDLE-9876543210-ZZZZ';
const _rotatedToken = 'fcmtok-BBBB-0123456789-OTHERMIDDLE-9876543210-YYYY';
const _externalId = 'ext-user-4711';
// External IDs are often an email.
const _otherExternalId = 'grace.hopper@example.com';

final _t0 = DateTime.utc(2026, 12, 8, 12);

/// Everything the SDK logs during a full session, with logging on: the
/// identity hash, the FCM token, the external ID and subscriber PII never
/// appear, in a message or in a logged error.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> lines;
  late List<String> apiLines;

  setUpAll(() => PushFireLogger.initialize(enableLogging: true));

  setUp(() {
    lines = [];
    apiLines = [];
    final sub = Logger('PushFireSDK').onRecord.listen((r) {
      final line = [r.message, r.error, r.stackTrace]
          .where((part) => part != null)
          .join(' | ');
      lines.add(line);
      if (r.message.startsWith('API ')) apiLines.add(line);
    });
    addTearDown(sub.cancel);
  });

  test(
      'a full session never logs the identity hash, FCM token, external ID '
      'or PII', () async {
    SharedPreferences.setMockInitialValues({});
    final server = TestServer();
    final secure = MemorySecureStore();
    var token = _token;
    var now = _t0;
    final devices = DeviceService(
      server.client,
      testConfig,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => testDeviceInfo,
      getFcmTokenOverride: () async => token,
      clock: () => now,
      recoveryDelay: Duration.zero,
    );
    final subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    final tags = TagService(server.client, subscribers);

    // The server echoes the device row and subscriber row back, as the real
    // API does.
    server.defaultBody = (endpoint) => switch (endpoint) {
          'register-device' => {
              'deviceId': 'dev-new',
              'subscriberId': 'sub-anon',
              'data': {'fcm_token': token, 'id': 'dev-new'},
            },
          'login-subscriber' => {
              'id': 'sub-1',
              'data': {'external_id': _externalId, 'id': 'sub-1'},
            },
          _ => {'success': true},
        };

    // Register, log in with a hash, use it, rotate it.
    await devices.registerDevice();
    await subscribers.loginSubscriber(
        externalId: _externalId, identityHash: _hash, email: 'a@example.com');
    await tags.addTag('plan', 'gold');
    await tags.updateTag('plan', 'platinum');
    await tags.addTagByKey('region', 'eu-west-1');
    await tags.removeTag('plan');
    await tags.removeTagByKey('region');
    server.script('add-subscriber-tag', apiError(500, 'internal'));
    await expectLater(tags.addTag('plan', 'gold'), throwsA(anything));
    await subscribers.setIdentityHash(_rotatedHash);
    await subscribers.updateSubscriber(
        subscriberId: 'sub-1', externalId: _externalId, name: 'Ada');

    // Token rotates; the new token is already on another device (409).
    token = _rotatedToken;
    server.script('update-device', apiError(409, 'device_token_exists'));
    await devices.registerDevice();

    // A failed logout keeps the hash for the retry; the retry sends it.
    server.script('logout-subscriber', apiError(503, 'unavailable'));
    await expectLater(subscribers.logoutSubscriber(), throwsA(anything));
    await subscribers.retryPendingLogout();

    // A wrong hash and a server error on login.
    server.script(
        'login-subscriber', apiError(401, 'identity_verification_failed'));
    await expectLater(
        subscribers.loginSubscriber(
            externalId: _externalId, identityHash: _hash),
        throwsA(anything));
    server.script('login-subscriber', apiError(500, 'internal'));
    await expectLater(subscribers.loginSubscriber(externalId: _externalId),
        throwsA(anything));

    // The server deleted the device: the login registers again and retries.
    final registers = server.callsTo('register-device').length;
    server.script('login-subscriber', apiError(404, 'device_not_found'));
    await subscribers.loginSubscriber(
        externalId: _otherExternalId,
        identityHash: _hash,
        phone: '+15551234567');
    expect(server.callsTo('register-device').length, greaterThan(registers),
        reason: 'the login recovered the device');
    await subscribers.logoutSubscriber();
    await subscribers.loginSubscriber(externalId: _externalId);

    // A 404 recovery on the session ping.
    server.script('update-device', apiError(404, 'device_not_found'));
    now = now.add(const Duration(hours: 1));
    await devices.sessionPing();
    await drainEventQueue();

    expect(server.calls.map((c) => c.identityHash), contains(_hash),
        reason: 'the session did send the hash');
    expect(lines, isNotEmpty);
    expect(apiLines, isNotEmpty);
    final all = lines.join('\n');
    for (final secret in [_hash, _rotatedHash, _token, _rotatedToken]) {
      expect(all, isNot(contains(secret)), reason: 'logged $secret');
    }
    // The middle of a token never shows, even masked.
    expect(all, isNot(contains('SECRETMIDDLE')));
    expect(all, isNot(contains('OTHERMIDDLE')));
    for (final id in [_externalId, _otherExternalId]) {
      expect(all, isNot(contains(id)), reason: 'logged external ID $id');
    }
    for (final pii in [
      'a@example.com',
      '+15551234567',
      'gold',
      'platinum',
      'eu-west-1',
      'Ada',
    ]) {
      expect(all, isNot(contains(pii)), reason: 'logged $pii');
    }
  });
}
