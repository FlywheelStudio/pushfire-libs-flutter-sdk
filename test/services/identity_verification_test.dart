import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/config/pushfire_config.dart';
import 'package:pushfire_sdk/src/exceptions/pushfire_exceptions.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/services/tag_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';

const _config = PushFireConfig(apiKey: 'pf_pk_test', baseUrl: 'http://test/');
const _header = 'X-PushFire-Identity-Hash';
const _hashA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _hashB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// Secure storage stand-in. Records every write and delete, so a test can
/// prove the hash went to secure storage and not to SharedPreferences.
class FakeSecureStore implements SecureKeyValueStore {
  final values = <String, String>{};
  final writes = <String>[];
  final deletes = <String>[];
  bool throwOnRead = false;

  @override
  Future<String?> read(String key) async {
    if (throwOnRead) throw Exception('keychain locked');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writes.add(key);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deletes.add(key);
    values.remove(key);
  }
}

/// One recorded request with its identity header, if any.
class _Call {
  final String method;
  final String endpoint;
  final String? hash;
  _Call(this.method, this.endpoint, this.hash);
  @override
  String toString() => '$method $endpoint hash=$hash';
}

/// A real [PushFireApiClient] over a [MockClient]. Each request takes the
/// next scripted response for its endpoint, or a 200 default.
class _Server {
  final calls = <_Call>[];
  final _scripts = <String, List<http.Response>>{};
  late final PushFireApiClient client;

  _Server() {
    client = PushFireApiClient(_config, httpClient: MockClient((req) async {
      final endpoint = req.url.path.substring(1);
      calls.add(_Call(req.method, endpoint, req.headers[_header]));
      final queue = _scripts[endpoint];
      if (queue != null && queue.isNotEmpty) return queue.removeAt(0);
      switch (endpoint) {
        case 'register-device':
          return http.Response(
              json.encode({'deviceId': 'dev-new', 'subscriberId': 'sub-anon'}),
              200);
        case 'login-subscriber':
          return http.Response(json.encode({'id': 'sub-1'}), 200);
        default:
          return http.Response(json.encode({'success': true}), 200);
      }
    }));
  }

  void script(String endpoint, http.Response response) =>
      (_scripts[endpoint] ??= []).add(response);

  List<String> get endpoints => calls.map((c) => c.endpoint).toList();

  _Call last(String endpoint) => calls.lastWhere((c) => c.endpoint == endpoint);
}

http.Response _apiError(int status, String code) => http.Response(
    json.encode({
      'error': 'Identity verification error',
      'errors': [
        {'code': code, 'message': 'Send the X-PushFire-Identity-Hash header'}
      ]
    }),
    status);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HMAC test vectors (decision 047)', () {
    // The SDK never computes the hash: the identity secret must not ship in
    // an app. This test documents the algorithm the customer's server uses.
    String identityHash(String secret, Object externalId) =>
        Hmac(sha256, utf8.encode(secret))
            .convert(utf8.encode(externalId.toString()))
            .toString();

    const secret = 'pfid_test_secret_0123456789abcdef';
    final vectors = <(String, Object, String)>[
      (
        secret,
        'user_42',
        '5bce94e3b7c422f9ad260cd2abc44b2b2fa73f296683ad1a3b54a437769a45c7'
      ),
      (
        secret,
        '123',
        '28a2670e8e93ffde3fa53ea536c2e97b779632a14b8ee0a81f3270b7d4a71580'
      ),
      (
        secret,
        123,
        '28a2670e8e93ffde3fa53ea536c2e97b779632a14b8ee0a81f3270b7d4a71580'
      ),
      (
        secret,
        'alice@example.com',
        '078615dfb449cf376da967822133763196245f088b73d53ed39cc7ed313314ad'
      ),
      (
        secret,
        'Zoë-東京',
        '8a6259549dbd82b43e9aa924e5506c297bc658cf15a46e698d74979413c2a3a0'
      ),
      (
        'another-secret',
        'user_42',
        '5d932a9fc933022922cd5488f445b03cc05d6444a241bf0d8a86b3fac6952dbe'
      ),
    ];

    for (final (s, id, expected) in vectors) {
      test('$s / $id (${id.runtimeType})', () {
        expect(identityHash(s, id), expected);
      });
    }

    test('the check can fail: a changed secret gives another hash', () {
      expect(identityHash('${secret}x', 'user_42'), isNot(vectors.first.$3));
    });
  });

  group('PushFireApiClient identity header', () {
    late _Server server;
    setUp(() => server = _Server());

    for (final endpoint in PushFireApiClient.identityEndpoints) {
      test('sends the header on $endpoint when a hash is given', () async {
        await server.client.post(endpoint, {'data': {}}, identityHash: _hashA);
        expect(server.last(endpoint).hash, _hashA);
      });
    }

    test('the contract endpoints are exactly the six of decision 047', () {
      expect(PushFireApiClient.identityEndpoints, {
        'login-subscriber',
        'logout-subscriber',
        'update-subscriber',
        'add-subscriber-tag',
        'update-subscriber-tag',
        'remove-subscriber-tag',
      });
    });

    test('sends no header without a hash', () async {
      await server.client.post('login-subscriber', {'data': {}});
      await server.client
          .post('login-subscriber', {'data': {}}, identityHash: '');
      expect(server.calls.map((c) => c.hash), [null, null]);
    });

    test('never sends the header on register-device or update-device',
        () async {
      await server.client
          .post('register-device', {'data': {}}, identityHash: _hashA);
      await server.client
          .patch('update-device', {'data': {}}, identityHash: _hashA);
      expect(server.calls.map((c) => c.hash), [null, null]);
    });

    test('401 identity_verification_required is a typed exception', () async {
      server.script(
          'login-subscriber', _apiError(401, 'identity_verification_required'));
      final call = server.client.post('login-subscriber', {'data': {}});
      await expectLater(
          call,
          throwsA(isA<PushFireIdentityVerificationRequiredException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.code, 'code', 'identity_verification_required')
              .having((e) => e.isDeviceNotFound, 'isDeviceNotFound', false)));
    });

    test('401 identity_verification_failed is a typed exception', () async {
      server.script(
          'add-subscriber-tag', _apiError(401, 'identity_verification_failed'));
      await expectLater(
          server.client
              .post('add-subscriber-tag', {'data': {}}, identityHash: _hashA),
          throwsA(isA<PushFireIdentityVerificationFailedException>()));
    });

    test('other 401 codes and other statuses stay PushFireApiException',
        () async {
      server.script('login-subscriber', _apiError(401, 'invalid_api_key'));
      server.script(
          'login-subscriber', _apiError(403, 'identity_verification_failed'));
      for (var i = 0; i < 2; i++) {
        await expectLater(
            server.client.post('login-subscriber', {'data': {}}),
            throwsA(isA<PushFireApiException>().having((e) => e, 'not identity',
                isNot(isA<PushFireIdentityVerificationException>()))));
      }
    });
  });

  group('identity hash in the subscriber session', () {
    late _Server server;
    late FakeSecureStore secure;
    late DeviceService devices;
    late SubscriberService subscribers;
    late TagService tags;

    setUp(() {
      SharedPreferences.setMockInitialValues({'pushfire_device_id': 'dev-1'});
      server = _Server();
      secure = FakeSecureStore();
      devices = DeviceService(
        server.client,
        _config,
        isPushNotificationEnabledOverride: () async => true,
        getDeviceInfoOverride: () async => const {
          'os': 'android',
          'osVersion': '14',
          'language': 'en',
          'manufacturer': 'Google',
          'model': 'Pixel',
          'appVersion': '1.0.0',
        },
        getFcmTokenOverride: () async => 'fcm-token',
        recoveryDelay: Duration.zero,
      );
      subscribers = SubscriberService(server.client, devices,
          identityHashStore: IdentityHashStore(secure));
      tags = TagService(server.client, subscribers);
    });

    test('loginSubscriber sends the hash and keeps it in secure storage',
        () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);

      expect(server.last('login-subscriber').hash, _hashA);
      expect(secure.writes, [IdentityHashStore.storageKey]);
      expect(json.decode(secure.values[IdentityHashStore.storageKey]!),
          {'externalId': 'user_42', 'hash': _hashA});

      // Not in SharedPreferences.
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        expect('${prefs.get(key)}'.contains(_hashA), isFalse, reason: key);
      }
    });

    test('later subscriber and tag calls carry the hash', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      await subscribers.updateSubscriber(
          subscriberId: 'sub-1', externalId: 'user_42', name: 'Ada');
      await tags.addTag('plan', 'pro');
      await tags.updateTag('plan', 'team');
      await tags.removeTag('plan');

      for (final endpoint in [
        'update-subscriber',
        'add-subscriber-tag',
        'update-subscriber-tag',
        'remove-subscriber-tag',
      ]) {
        expect(server.last(endpoint).hash, _hashA, reason: endpoint);
      }
    });

    test('the hash survives a restart (read back from secure storage)',
        () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);

      // A new service, as after an app restart: no in-memory copy.
      final restarted = SubscriberService(server.client, devices,
          identityHashStore: IdentityHashStore(secure));
      await TagService(server.client, restarted).addTag('plan', 'pro');
      expect(server.last('add-subscriber-tag').hash, _hashA);
    });

    test('logout sends the hash, then clears it', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      await subscribers.logoutSubscriber();

      expect(server.last('logout-subscriber').hash, _hashA);
      expect(secure.values, isEmpty);
      expect(secure.deletes, contains(IdentityHashStore.storageKey));
      expect(await subscribers.currentIdentityHash(), isNull);
    });

    test('logout clears the hash even when the logout call fails', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      server.script('logout-subscriber', http.Response('boom', 500));

      await expectLater(
          subscribers.logoutSubscriber(), throwsA(isA<PushFireApiException>()));
      expect(secure.values, isEmpty);
    });

    test('without a hash, nothing is sent', () async {
      await subscribers.loginSubscriber(externalId: 'user_42');
      await tags.addTag('plan', 'pro');

      expect(server.last('login-subscriber').hash, isNull);
      expect(server.last('add-subscriber-tag').hash, isNull);
    });

    test('a hash stored for another user is never sent', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      // Same device, another user, no hash (for example an auth listener).
      await subscribers.loginSubscriber(externalId: 'user_99');
      await tags.addTag('plan', 'pro');

      expect(server.last('login-subscriber').hash, isNull);
      expect(server.last('add-subscriber-tag').hash, isNull);
      expect(secure.values, isEmpty);
    });

    test('a login without a hash reuses the one stored for the same user',
        () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      await subscribers.loginSubscriber(externalId: 'user_42');

      expect(
          server.calls.where((c) => c.endpoint == 'login-subscriber').map(
                (c) => c.hash,
              ),
          [_hashA, _hashA]);
    });

    test('setIdentityHash replaces the hash for the next calls', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      await subscribers.setIdentityHash(_hashB);
      await tags.addTag('plan', 'pro');

      expect(server.last('add-subscriber-tag').hash, _hashB);
      expect(json.decode(secure.values[IdentityHashStore.storageKey]!),
          {'externalId': 'user_42', 'hash': _hashB});
    });

    test('setIdentityHash without a logged-in subscriber throws', () async {
      await expectLater(subscribers.setIdentityHash(_hashA),
          throwsA(isA<PushFireSubscriberException>()));
      expect(() => subscribers.setIdentityHash(''), throwsArgumentError);
      expect(secure.writes, isEmpty);
    });

    test('a failed login is not retried and stores nothing', () async {
      server.script(
          'login-subscriber', _apiError(401, 'identity_verification_required'));

      await expectLater(subscribers.loginSubscriber(externalId: 'user_42'),
          throwsA(isA<PushFireIdentityVerificationRequiredException>()));
      expect(server.endpoints, ['login-subscriber']);
      expect(secure.writes, isEmpty);
      expect(await subscribers.getCurrentSubscriber(), isNull);
    });

    test('a wrong hash is not retried and not saved', () async {
      server.script(
          'login-subscriber', _apiError(401, 'identity_verification_failed'));

      await expectLater(
          subscribers.loginSubscriber(
              externalId: 'user_42', identityHash: _hashB),
          throwsA(isA<PushFireIdentityVerificationFailedException>()));
      expect(server.endpoints, ['login-subscriber']);
      expect(secure.writes, isEmpty);
    });

    test('device recovery does not loop on an identity error', () async {
      server.script(
          'login-subscriber',
          http.Response(
              json.encode({
                'errors': [
                  {'code': 'device_not_found', 'message': 'Device not found'}
                ]
              }),
              404));
      server.script(
          'login-subscriber', _apiError(401, 'identity_verification_required'));

      await expectLater(subscribers.loginSubscriber(externalId: 'user_42'),
          throwsA(isA<PushFireIdentityVerificationRequiredException>()));
      expect(server.endpoints,
          ['login-subscriber', 'register-device', 'login-subscriber']);

      // The identity error did not start the recovery backoff: the next
      // device_not_found recovers at once.
      server.calls.clear();
      server.script(
          'login-subscriber',
          http.Response(
              json.encode({
                'errors': [
                  {'code': 'device_not_found', 'message': 'Device not found'}
                ]
              }),
              404));
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      expect(server.endpoints,
          ['login-subscriber', 'register-device', 'login-subscriber']);
    });

    test('a tag batch stops at the first identity error', () async {
      await subscribers.loginSubscriber(
          externalId: 'user_42', identityHash: _hashA);
      server.calls.clear();
      server.script(
          'add-subscriber-tag', _apiError(401, 'identity_verification_failed'));

      await expectLater(tags.addTags({'a': '1', 'b': '2', 'c': '3'}),
          throwsA(isA<PushFireIdentityVerificationFailedException>()));
      expect(server.endpoints, ['add-subscriber-tag']);

      server.calls.clear();
      server.script('update-subscriber-tag',
          _apiError(401, 'identity_verification_failed'));
      await expectLater(tags.updateTags({'a': '1', 'b': '2'}),
          throwsA(isA<PushFireIdentityVerificationFailedException>()));
      expect(server.endpoints, ['update-subscriber-tag']);

      server.calls.clear();
      server.script('remove-subscriber-tag',
          _apiError(401, 'identity_verification_failed'));
      await expectLater(tags.removeTags(['a', 'b']),
          throwsA(isA<PushFireIdentityVerificationFailedException>()));
      expect(server.endpoints, ['remove-subscriber-tag']);
    });

    test('an unreadable secure store means no hash, not a crash', () async {
      secure.values[IdentityHashStore.storageKey] =
          json.encode({'externalId': 'user_42', 'hash': _hashA});
      secure.throwOnRead = true;
      await subscribers.loginSubscriber(externalId: 'user_42');
      expect(server.last('login-subscriber').hash, isNull);
      // The stored hash is kept: the read failed, it may still be valid.
      expect(secure.deletes, isEmpty);
    });

    test('a secure store read error is retried on the next call', () async {
      secure.values[IdentityHashStore.storageKey] =
          json.encode({'externalId': 'user_42', 'hash': _hashA});
      final store = IdentityHashStore(secure);

      secure.throwOnRead = true;
      expect(await store.hashFor('user_42'), isNull);
      secure.throwOnRead = false;
      expect(await store.hashFor('user_42'), _hashA);
    });
  });
}
