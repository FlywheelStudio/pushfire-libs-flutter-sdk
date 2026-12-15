import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' show TestFailure;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pushfire_sdk/src/api/pushfire_api_client.dart';
import 'package:pushfire_sdk/src/config/pushfire_config.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';

const testConfig = PushFireConfig(apiKey: 'k', baseUrl: 'http://test/');

const testDeviceInfo = {
  'os': 'android',
  'osVersion': '14',
  'language': 'en',
  'manufacturer': 'Google',
  'model': 'Pixel',
  'appVersion': '1.0.0',
};

/// Secure storage stand-in that keeps values in memory.
class MemorySecureStore implements SecureKeyValueStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// One recorded request.
class TestCall {
  final String method;
  final String endpoint;
  final Map<String, dynamic> body;
  final String? identityHash;

  TestCall(this.method, this.endpoint, this.body, this.identityHash);

  Map<String, dynamic> get data =>
      (body['data'] as Map? ?? const {}).cast<String, dynamic>();

  @override
  String toString() => '$method $endpoint';
}

/// A real [PushFireApiClient] over a [MockClient], so the error parsing under
/// test is the production code.
///
/// Each request takes the next scripted response for its endpoint; with none
/// left, it answers 200 with [defaultBody]. [hold] makes the next request to
/// an endpoint wait until the test completes the returned completer.
class TestServer {
  final calls = <TestCall>[];
  final _scripts = <String, List<http.Response>>{};
  final _holds = <String, List<Completer<void>>>{};
  late final PushFireApiClient client;

  TestServer() {
    client = PushFireApiClient(testConfig, httpClient: MockClient((req) async {
      final endpoint = req.url.path.substring(1);
      calls.add(TestCall(
        req.method,
        endpoint,
        req.body.isEmpty
            ? const {}
            : (json.decode(req.body) as Map).cast<String, dynamic>(),
        req.headers[PushFireApiClient.identityHashHeader],
      ));
      _notifyWaiters();
      final holds = _holds[endpoint];
      if (holds != null && holds.isNotEmpty) {
        await holds.removeAt(0).future;
      }
      final queue = _scripts[endpoint];
      if (queue != null && queue.isNotEmpty) return queue.removeAt(0);
      return http.Response(json.encode(defaultBody(endpoint)), 200);
    }));
  }

  void script(String endpoint, http.Response response) =>
      (_scripts[endpoint] ??= []).add(response);

  Completer<void> hold(String endpoint) {
    final completer = Completer<void>();
    (_holds[endpoint] ??= []).add(completer);
    return completer;
  }

  final _waiters = <(String, int, Completer<void>)>[];

  /// Completes once [count] requests to [endpoint] have arrived (at once
  /// when they already have). A held request counts when it arrives, before
  /// its hold is released. Lets a test order steps without sleeping.
  ///
  /// Throws a [TestFailure] naming [endpoint] when the requests have not
  /// arrived within [timeout], instead of hanging to the test time limit.
  Future<void> waitForCall(String endpoint,
      {int count = 1, Duration timeout = const Duration(seconds: 5)}) {
    if (callsTo(endpoint).length >= count) return Future<void>.value();
    final completer = Completer<void>();
    final waiter = (endpoint, count, completer);
    _waiters.add(waiter);
    return completer.future.timeout(timeout, onTimeout: () {
      _waiters.remove(waiter);
      throw TestFailure('Timed out after ${timeout.inMilliseconds} ms waiting '
          'for $count call(s) to $endpoint; got '
          '${callsTo(endpoint).length}');
    });
  }

  void _notifyWaiters() {
    _waiters.removeWhere((w) {
      final (endpoint, count, completer) = w;
      if (callsTo(endpoint).length < count) return false;
      completer.complete();
      return true;
    });
  }

  Map<String, dynamic> Function(String endpoint) defaultBody = (endpoint) {
    switch (endpoint) {
      case 'register-device':
        return {
          'message': 'Device registered',
          'deviceId': 'dev-new',
          'subscriberId': 'sub-anon',
        };
      case 'login-subscriber':
        return {'id': 'sub-1'};
      default:
        return {'success': true};
    }
  };

  List<String> get endpoints => calls.map((c) => c.endpoint).toList();

  List<TestCall> callsTo(String endpoint) =>
      calls.where((c) => c.endpoint == endpoint).toList();
}

/// An API error in the current shape: `{"error", "errors": [{code, message}]}`.
http.Response apiError(int status, String code, [String? message]) =>
    http.Response(
        json.encode({
          'error': message ?? code,
          'errors': [
            {'code': code, 'message': message ?? code}
          ],
        }),
        status);

/// Runs every pending microtask and zero-length timer, [rounds] times over.
/// The fakes complete through microtasks only, so this reaches a quiet state
/// without waiting on the wall clock.
Future<void> drainEventQueue([int rounds = 20]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Drains the event queue until [condition] holds. Fails, rather than hangs,
/// when it never does.
Future<void> pumpUntil(bool Function() condition,
    {int rounds = 1000, String reason = 'condition never held'}) async {
  for (var i = 0; i < rounds; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  if (!condition()) throw TestFailure(reason);
}
