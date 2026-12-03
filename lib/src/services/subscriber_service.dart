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
  static const String _subscriberIdKey = 'pushfire_subscriber_id';
  static const String _subscriberDataKey = 'pushfire_subscriber_data';

  /// Called when the server no longer links this device to the cached
  /// subscriber, after the cached subscriber was cleared.
  void Function()? onSubscriberDetached;

  SubscriberService(
    this._apiClient,
    this._deviceService, {
    IdentityHashStore? identityHashStore,
  }) : _identityHashStore = identityHashStore ?? IdentityHashStore() {
    _deviceService.onRegisteredSubscriber = _handleRegisteredSubscriber;
  }

  /// Compare the subscriber id that register-device returned with the cached
  /// one. A different id means the server moved the device to another
  /// subscriber: the cached subscriber was erased, the device was deleted and
  /// registered again, or another session logged out. The cached subscriber
  /// is then stale, so clear it. The SDK does not log in again by itself:
  /// that would recreate a subscriber that was erased on purpose.
  Future<void> _handleRegisteredSubscriber(String? subscriberId) async {
    if (subscriberId == null) return;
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
  }) async {
    try {
      PushFireLogger.info('Starting subscriber login: $externalId');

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

      // Store subscriber data
      await storeSubscriberData(subscriber);
      if (hash != null) {
        await _identityHashStore.save(externalId, hash);
      } else {
        // Drop a hash left by another user.
        await _identityHashStore.clearUnlessFor(externalId);
      }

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
  Future<void> logoutSubscriber() async {
    try {
      PushFireLogger.info('Starting subscriber logout');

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
          rethrow;
        }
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
    }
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
      PushFireLogger.warning('Failed to get current subscriber', e);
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
