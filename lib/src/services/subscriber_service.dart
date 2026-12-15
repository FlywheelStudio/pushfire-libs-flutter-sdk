import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../api/pushfire_api_client.dart';
import '../exceptions/pushfire_exceptions.dart';
import '../models/subscriber.dart';
import '../storage/identity_hash_store.dart';
import '../utils/logger.dart';
import 'device_service.dart';

/// Service for managing subscriber operations
class SubscriberService {
  final PushFireApiClient _apiClient;
  final DeviceService _deviceService;
  final IdentityHashStore _identityHashStore;
  final SecureKeyValueStore _secureStore;
  static const String _subscriberIdKey = 'pushfire_subscriber_id';
  static const String _subscriberDataKey = 'pushfire_subscriber_data';

  /// Secure storage key of a logout that the server has not confirmed. The
  /// value is JSON: `{"deviceId", "subscriberId", "hash"}`. Secure storage,
  /// because it can hold the identity hash (decision 003).
  static const String pendingLogoutKey = 'pushfire_pending_logout';

  /// Called when the server no longer links this device to the cached
  /// subscriber, after the cached subscriber was cleared.
  void Function()? onSubscriberDetached;

  /// Changes at the start and the end of each login and logout. A
  /// register-device reply requested under an older generation says nothing
  /// about the current session, so its subscriber id is ignored (issue #23).
  int _generation = 0;

  /// Runs login, logout and the pending-logout retry one at a time. Without
  /// it, a retried logout for subscriber A could reach the server after a new
  /// login of A and end that new session.
  Future<void> _sessionLock = Future<void>.value();

  /// The pending-logout retry in flight, if any.
  Future<void>? _pendingLogoutRetry;

  SubscriberService(
    this._apiClient,
    this._deviceService, {
    IdentityHashStore? identityHashStore,
    SecureKeyValueStore? secureStore,
  })  : _secureStore = secureStore ?? const FlutterSecureKeyValueStore(),
        _identityHashStore =
            identityHashStore ?? IdentityHashStore(secureStore) {
    _deviceService.onRegisteredSubscriber = _handleRegisteredSubscriber;
    _deviceService.sessionGeneration = () => _generation;
    _deviceService.onTokenOwnedByAnotherDevice = adoptDeviceOwningToken;
  }

  /// The current session generation. Exposed for tests.
  int get generation => _generation;

  /// Runs [action] after every earlier session action.
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _sessionLock.then((_) => action());
    _sessionLock = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Compare the subscriber id that register-device returned with the cached
  /// one. A different id means the server moved the device to another
  /// subscriber: the cached subscriber was erased, the device was deleted and
  /// registered again, or another session logged out. The cached subscriber
  /// is then stale, so clear it. The SDK does not log in again by itself:
  /// that would recreate a subscriber that was erased on purpose.
  ///
  /// A reply to a request sent before the latest login or logout started
  /// ([requestGeneration] is older) is ignored.
  Future<void> _handleRegisteredSubscriber(
      String? subscriberId, int requestGeneration) async {
    if (subscriberId == null) return;
    if (requestGeneration != _generation) {
      PushFireLogger.info('Ignoring the subscriber of a register-device reply '
          'sent before the latest login or logout');
      return;
    }
    final pending = await _readPendingLogout();
    if (pending != null) {
      if (pending.subscriberId == subscriberId) {
        // The server still links the device to the subscriber whose logout
        // failed. Send the logout again, off this registration: the retry
        // takes the session lock, and a login holding it waits for this
        // registration.
        unawaited(retryPendingLogout());
      } else {
        // The device belongs to another subscriber now: the logout happened.
        await _deletePendingLogout();
      }
    }
    final cachedId = await getSubscriberId();
    if (cachedId == null || cachedId == subscriberId) return;
    PushFireLogger.warning('Device now belongs to subscriber $subscriberId, '
        'not the cached subscriber $cachedId - clearing the cached subscriber');
    await clearSubscriberData();
    onSubscriberDetached?.call();
  }

  /// Login or register a subscriber
  ///
  /// [identityHash] is the HMAC-SHA256 of [externalId] that the app's server
  /// computed with the project's identity secret. When it is null, the SDK
  /// sends the hash stored for this same [externalId], if any.
  Future<Subscriber> loginSubscriber({
    required String externalId,
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
    String? identityHash,
  }) =>
      _locked(() => _loginLocked(
            externalId: externalId,
            name: name,
            email: email,
            phone: phone,
            metadata: metadata,
            timezone: timezone,
            identityHash: identityHash,
          ));

  Future<Subscriber> _loginLocked({
    required String externalId,
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
    String? identityHash,
  }) async {
    _generation++;
    try {
      PushFireLogger.info('Starting subscriber login');

      // A registration in flight could answer with the subscriber from before
      // this login and clear it. Wait for it (issue #23).
      await _deviceService.waitForRegistration();

      // A logout the server has not confirmed means the device still belongs
      // to the old subscriber. Send it once before the login, so the old
      // subscriber leaves the device first. When it fails again, the login
      // goes on and the pending logout is dropped below.
      final pending = await _readPendingLogout();
      if (pending != null) {
        try {
          await _sendPendingLogout(pending);
        } catch (e) {
          PushFireLogger.warning(
              'Pending logout failed again before the login', e);
        }
      }

      // Get device ID
      final storedDeviceId = await _deviceService.getDeviceId();
      if (storedDeviceId == null) {
        throw const PushFireSubscriberException(
          'Device not registered. Call registerDevice() first.',
        );
      }

      var deviceId = storedDeviceId;

      // Built per attempt, so a retry carries the new device id.
      Map<String, dynamic> body(String id) => {
            'data': {
              'deviceId': id,
              'externalId': externalId,
              if (name != null) 'name': name,
              if (email != null) 'email': email,
              if (phone != null) 'phone': phone,
              if (metadata != null) 'metadata': metadata,
              if (timezone != null) 'timezone': timezone,
            },
          };

      PushFireLogger.info('Logging in subscriber with fields: '
          '${PushFireLogger.fieldNames(body(deviceId)).join(', ')}');

      // A hash stored for another external ID is never sent: it would fail.
      final hash = identityHash ?? await _identityHashStore.hashFor(externalId);

      Map<String, dynamic> response;
      try {
        response = await _apiClient.post('login-subscriber', body(deviceId),
            identityHash: hash);
      } on PushFireApiException catch (e) {
        if (!e.isDeviceNotFound) rethrow;
        // The server deleted the device (an erase, a dead-token purge or
        // delete-device). Register again and retry the login once.
        PushFireLogger.warning(
            'Device $deviceId not found on the server - re-registering');
        response = await _deviceService.recoverAndRetry(e, (recovered) {
          deviceId = recovered.id!;
          return _apiClient.post('login-subscriber', body(deviceId),
              identityHash: hash);
        });
      }

      // Extract subscriber ID from response
      String? subscriberId;
      if (response.containsKey('id')) {
        subscriberId = response['id'] as String;
      } else if (response.containsKey('subscriberId')) {
        subscriberId = response['subscriberId'] as String;
      } else if (response.containsKey('data') && response['data'] is Map) {
        final data = response['data'] as Map<String, dynamic>;
        subscriberId = data['id'] as String? ?? data['subscriberId'] as String?;
      }

      if (subscriberId == null) {
        throw const PushFireSubscriberException(
          'Subscriber login succeeded but no subscriber ID returned',
        );
      }

      // Create subscriber object
      final subscriber = Subscriber(
        id: subscriberId,
        deviceId: deviceId,
        externalId: externalId,
        name: name,
        email: email,
        phone: phone,
        metadata: metadata,
        timezone: timezone == null || timezone.isEmpty ? null : timezone,
      );

      // A new generation in the same step: a register-device reply sent
      // during this login must not clear the session it stores now.
      _generation++;
      // Store subscriber data
      await storeSubscriberData(subscriber);
      if (hash != null) {
        await _identityHashStore.save(externalId, hash);
      } else {
        // Drop a hash left by another user.
        await _identityHashStore.clearUnlessFor(externalId);
      }
      // The device belongs to this subscriber now, so an older unconfirmed
      // logout has nothing left to do.
      await _deletePendingLogout();

      PushFireLogger.info('Subscriber login completed: $subscriberId');
      return subscriber;
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error during subscriber login', e);
      throw PushFireSubscriberException(
        'Subscriber login failed: $e',
        originalError: e,
      );
    } finally {
      _generation++;
    }
  }

  /// Update subscriber information
  Future<void> updateSubscriber({
    required String subscriberId,
    required String externalId,
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
  }) async {
    try {
      PushFireLogger.info('Updating subscriber: $subscriberId');

      // Create update data
      final updateData = {
        'data': {
          'id': subscriberId,
          'externalId': externalId,
          if (name != null) 'name': name,
          if (email != null) 'email': email,
          if (phone != null) 'phone': phone,
          if (metadata != null) 'metadata': metadata,
          if (timezone != null) 'timezone': timezone,
        },
      };

      // Make API call
      await _apiClient.patch('update-subscriber', updateData,
          identityHash: await _identityHashStore.hashFor(externalId));

      PushFireLogger.info('Subscriber updated successfully');
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error during subscriber update', e);
      throw PushFireSubscriberException(
        'Subscriber update failed: $e',
        originalError: e,
      );
    }
  }

  /// Logout current subscriber
  ///
  /// Local data is cleared even when the server call fails, and the error
  /// still reaches the caller. When the failure is one a retry can fix
  /// (offline, timeout, 408, 429, 5xx), the SDK keeps the logout in secure
  /// storage and sends it again on start, on resume, and when register-device
  /// says the device still belongs to that subscriber (issue #23).
  Future<void> logoutSubscriber() => _locked(_logoutLocked);

  Future<void> _logoutLocked() async {
    _generation++;
    try {
      PushFireLogger.info('Starting subscriber logout');
      await _deviceService.waitForRegistration();

      // Get current subscriber and device
      final subscriber = await getCurrentSubscriber();
      final deviceId = await _deviceService.getDeviceId();

      if (subscriber?.id == null || deviceId == null) {
        PushFireLogger.warning('No subscriber or device found for logout');
        await clearSubscriberData();
        return;
      }

      // Read the hash before any branch below clears local data.
      final hash = await _identityHashStore.hashFor(subscriber!.externalId);

      // Make API call
      final logoutData = {
        'data': {
          'deviceId': deviceId,
          'subscriberId': subscriber.id!,
        },
      };

      try {
        await _apiClient.post('logout-subscriber', logoutData,
            identityHash: hash);
      } on PushFireApiException catch (e) {
        if (e.isSubscriberDeviceNotFound) {
          // The device no longer belongs to this subscriber (for example
          // after a server-side erase). The server state is already logged
          // out, so clear locally and finish.
          PushFireLogger.info(
              'Device is no longer linked to the subscriber - clearing locally');
        } else if (e.isDeviceNotFound) {
          // The device is gone. A new registration attaches it to an
          // anonymous subscriber, which is the logged-out state, so the
          // logout is not retried.
          PushFireLogger.warning(
              'Device $deviceId not found on the server - re-registering');
          await clearSubscriberData();
          try {
            await _deviceService.recoverAndRetry(e, (_) async {});
          } catch (recoveryError) {
            PushFireLogger.warning(
                'Re-registration after logout failed', recoveryError);
          }
        } else {
          if (isRetryableLogoutError(e)) {
            await _savePendingLogout(
                _PendingLogout(deviceId, subscriber.id!, hash));
          }
          rethrow;
        }
      } catch (e) {
        // A network error, a timeout or an unexpected error.
        if (isRetryableLogoutError(e)) {
          await _savePendingLogout(
              _PendingLogout(deviceId, subscriber.id!, hash));
        }
        rethrow;
      }

      // Clear local data
      await clearSubscriberData();

      PushFireLogger.info('Subscriber logout completed');
    } catch (e) {
      // Single catch (not `on PushFireException { rethrow; }` like the other
      // methods) is deliberate: local data must be cleared on BOTH expected
      // and unexpected failures. Clear first, then rethrow PushFireExceptions
      // (already logged downstream) or wrap-and-log genuinely unexpected ones.
      await clearSubscriberData();

      if (e is PushFireException) {
        rethrow;
      }
      PushFireLogger.error('Unexpected error during subscriber logout', e);
      throw PushFireSubscriberException(
        'Subscriber logout failed: $e',
        originalError: e,
      );
    } finally {
      _generation++;
    }
  }

  /// True for a logout failure that a later retry can fix: no response
  /// (network error, timeout), 408, 429 or 5xx. An identity error, another
  /// 4xx or a 404 is final.
  static bool isRetryableLogoutError(Object error) {
    if (error is PushFireIdentityVerificationException) return false;
    if (error is PushFireNetworkException) return true;
    if (error is PushFireApiException) {
      final status = error.statusCode;
      if (status == null) return true;
      return status >= 500 || status == 408 || status == 429;
    }
    return error is! PushFireException;
  }

  /// Send a stored logout again. Done on success, on
  /// `subscriber_device_not_found`, and on a final error. Kept for the next
  /// try on an error a retry can fix. Dropped when a subscriber is logged in
  /// again. Never throws.
  Future<void> retryPendingLogout() {
    final running = _pendingLogoutRetry;
    if (running != null) return running;
    final retry = _locked(_retryPendingLogoutLocked)
        .catchError((Object e) =>
            PushFireLogger.warning('Pending logout retry failed', e))
        .whenComplete(() => _pendingLogoutRetry = null);
    _pendingLogoutRetry = retry;
    return retry;
  }

  Future<void> _retryPendingLogoutLocked() async {
    final pending = await _readPendingLogout();
    if (pending == null) return;
    if (await getSubscriberId() != null) {
      // A login after the failed logout moved the device to a new session.
      await _deletePendingLogout();
      return;
    }
    try {
      await _sendPendingLogout(pending);
    } catch (e) {
      PushFireLogger.warning('Pending logout failed again - retrying later', e);
    }
  }

  /// Send [pending]. Deletes it on success, on `subscriber_device_not_found`
  /// and on a final error. Throws, and keeps it, on an error a retry can fix.
  Future<void> _sendPendingLogout(_PendingLogout pending) async {
    try {
      await _apiClient.post(
          'logout-subscriber',
          {
            'data': {
              'deviceId': pending.deviceId,
              'subscriberId': pending.subscriberId,
            },
          },
          identityHash: pending.hash);
      PushFireLogger.info('Pending logout confirmed by the server');
    } catch (e) {
      if (isRetryableLogoutError(e)) rethrow;
      PushFireLogger.warning('Pending logout ended: $e');
    }
    await _deletePendingLogout();
  }

  /// The logout that the server has not confirmed, or null. Exposed for
  /// tests.
  Future<({String deviceId, String subscriberId})?> pendingLogout() async {
    final pending = await _readPendingLogout();
    return pending == null
        ? null
        : (deviceId: pending.deviceId, subscriberId: pending.subscriberId);
  }

  Future<_PendingLogout?> _readPendingLogout() async {
    try {
      final raw = await _secureStore.read(pendingLogoutKey);
      return raw == null ? null : _PendingLogout.tryParse(raw);
    } catch (e) {
      PushFireLogger.warning('Could not read the pending logout', e);
      return null;
    }
  }

  Future<void> _savePendingLogout(_PendingLogout pending) async {
    try {
      await _secureStore.write(pendingLogoutKey, pending.encode());
      PushFireLogger.info('Logout saved - the SDK sends it again later');
    } catch (e) {
      PushFireLogger.warning('Could not save the pending logout', e);
    }
  }

  Future<void> _deletePendingLogout() async {
    try {
      await _secureStore.delete(pendingLogoutKey);
    } catch (e) {
      PushFireLogger.warning('Could not delete the pending logout', e);
    }
  }

  /// The subscriber step of a 409 `device_token_exists` recovery (decision
  /// 006). The SDK already uses [deviceId], which has this device's new FCM
  /// token and belongs to [subscriberId]. Never throws; the caller keeps
  /// [deviceId] whatever this step does, and does not retry it.
  ///
  /// - [subscriberId] is the cached subscriber: log it in again, as below.
  /// - Otherwise detach [subscriberId] first: logout-subscriber for
  ///   [deviceId] with no identity hash. The stored hash belongs to the local
  ///   external ID, not to [subscriberId], so sending it would fail.
  ///   `subscriber_device_not_found` counts as detached. Any other error
  ///   (for example 401 `identity_verification_required` when verification is
  ///   on and that subscriber has an external ID, backend decision 052) ends
  ///   the step with one warning: no login, nothing stored. The server keeps
  ///   the device on [subscriberId] until a login with a hash or a logout by
  ///   the app's server.
  /// - Locally anonymous: done. The SDK never takes over [subscriberId].
  /// - Logged in locally: log in again on [deviceId] with the identity hash
  ///   bound to the cached external ID (decision 002) and the cached name,
  ///   email and phone, because login-subscriber overwrites them. Skipped
  ///   when a login or logout ran during the step.
  ///
  /// Never logs in on a device that another subscriber still has: the login
  /// RPC would delete that subscriber or write this external ID onto it.
  ///
  /// Runs inside a registration, so it takes no session lock and does not
  /// wait for the registration.
  Future<void> adoptDeviceOwningToken(
      String deviceId, String? subscriberId) async {
    final generation = _generation;
    try {
      final cached = await getCurrentSubscriber();
      if (subscriberId != null && subscriberId != cached?.id) {
        try {
          await _apiClient.post('logout-subscriber', {
            'data': {'deviceId': deviceId, 'subscriberId': subscriberId},
          });
          PushFireLogger.info(
              'Detached device $deviceId from subscriber $subscriberId');
        } catch (e) {
          if (!(e is PushFireApiException && e.isSubscriberDeviceNotFound)) {
            PushFireLogger.warning(
                'Device $deviceId stays linked to subscriber $subscriberId: '
                'the detach failed. The SDK uses the device and does not log '
                'in on it, because the login would delete or rename that '
                'subscriber. A login with an identity hash moves the device.',
                e);
            return;
          }
        }
      }
      if (cached == null) return;
      if (_generation != generation) {
        PushFireLogger.info('A login or logout ran during the token recovery '
            '- not logging in again');
        return;
      }

      final hash = await _identityHashStore.hashFor(cached.externalId);
      final response = await _apiClient.post(
          'login-subscriber',
          {
            'data': {
              'deviceId': deviceId,
              'externalId': cached.externalId,
              if (cached.name != null) 'name': cached.name,
              if (cached.email != null) 'email': cached.email,
              if (cached.phone != null) 'phone': cached.phone,
            },
          },
          identityHash: hash);
      final newId = _idFrom(response);
      if (newId == null) {
        PushFireLogger.warning('Login on device $deviceId returned no id');
        return;
      }
      if (_generation != generation) return;
      await storeSubscriberData(cached.copyWith(id: newId, deviceId: deviceId));
      PushFireLogger.info('Subscriber logged in again on device $deviceId');
    } catch (e) {
      PushFireLogger.warning(
          'Could not move the subscriber to device $deviceId', e);
    }
  }

  static String? _idFrom(Map<String, dynamic> response) {
    for (final key in const ['id', 'subscriberId']) {
      if (response[key] is String) return response[key] as String;
    }
    final data = response['data'];
    if (data is Map) {
      for (final key in const ['id', 'subscriberId']) {
        if (data[key] is String) return data[key] as String;
      }
    }
    return null;
  }

  /// Get current subscriber from local storage
  Future<Subscriber?> getCurrentSubscriber() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final subscriberJson = prefs.getString(_subscriberDataKey);

      if (subscriberJson == null) {
        return null;
      }

      final data = json.decode(subscriberJson) as Map<String, dynamic>;

      return Subscriber.fromJson(data);
    } catch (e) {
      // The type only: a FormatException quotes the stored JSON, which holds
      // the external ID and profile.
      PushFireLogger.warning(
          'Failed to get current subscriber: ${e.runtimeType}');
      return null;
    }
  }

  /// Check if subscriber is logged in
  Future<bool> isSubscriberLoggedIn() async {
    final subscriber = await getCurrentSubscriber();
    return subscriber?.id != null;
  }

  /// Store subscriber data locally
  Future<void> storeSubscriberData(Subscriber subscriber) async {
    final prefs = await SharedPreferences.getInstance();

    if (subscriber.id != null) {
      await prefs.setString(_subscriberIdKey, subscriber.id!);
    }

    // Store as JSON
    await prefs.setString(_subscriberDataKey, json.encode(subscriber.toJson()));
  }

  /// Clear subscriber data from local storage, including the identity hash
  Future<void> clearSubscriberData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_subscriberIdKey);
    await prefs.remove(_subscriberDataKey);
    await _identityHashStore.clear();
    PushFireLogger.info('Subscriber data cleared');
  }

  /// The identity hash stored for the logged-in subscriber, or null.
  Future<String?> currentIdentityHash() async {
    final subscriber = await getCurrentSubscriber();
    return _identityHashStore.hashFor(subscriber?.externalId);
  }

  /// Replace the identity hash of the logged-in subscriber, for example after
  /// the project's identity secret was rotated. The SDK sends it on the next
  /// subscriber and tag calls.
  ///
  /// Throws [PushFireSubscriberException] when no subscriber is logged in:
  /// pass the hash to [loginSubscriber] instead.
  Future<void> setIdentityHash(String hash) async {
    if (hash.isEmpty) {
      throw ArgumentError.value(hash, 'hash', 'must not be empty');
    }
    final subscriber = await getCurrentSubscriber();
    if (subscriber == null) {
      throw const PushFireSubscriberException(
        'No subscriber logged in. Pass identityHash to loginSubscriber().',
      );
    }
    await _identityHashStore.save(subscriber.externalId, hash);
    PushFireLogger.info('Identity hash updated');
  }

  /// Get stored subscriber ID
  Future<String?> getSubscriberId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_subscriberIdKey);
  }
}

class _PendingLogout {
  final String deviceId;
  final String subscriberId;
  final String? hash;

  const _PendingLogout(this.deviceId, this.subscriberId, this.hash);

  String encode() => json.encode({
        'deviceId': deviceId,
        'subscriberId': subscriberId,
        if (hash != null) 'hash': hash,
      });

  static _PendingLogout? tryParse(String raw) {
    try {
      final decoded = json.decode(raw);
      if (decoded is Map &&
          decoded['deviceId'] is String &&
          decoded['subscriberId'] is String) {
        final hash = decoded['hash'];
        return _PendingLogout(decoded['deviceId'] as String,
            decoded['subscriberId'] as String, hash is String ? hash : null);
      }
    } catch (_) {
      // Unreadable entry: treat as none.
    }
    return null;
  }
}
