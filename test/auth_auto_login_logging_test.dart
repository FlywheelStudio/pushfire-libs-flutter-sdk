import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/pushfire_sdk.dart';
import 'package:pushfire_sdk/src/pushfire_sdk_impl.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';
import 'package:pushfire_sdk/src/utils/logger.dart';

import 'support/test_server.dart';

const _uid = 'auth-uid-8f3c2a';
const _email = 'grace.hopper@example.com';
const _phone = '+15551234567';
const _name = 'Grace Hopper';

/// The Firebase and Supabase listeners hand the signed-in user to
/// [PushFireSDKImpl.handleAuthSignedIn]. Its log lines never carry the auth
/// user ID (the external ID) or the profile.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late List<String> lines;

  setUpAll(() => PushFireLogger.initialize(enableLogging: true));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = TestServer();
    final secure = MemorySecureStore();
    final devices = DeviceService(
      server.client,
      testConfig,
      isPushNotificationEnabledOverride: () async => true,
      getDeviceInfoOverride: () async => testDeviceInfo,
      getFcmTokenOverride: () async => 'fcm-token-0123456789-abcdefghij-0123',
      recoveryDelay: Duration.zero,
    );
    final subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    await PushFireSDKImpl.initializeForTesting(
      testConfig,
      apiClient: server.client,
      deviceService: devices,
      subscriberService: subscribers,
    );
    await drainEventQueue();

    lines = [];
    final sub = Logger('PushFireSDK').onRecord.listen((r) => lines
        .add([r.message, r.error].where((part) => part != null).join(' | ')));
    addTearDown(sub.cancel);
  });

  tearDown(PushFireSDK.dispose);

  test('auto-login, a repeat sign-in and sign-out log no external ID or PII',
      () async {
    final sdk = PushFireSDKImpl.instance;

    await sdk.handleAuthSignedIn(
        externalId: _uid, email: _email, phone: _phone, name: _name);
    // The same user again: skipped, and the skip line names the subscriber id.
    await sdk.handleAuthSignedIn(externalId: _uid, email: _email);
    await sdk.handleAuthSignedOut();
    // A failed auto-login is caught and logged.
    server.script('login-subscriber', apiError(500, 'internal'));
    await sdk.handleAuthSignedIn(externalId: _uid, name: _name);
    await drainEventQueue();

    expect(server.callsTo('login-subscriber'), hasLength(2));
    expect(server.callsTo('login-subscriber').first.data['externalId'], _uid);
    final all = lines.join('\n');
    expect(all, contains('User signed in'));
    expect(all, contains('Subscriber sub-1 already logged in'));
    expect(all, contains('User signed out'));
    for (final secret in [_uid, _email, _phone, _name]) {
      expect(all, isNot(contains(secret)), reason: 'logged $secret');
    }
  });

  test('empty profile strings from the auth provider are not sent', () async {
    await PushFireSDKImpl.instance
        .handleAuthSignedIn(externalId: _uid, email: '', phone: '', name: '');

    final data = server.callsTo('login-subscriber').single.data;
    expect(data.keys, isNot(contains('email')));
    expect(data.keys, isNot(contains('phone')));
    expect(data.keys, isNot(contains('name')));
  });
}
