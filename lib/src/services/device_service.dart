import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../api/pushfire_api_client.dart';
import '../config/pushfire_config.dart';
import '../exceptions/pushfire_exceptions.dart';
import '../models/device.dart';
import '../models/notification_status.dart';
import '../models/set_notification_result.dart';
import '../utils/logger.dart';

/// Service for managing device registration and updates
class DeviceService {
  final PushFireApiClient _apiClient;
  final PushFireConfig _config;
  static const String _deviceIdKey = 'pushfire_device_id';

  /// SharedPreferences key of the stored device id.
  static const String deviceIdKey = _deviceIdKey;
  static const String _fcmTokenKey = 'pushfire_fcm_token';
  static const String _lastPermissionStatusKey =
      'pushfire_last_permission_status';
  static const String _notificationPreferenceKey =
      'pushfire_notification_preference';

  /// When register-device last succeeded, as milliseconds since the epoch
  /// (UTC), stored as a string. The Swift SDK uses the same key and format.
  static const String lastRegisteredAtKey = 'pushfire_last_registered_at';

  /// The longest time between two register-device calls. The backend marks a
  /// device whose FCM token fails as invalidated; register-device clears the
  /// mark. A device that calls it daily is never purged as dead while the app
  /// is in use.
  static const Duration reRegisterInterval = Duration(hours: 24);

  /// When register-device or update-device last succeeded, as milliseconds
  /// since the epoch (UTC), stored as a string. Throttles the session ping.
  /// The Swift SDK uses the same key and format.
  static const String lastDeviceActivityAtKey =
      'pushfire_last_device_activity_at';

  /// The shortest time between two session pings. Each successful device call
  /// gives the backend an activity sample (at most one per UTC hour), from
  /// which Optimal delivery learns the subscriber's best push hour.
  static const Duration sessionPingInterval = Duration(minutes: 30);

  /// The first wait after a failed device recovery. It doubles on each further
  /// failure, up to [maxRecoveryBackoff].
  static const Duration initialRecoveryBackoff = Duration(seconds: 30);
  static const Duration maxRecoveryBackoff = Duration(hours: 1);

  @visibleForTesting
  final Future<bool> Function()? isPushNotificationEnabledOverride;
  @visibleForTesting
  final Future<Map<String, String>> Function()? getDeviceInfoOverride;
  @visibleForTesting
  final Future<String?> Function()? getFcmTokenOverride;
  @visibleForTesting
  final Future<bool> Function()? openAppSettingsOverride;

  /// Replaces the platform time zone lookup in tests. Return null, or throw,
  /// to test the path that leaves the field out.
  @visibleForTesting
  final Future<String?> Function()? getTimezoneOverride;

  /// The current time. Injectable so tests control the 24-hour check.
  final DateTime Function() _clock;

  /// The wait before a recovery re-registers the device.
  final Duration _recoveryDelay;

  /// Called after every successful register-device call with the subscriber
  /// id the server returned for this device, and the session generation read
  /// before the request went out. [SubscriberService] uses it to drop a
  /// cached subscriber that the device no longer belongs to, and ignores a
  /// reply whose generation is older than the latest login or logout.
  Future<void> Function(String? subscriberId, int generation)?
      onRegisteredSubscriber;

  /// The current session generation. [SubscriberService] changes it at the
  /// start and the end of each login and logout. See issue #23.
  int Function()? sessionGeneration;

  /// Called when update-device answers 409 `device_token_exists` and
  /// register-device returned the device that already has the token. Returns
  /// true when the SDK may use that device. [SubscriberService] detaches a
  /// foreign subscriber and logs the local subscriber in again first
  /// (decision 006). It must not wait for a registration: it runs inside one.
  Future<bool> Function(String deviceId, String? subscriberId)?
      onTokenOwnedByAnotherDevice;

  /// FCM tokens for which this session already tried the 409 recovery. One
  /// attempt per token per session, so a refused recovery never loops.
  final Set<String> _tokenConflictAttempts = <String>{};

  DeviceService(
    this._apiClient,
    this._config, {
    this.isPushNotificationEnabledOverride,
    this.getDeviceInfoOverride,
    this.getFcmTokenOverride,
    this.openAppSettingsOverride,
    this.getTimezoneOverride,
    @visibleForTesting DateTime Function()? clock,
    @visibleForTesting Duration recoveryDelay = const Duration(seconds: 1),
  })  : _clock = clock ?? DateTime.now,
        _recoveryDelay = recoveryDelay;

  /// Recovery backoff state. See [_beginRecovery].
  int _recoveryFailures = 0;
  DateTime? _recoveryBlockedUntil;

  /// The registration currently in flight, if any. See [registerDevice].
  Future<Device>? _inFlightRegistration;

  /// The session ping currently in flight, if any. See [sessionPing].
  Future<bool>? _inFlightPing;

  /// Register or update device automatically.
  ///
  /// Single-flight: registration reads the stored device id, makes a network
  /// round trip, then writes the id back. Two callers entering before either
  /// writes would both see no stored id, both POST, and create two device rows
  /// for one device — the second write wins locally, orphaning the first row
  /// server-side while it still holds the same FCM token. Concurrent callers
  /// therefore join the in-flight registration instead of starting a second.
  ///
  /// Reachable concurrently from auto-registration at init, the FCM
  /// token-refresh handler, the foreground permission check, and
  /// [requestNotificationPermission].
  Future<Device> registerDevice() {
    final existing = _inFlightRegistration;
    if (existing != null) {
      PushFireLogger.info(
          'Device registration already in progress - joining it');
      return existing;
    }

    final registration = _runRegistration();
    _inFlightRegistration = registration;
    return registration;
  }

  /// Waits for the registration in flight, if any. Never throws.
  ///
  /// Login and logout call it first, so a register-device reply that left
  /// before them cannot change the session they set up (issue #23).
  Future<void> waitForRegistration() async {
    final registration = _inFlightRegistration;
    if (registration == null) return;
    try {
      await registration;
    } catch (_) {
      // The caller only waits. The registration reports its own error.
    }
  }

  /// Wraps [_performRegistration] so the guard is released on both success and
  /// failure — a failed attempt must not wedge every later caller.
  Future<Device> _runRegistration() async {
    try {
      return await _performRegistration();
    } finally {
      _inFlightRegistration = null;
    }
  }

  Future<Device> _performRegistration() async {
    try {
      PushFireLogger.info('Starting device registration');

      // Get FCM token
      final fcmToken = await _getFcmToken();
      if (fcmToken == null) {
        throw const PushFireDeviceException('Failed to get FCM token');
      }

      // Get device information
      final deviceInfo = await _getDeviceInfo();

      // Compute effective notification state from OS permission and saved preference
      final osPermission = await _isPushNotificationEnabled();
      final savedPreference = await _getSavedNotificationPreference();
      final effectiveEnabled = osPermission && (savedPreference ?? true);

      // Create device object
      final device = Device(
        fcmToken: fcmToken,
        os: deviceInfo['os']!,
        osVersion: deviceInfo['osVersion']!,
        language: deviceInfo['language']!,
        manufacturer: deviceInfo['manufacturer']!,
        model: deviceInfo['model']!,
        appVersion: deviceInfo['appVersion']!,
        pushNotificationEnabled: effectiveEnabled,
        timezone: await _getTimezone(),
      );

      PushFireLogger.logDeviceInfo(device.toJson());

      // Check if device is already registered
      final prefs = await SharedPreferences.getInstance();
      final existingDeviceId = prefs.getString(_deviceIdKey);
      final lastFcmToken = prefs.getString(_fcmTokenKey);
      final lastPermissionStatus = await _getLastPermissionStatus();

      Device registeredDevice;
      // True once this run has called register-device successfully.
      var calledRegister = false;

      if (existingDeviceId != null && lastFcmToken == fcmToken) {
        // Device already registered with same FCM token
        // Check if permission status changed - if so, update device
        // Compare like for like: lastPermissionStatus is the raw OS
        // permission (see _savePermissionStatus below), so it must be
        // compared against the raw osPermission, not the effective value.
        if (lastPermissionStatus != null &&
            lastPermissionStatus != osPermission) {
          PushFireLogger.info(
              'Device permission status changed - updating device with ID: $existingDeviceId');
          final result = await _updateDeviceRecoveringInPlace(
              device.copyWith(id: existingDeviceId));
          registeredDevice = result.device;
          calledRegister = result.reRegistered;
        } else {
          PushFireLogger.info(
              'Device already registered with ID: $existingDeviceId');
          registeredDevice = device.copyWith(id: existingDeviceId);
        }

        // Daily re-register: register-device is idempotent for the same token
        // and clears the server's invalidated mark. Only when the token is
        // unchanged: a POST with a new token would create a second device row.
        if (!calledRegister && await isRegistrationDue()) {
          PushFireLogger.info('Daily device re-registration is due');
          registeredDevice = await _registerNewDevice(device);
          calledRegister = true;
        }
      } else if (existingDeviceId != null) {
        // Device registered but FCM token changed - update
        PushFireLogger.info('Updating device with new FCM token');
        try {
          final result = await _updateDeviceRecoveringInPlace(
              device.copyWith(id: existingDeviceId));
          registeredDevice = result.device;
        } on PushFireApiException catch (e) {
          if (!e.isDeviceTokenExists) rethrow;
          registeredDevice = await _adoptDeviceOwningToken(device, e);
        }
      } else {
        // New device registration
        PushFireLogger.info('Registering new device');
        registeredDevice = await _registerNewDevice(device);
        // Save the default preference on first registration only. A
        // recovery also lands here, and must keep an existing opt-out.
        if (savedPreference == null) {
          await _saveNotificationPreference(true);
        }
      }

      // Save device info
      await prefs.setString(_deviceIdKey, registeredDevice.id!);
      await prefs.setString(_fcmTokenKey, fcmToken);

      // Save current OS permission status (raw, not effective value)
      await _savePermissionStatus(osPermission);

      PushFireLogger.info(
          'Device registration completed: ${registeredDevice.id}');
      return registeredDevice;
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error during device registration', e);
      throw PushFireDeviceException('Device registration failed: $e',
          originalError: e);
    }
  }

  /// Whether register-device is due: never called, called more than
  /// [reRegisterInterval] ago, or the stored time is in the future (the clock
  /// moved back) or unreadable.
  Future<bool> isRegistrationDue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(lastRegisteredAtKey);
    final millis = raw == null ? null : int.tryParse(raw);
    if (millis == null) return true;
    final last = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    final now = _clock().toUtc();
    // A time more than a minute ahead means the clock moved back: re-register.
    if (last.difference(now) > const Duration(minutes: 1)) return true;
    return now.difference(last) >= reRegisterInterval;
  }

  /// Register the device with register-device and record the time.
  ///
  /// The server answers with the device id and the id of the subscriber the
  /// device belongs to. For a known token it returns the existing ids.
  Future<Device> _registerNewDevice(Device device) async {
    final generation = sessionGeneration?.call() ?? 0;
    final result = await _postRegisterDevice(device);
    try {
      await onRegisteredSubscriber?.call(result.subscriberId, generation);
    } catch (e) {
      PushFireLogger.warning('Subscriber check after registration failed', e);
    }
    return result.device;
  }

  /// Update-device answered 409 `device_token_exists`: another device row in
  /// the project has the new FCM token (decision 006, option A). Register the
  /// token, which returns that device and its subscriber, and use that device
  /// when [onTokenOwnedByAnotherDevice] allows it.
  ///
  /// One attempt per token per session. When the attempt is refused or
  /// fails, [original] is rethrown and the stored device id stays as it was.
  Future<Device> _adoptDeviceOwningToken(
      Device device, PushFireApiException original) async {
    if (!_tokenConflictAttempts.add(device.fcmToken)) {
      PushFireLogger.warning(
          'Another device already has this FCM token, and this session '
          'already tried to use it - keeping the stored device');
      throw original;
    }
    PushFireLogger.warning('Another device already has this FCM token - '
        'registering the token to use that device');
    final generation = sessionGeneration?.call() ?? 0;
    final registered = await _postRegisterDevice(device);
    final deviceId = registered.device.id!;

    var allowed = true;
    final resolve = onTokenOwnedByAnotherDevice;
    if (resolve != null) {
      try {
        allowed = await resolve(deviceId, registered.subscriberId);
      } catch (e) {
        PushFireLogger.warning(
            'Could not move the session to device $deviceId', e);
        allowed = false;
      }
    }
    if (!allowed) {
      PushFireLogger.warning(
          'Not using device $deviceId - keeping the stored device');
      throw original;
    }
    if ((sessionGeneration?.call() ?? 0) != generation) {
      PushFireLogger.warning(
          'A login or logout ran during the token recovery - keeping the '
          'stored device');
      throw original;
    }
    PushFireLogger.info('Using device $deviceId, which has this FCM token');
    return registered.device;
  }

  /// POST register-device. Stores the registration and activity times.
  /// Returns the device with its id and the subscriber id from the reply.
  Future<({Device device, String? subscriberId})> _postRegisterDevice(
      Device device) async {
    try {
      final deviceData = {'data': _withoutId(device).toJson()};
      final response = await _apiClient.post('register-device', deviceData);

      // Extract device ID from response
      String? deviceId;
      if (response.containsKey('id')) {
        deviceId = response['id'] as String;
      } else if (response.containsKey('deviceId')) {
        deviceId = response['deviceId'] as String;
      } else if (response.containsKey('data') && response['data'] is Map) {
        final data = response['data'] as Map<String, dynamic>;
        deviceId = data['id'] as String? ?? data['deviceId'] as String?;
      }

      if (deviceId == null) {
        throw const PushFireDeviceException(
            'Device registration succeeded but no device ID returned');
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(lastRegisteredAtKey,
          _clock().toUtc().millisecondsSinceEpoch.toString());
      await _recordDeviceActivity();

      return (
        device: device.copyWith(id: deviceId),
        subscriberId: _stringField(response, 'subscriberId'),
      );
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error registering new device', e);
      throw PushFireDeviceException('Failed to register device: $e',
          originalError: e);
    }
  }

  static String? _stringField(Map<String, dynamic> response, String key) {
    final value = response[key];
    if (value is String) return value;
    final data = response['data'];
    if (data is Map && data[key] is String) return data[key] as String;
    return null;
  }

  static Device _withoutId(Device device) => Device(
        fcmToken: device.fcmToken,
        os: device.os,
        osVersion: device.osVersion,
        language: device.language,
        manufacturer: device.manufacturer,
        model: device.model,
        appVersion: device.appVersion,
        pushNotificationEnabled: device.pushNotificationEnabled,
        timezone: device.timezone,
      );

  /// Throws [original] when a recent recovery failed and the backoff has not
  /// run out. Otherwise waits [_recoveryDelay].
  Future<void> _beginRecovery(PushFireApiException original) async {
    final blockedUntil = _recoveryBlockedUntil;
    if (blockedUntil != null && _clock().isBefore(blockedUntil)) {
      PushFireLogger.warning(
          'Device recovery skipped: backing off until $blockedUntil');
      throw original;
    }
    if (_recoveryDelay > Duration.zero) {
      await Future<void>.delayed(_recoveryDelay);
    }
  }

  void _recoverySucceeded() {
    _recoveryFailures = 0;
    _recoveryBlockedUntil = null;
  }

  void _recoveryFailed() {
    _recoveryFailures++;
    var wait =
        initialRecoveryBackoff * (1 << (_recoveryFailures - 1).clamp(0, 16));
    if (wait > maxRecoveryBackoff) wait = maxRecoveryBackoff;
    _recoveryBlockedUntil = _clock().add(wait);
  }

  /// PATCH update-device. Inside a registration, recover from a 404
  /// `device_not_found` without re-entering [registerDevice] (that would join
  /// this registration and never finish): clear the id, call register-device,
  /// then retry the PATCH once with the new id.
  Future<({Device device, bool reRegistered})> _updateDeviceRecoveringInPlace(
      Device device) async {
    try {
      return (device: await _updateDevice(device), reRegistered: false);
    } on PushFireApiException catch (e) {
      if (!e.isDeviceNotFound) rethrow;
      PushFireLogger.warning(
          'Device ${device.id} not found on the server - re-registering');
      await _beginRecovery(e);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_deviceIdKey);
        final registered = await _registerNewDevice(device);
        await prefs.setString(_deviceIdKey, registered.id!);
        final retried = await _updateDevice(registered);
        _recoverySucceeded();
        return (device: retried, reRegistered: true);
      } catch (_) {
        _recoveryFailed();
        rethrow;
      }
    }
  }

  /// Recover from a 404 `device_not_found` outside a registration (login,
  /// logout, notification preference): clear the stored device id, register
  /// the device again with the current token, then run [retry] once with the
  /// new device.
  ///
  /// At most one recovery per operation: [retry] must not recover again. If
  /// the registration or the retry fails, later recoveries wait with
  /// exponential backoff and rethrow [original] in the meantime. The stored
  /// device id stays cleared, because the server said it does not exist; the
  /// next registration then creates a new device.
  Future<T> recoverAndRetry<T>(
    PushFireApiException original,
    Future<T> Function(Device device) retry,
  ) async {
    await _beginRecovery(original);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_deviceIdKey);
      final device = await registerDevice();
      final result = await retry(device);
      _recoverySucceeded();
      return result;
    } on PushFireIdentityVerificationException {
      // The device came back; the retried call was refused for its identity
      // hash. That is not a recovery failure, so no backoff. The caller gets
      // the typed error and nothing retries it.
      _recoverySucceeded();
      rethrow;
    } catch (_) {
      _recoveryFailed();
      rethrow;
    }
  }

  /// Update existing device
  Future<Device> _updateDevice(Device device) async {
    try {
      final deviceData = {'data': device.toJson()};
      await _apiClient.patch('update-device', deviceData);
      await _recordDeviceActivity();
      return device;
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error updating device', e);
      throw PushFireDeviceException('Failed to update device: $e',
          originalError: e);
    }
  }

  /// Store the time of a successful register-device or update-device call.
  /// A storage failure is logged and never fails the call itself.
  Future<void> _recordDeviceActivity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(lastDeviceActivityAtKey,
          _clock().toUtc().millisecondsSinceEpoch.toString());
    } catch (e) {
      PushFireLogger.warning('Failed to store the device activity time', e);
    }
  }

  /// Whether a session ping is due: no device call recorded, the last one
  /// [sessionPingInterval] or more ago, or the stored time is in the future
  /// (the clock moved back) or unreadable.
  Future<bool> isSessionPingDue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(lastDeviceActivityAtKey);
    final millis = raw == null ? null : int.tryParse(raw);
    if (millis == null) return true;
    final last = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    final now = _clock().toUtc();
    if (last.difference(now) > const Duration(minutes: 1)) return true;
    return now.difference(last) >= sessionPingInterval;
  }

  /// Send the full device body to update-device so the backend records an
  /// activity sample for Optimal delivery. The app calls this on resume.
  ///
  /// Sends nothing when no device is registered, when a registration is in
  /// flight (it records activity itself), or when a device call succeeded in
  /// the last [sessionPingInterval]. Uses the stored FCM token: fetching a
  /// fresh one could show the permission prompt. A 404 `device_not_found`
  /// goes through [recoverAndRetry].
  ///
  /// Never throws. Returns true when update-device succeeded.
  Future<bool> sessionPing() {
    final existing = _inFlightPing;
    if (existing != null) return existing.then((_) => false);
    final ping = _runSessionPing();
    _inFlightPing = ping;
    return ping;
  }

  Future<bool> _runSessionPing() async {
    try {
      return await _performSessionPing();
    } catch (e) {
      PushFireLogger.warning('Session ping failed', e);
      return false;
    } finally {
      _inFlightPing = null;
    }
  }

  Future<bool> _performSessionPing() async {
    if (_inFlightRegistration != null) return false;

    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString(_deviceIdKey);
    final fcmToken = prefs.getString(_fcmTokenKey);
    if (deviceId == null || fcmToken == null) return false;
    if (!await isSessionPingDue()) return false;

    final deviceInfo = await _getDeviceInfo();
    final osPermission = await _isPushNotificationEnabled();
    final savedPreference = await _getSavedNotificationPreference();
    final device = Device(
      id: deviceId,
      fcmToken: fcmToken,
      os: deviceInfo['os']!,
      osVersion: deviceInfo['osVersion']!,
      language: deviceInfo['language']!,
      manufacturer: deviceInfo['manufacturer']!,
      model: deviceInfo['model']!,
      appVersion: deviceInfo['appVersion']!,
      // The effective value, as registration sends it. The raw OS value would
      // turn a device that the app opted out back on at the server.
      pushNotificationEnabled: osPermission && (savedPreference ?? true),
      timezone: await _getTimezone(),
    );

    PushFireLogger.info('Sending session ping for device $deviceId');
    try {
      await _updateDevice(device);
    } on PushFireApiException catch (e) {
      if (!e.isDeviceNotFound) rethrow;
      PushFireLogger.warning(
          'Device $deviceId not found on the server - re-registering');
      await recoverAndRetry(
          e, (recovered) => _updateDevice(device.copyWith(id: recovered.id)));
    }
    return true;
  }

  /// The device's IANA time zone, or null when it cannot be read.
  ///
  /// Dart's `DateTime.timeZoneName` gives abbreviations such as "PST", which
  /// are not IANA names, so the SDK asks the platform through
  /// flutter_timezone.
  Future<String?> _getTimezone() async {
    try {
      final Object? value = getTimezoneOverride != null
          ? await getTimezoneOverride!()
          : await FlutterTimezone.getLocalTimezone();
      return timezoneIdentifier(value);
    } catch (e) {
      PushFireLogger.warning('Failed to read the device time zone', e);
      return null;
    }
  }

  /// The IANA name from a flutter_timezone result. Version 4 returns a
  /// `String`; version 5 returns a `TimezoneInfo` with an `identifier`. The
  /// SDK accepts both majors, so it reads either shape. Returns null for an
  /// empty or unknown value.
  @visibleForTesting
  static String? timezoneIdentifier(Object? value) {
    Object? id = value;
    if (value != null && value is! String) {
      try {
        id = (value as dynamic).identifier;
      } catch (_) {
        return null;
      }
    }
    if (id is! String) return null;
    final trimmed = id.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Get FCM token
  Future<String?> _getFcmToken() async {
    // Testing override takes precedence; otherwise honor an integrator-supplied
    // override from PushFireConfig (e.g. an APNS-aware fetcher on iOS).
    final override = getFcmTokenOverride ?? _config.getFcmTokenOverride;
    if (override != null) {
      return override();
    }
    try {
      final messaging = FirebaseMessaging.instance;

      // Request permission if enabled in config
      if (_config.requestNotificationPermission) {
        // For Android 13+ (API 33+), use permission_handler for accurate checking
        if (Platform.isAndroid) {
          final isAndroid13Plus = await _isAndroid13OrHigher();
          if (isAndroid13Plus) {
            final permissionStatus = await Permission.notification.status;
            PushFireLogger.info(
                'Android 13+ notification permission status: $permissionStatus');

            // Request permission if not granted
            if (!permissionStatus.isGranted) {
              PushFireLogger.info(
                  'Requesting notification permission on Android 13+');
              final result = await Permission.notification.request();
              PushFireLogger.info(
                  'Android 13+ permission request result: $result');

              if (result.isGranted) {
                PushFireLogger.info(
                    'Notification permission granted on Android 13+');
              } else if (result.isPermanentlyDenied) {
                PushFireLogger.warning(
                    'Notification permission permanently denied on Android 13+');
              } else {
                PushFireLogger.warning(
                    'Notification permission denied on Android 13+');
              }
            } else {
              PushFireLogger.info(
                  'Notification permission already granted on Android 13+');
            }
          } else {
            // For older Android versions, use Firebase Messaging
            await _requestPermissionWithFirebaseMessaging(messaging);
          }
        } else {
          // For iOS, use Firebase Messaging
          await _requestPermissionWithFirebaseMessaging(messaging);
        }
      } else {
        PushFireLogger.info(
            'Automatic permission request disabled in configuration');
        // Fix B: even with the prompt disabled, optionally ensure iOS registers
        // for remote notifications so an APNS token can arrive (without showing
        // the authorization dialog).
        if (Platform.isIOS && _config.iosRegisterWithoutPrompt) {
          await _ensureIosApnsRegistrationWithoutPrompt(messaging);
        }
      }

      // Fix A: on iOS the APNS token is delivered asynchronously by Apple after
      // registerForRemoteNotifications. Calling getToken() before it lands
      // throws [firebase_messaging/apns-token-not-set]. Wait for it first, and
      // if it never arrives (simulator/offline, or registration was never
      // triggered) skip getToken() and return null so auto-registration doesn't
      // hard-fail — the device will register later via onTokenRefresh.
      if (Platform.isIOS) {
        final apnsToken = await _waitForApnsToken(messaging);
        if (apnsToken == null) {
          PushFireLogger.warning(
              'APNS token not available yet - skipping FCM token fetch. '
              'Device will register once the token arrives (onTokenRefresh).');
          return null;
        }
      }

      // Get token regardless of permission status (for manual permission grants)
      // getToken is deprecated in firebase_messaging 17 in favour of
      // register()/onRegistered, which yield a Firebase Installation ID, not
      // an FCM token, and do not exist before 17. PushFire sends to FCM
      // tokens and supports 15.x-17.x, so it keeps getToken.
      // ignore: deprecated_member_use
      final token = await messaging.getToken();
      if (token != null) {
        PushFireLogger.logFcmToken(token);
      }

      return token;
    } catch (e) {
      PushFireLogger.error('Failed to get FCM token', e);
      return null;
    }
  }

  /// iOS only: poll for the APNS token that Apple delivers asynchronously after
  /// `registerForRemoteNotifications`. Returns null if it does not arrive within
  /// the retry window (e.g. simulator, offline, or registration never
  /// triggered).
  Future<String?> _waitForApnsToken(
    FirebaseMessaging messaging, {
    int maxRetries = 10,
    Duration interval = const Duration(milliseconds: 500),
  }) async {
    var apns = await messaging.getAPNSToken();
    var retries = 0;
    while (apns == null && retries < maxRetries) {
      await Future<void>.delayed(interval);
      apns = await messaging.getAPNSToken();
      retries++;
    }
    if (apns == null) {
      PushFireLogger.warning(
          'APNS token still null after ${maxRetries * interval.inMilliseconds}ms');
    }
    return apns;
  }

  /// iOS only: request *provisional* authorization so the OS calls
  /// `registerForRemoteNotifications` (making an APNS token available) WITHOUT
  /// showing the interruptive permission dialog.
  ///
  /// Provisional authorization delivers notifications quietly to Notification
  /// Center; it is not the same as "no authorization". Only acts while the user
  /// has not yet made an explicit choice (status notDetermined) so it never
  /// overrides an existing decision.
  Future<void> _ensureIosApnsRegistrationWithoutPrompt(
      FirebaseMessaging messaging) async {
    try {
      final settings = await messaging.getNotificationSettings();
      if (settings.authorizationStatus == AuthorizationStatus.notDetermined) {
        PushFireLogger.info(
            'Requesting provisional authorization to trigger APNS registration without a prompt');
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
          provisional: true,
        );
      } else {
        PushFireLogger.info(
            'Skipping provisional registration - authorization already ${settings.authorizationStatus}');
      }
    } catch (e) {
      PushFireLogger.warning(
          'Failed to ensure iOS APNS registration without prompt', e);
    }
  }

  /// Request permission using Firebase Messaging (for iOS and older Android)
  Future<void> _requestPermissionWithFirebaseMessaging(
      FirebaseMessaging messaging) async {
    try {
      var settings = await messaging.getNotificationSettings();

      final shouldRequest =
          settings.authorizationStatus == AuthorizationStatus.notDetermined;

      if (shouldRequest) {
        PushFireLogger.info(
            'Requesting notification permission via Firebase Messaging (status: ${settings.authorizationStatus})');

        settings = await _requestPermissionWithPlatformSettings(messaging);
        logPermissionResult(settings.authorizationStatus);
      } else if (settings.authorizationStatus ==
          AuthorizationStatus.authorized) {
        PushFireLogger.info('Notification permission already granted');
      } else {
        PushFireLogger.info(
            'Notification permission status: ${settings.authorizationStatus} - not requesting');
      }
    } catch (e) {
      PushFireLogger.error(
          'Failed to request permission via Firebase Messaging', e);
    }
  }

  /// Check if push notifications are enabled
  Future<bool> _isPushNotificationEnabled() async {
    if (isPushNotificationEnabledOverride != null) {
      return isPushNotificationEnabledOverride!();
    }
    try {
      // For Android 13+ (API 33+), use permission_handler for accurate status
      if (Platform.isAndroid) {
        final isAndroid13Plus = await _isAndroid13OrHigher();
        if (isAndroid13Plus) {
          final status = await Permission.notification.status;
          PushFireLogger.info(
              'Android 13+ notification permission status: $status');
          return status.isGranted;
        }
      }

      // For iOS and older Android versions, use Firebase Messaging
      // Both 'authorized' and 'provisional' are considered enabled
      // (provisional is iOS-specific and allows quiet notifications)
      final messaging = FirebaseMessaging.instance;
      final settings = await messaging.getNotificationSettings();
      return settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional;
    } catch (e) {
      PushFireLogger.warning('Failed to check push notification status', e);
      return false;
    }
  }

  /// Get device information
  Future<Map<String, String>> _getDeviceInfo() async {
    if (getDeviceInfoOverride != null) {
      return getDeviceInfoOverride!();
    }
    final deviceInfoPlugin = DeviceInfoPlugin();
    final packageInfo = await PackageInfo.fromPlatform();

    if (Platform.isAndroid) {
      final androidInfo = await deviceInfoPlugin.androidInfo;
      return {
        'os': 'android',
        'osVersion': androidInfo.version.release,
        'language': Platform.localeName,
        'manufacturer': androidInfo.manufacturer,
        'model': androidInfo.model,
        'appVersion': packageInfo.version,
      };
    } else if (Platform.isIOS) {
      final iosInfo = await deviceInfoPlugin.iosInfo;
      return {
        'os': 'ios',
        'osVersion': iosInfo.systemVersion,
        'language': Platform.localeName,
        'manufacturer': 'Apple',
        'model': iosInfo.model,
        'appVersion': packageInfo.version,
      };
    } else {
      throw const PushFireDeviceException('Unsupported platform');
    }
  }

  /// Check if Android version requires runtime permission (API 33+)
  Future<bool> _isAndroid13OrHigher() async {
    if (!Platform.isAndroid) return false;
    try {
      final deviceInfoPlugin = DeviceInfoPlugin();
      final androidInfo = await deviceInfoPlugin.androidInfo;
      return androidInfo.version.sdkInt >= 33;
    } catch (e) {
      PushFireLogger.warning('Failed to check Android version', e);
      return false;
    }
  }

  /// Manually request notification permissions
  /// Returns true if permission was granted, false otherwise
  Future<bool> requestNotificationPermission() async {
    try {
      PushFireLogger.info('Manually requesting notification permission');

      bool isGranted = false;

      // For Android 13+ (API 33+), use permission_handler
      if (Platform.isAndroid) {
        final isAndroid13Plus = await _isAndroid13OrHigher();
        if (isAndroid13Plus) {
          PushFireLogger.info(
              'Requesting notification permission on Android 13+ using permission_handler');
          final status = await Permission.notification.request();
          isGranted = status.isGranted;

          PushFireLogger.info(
              'Android 13+ permission request result: $status (granted: $isGranted)');

          if (status.isPermanentlyDenied) {
            PushFireLogger.warning(
                'Notification permission permanently denied - user needs to enable in settings');
          }
        } else {
          // For older Android versions, use Firebase Messaging
          final messaging = FirebaseMessaging.instance;
          final settings =
              await _requestPermissionWithPlatformSettings(messaging);
          logPermissionResult(settings.authorizationStatus);
          isGranted = settings.authorizationStatus ==
                  AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional;
        }
      } else {
        // For iOS, use Firebase Messaging
        final messaging = FirebaseMessaging.instance;
        final settings =
            await _requestPermissionWithPlatformSettings(messaging);
        logPermissionResult(settings.authorizationStatus);
        isGranted =
            settings.authorizationStatus == AuthorizationStatus.authorized ||
                settings.authorizationStatus == AuthorizationStatus.provisional;
      }

      if (isGranted) {
        PushFireLogger.info(
            'Manual notification permission granted - re-registering device');
        // Re-register device to update permission status
        await registerDevice();
      }

      return isGranted;
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error(
          'Unexpected error requesting notification permission', e);
      throw PushFireDeviceException(
          'Failed to request notification permission: $e',
          originalError: e);
    }
  }

  /// Set the notification preference for this device.
  ///
  /// - If [enabled] is true and OS permission is denied, returns
  ///   [SetNotificationResult.systemPermissionDenied] without making a server call.
  /// - If [enabled] is false, always saves and PATCHes the server.
  /// - Short-circuits if the preference already matches (except when enabling
  ///   with OS permission denied — always returns systemPermissionDenied).
  ///
  /// Throws [PushFireDeviceException] if no device is registered.
  Future<SetNotificationResult> setNotificationEnabled(bool enabled) async {
    try {
      PushFireLogger.info('Setting notification enabled: $enabled');

      // Check OS permission first when enabling
      if (enabled) {
        final osPermission = await _isPushNotificationEnabled();
        if (!osPermission) {
          PushFireLogger.warning(
              'Cannot enable notifications - OS permission is denied');
          return SetNotificationResult.systemPermissionDenied;
        }
      }

      // Short-circuit if preference already matches
      final currentPreference = await _getSavedNotificationPreference();
      if (currentPreference == enabled) {
        PushFireLogger.info(
            'Notification preference already set to $enabled - no change needed');
        return SetNotificationResult.success;
      }

      // Get device ID — required for PATCH
      final deviceId = await getDeviceId();
      if (deviceId == null) {
        throw const PushFireDeviceException(
            'Cannot set notification preference - no device registered');
      }

      // PATCH server
      final prefs = await SharedPreferences.getInstance();
      final fcmToken = prefs.getString(_fcmTokenKey);
      if (fcmToken == null) {
        throw const PushFireDeviceException(
            'Cannot set notification preference - no FCM token available');
      }

      final deviceInfo = await _getDeviceInfo();
      final device = Device(
        id: deviceId,
        fcmToken: fcmToken,
        os: deviceInfo['os']!,
        osVersion: deviceInfo['osVersion']!,
        language: deviceInfo['language']!,
        manufacturer: deviceInfo['manufacturer']!,
        model: deviceInfo['model']!,
        appVersion: deviceInfo['appVersion']!,
        pushNotificationEnabled: enabled,
        timezone: await _getTimezone(),
      );

      try {
        await _updateDevice(device);
      } on PushFireApiException catch (e) {
        if (!e.isDeviceNotFound) rethrow;
        PushFireLogger.warning(
            'Device $deviceId not found on the server - re-registering');
        // One retry, with the new id.
        await recoverAndRetry(
            e, (recovered) => _updateDevice(device.copyWith(id: recovered.id)));
      }

      // Persist locally only after the server confirms. If the PATCH
      // throws, local state must not diverge from the server, otherwise a
      // retry would short-circuit above and report success without ever
      // contacting the server again.
      await _saveNotificationPreference(enabled);

      PushFireLogger.info('Notification preference updated to $enabled');
      return SetNotificationResult.success;
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error(
          'Unexpected error setting notification preference', e);
      throw PushFireDeviceException('Failed to set notification preference: $e',
          originalError: e);
    }
  }

  /// Get the current notification status.
  ///
  /// Returns OS-level permission and the PushFire preference.
  /// Does not require a registered device — reads OS permission directly
  /// and saved preference from SharedPreferences.
  Future<NotificationStatus> getNotificationStatus() async {
    try {
      final osPermission = await _isPushNotificationEnabled();
      final savedPreference = await _getSavedNotificationPreference();
      return NotificationStatus(
        isPermissionGranted: osPermission,
        isEnabled: savedPreference ?? true,
      );
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error getting notification status', e);
      throw PushFireDeviceException('Failed to get notification status: $e',
          originalError: e);
    }
  }

  /// Open the OS settings page for this app.
  ///
  /// Use this when the OS notification permission has been permanently denied
  /// and re-requesting no longer shows a system prompt — the only way for the
  /// user to grant it is through the settings app.
  ///
  /// Returns true if the settings page was opened successfully.
  Future<bool> openNotificationSettings() async {
    if (openAppSettingsOverride != null) {
      return openAppSettingsOverride!();
    }
    try {
      final opened = await openAppSettings();
      PushFireLogger.info('Opened app settings: $opened');
      return opened;
    } catch (e) {
      PushFireLogger.warning('Failed to open app settings', e);
      return false;
    }
  }

  /// Get stored device ID
  Future<String?> getDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_deviceIdKey);
  }

  /// Clear device data from local storage
  Future<void> clearDeviceData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_deviceIdKey);
    await prefs.remove(_fcmTokenKey);
    await prefs.remove(_lastPermissionStatusKey);
    await prefs.remove(_notificationPreferenceKey);
    await prefs.remove(lastRegisteredAtKey);
    await prefs.remove(lastDeviceActivityAtKey);
    PushFireLogger.info('Device data cleared');
  }

  /// Check for permission status changes and handle based on saved preference.
  ///
  /// - OS revoked: always PATCH server false
  /// - OS re-granted + saved preference true: PATCH server true (restore)
  /// - OS re-granted + saved preference false: do nothing (dev opted out)
  /// - No change: do nothing
  ///
  /// Returns the registered Device if server was updated, null otherwise.
  Future<Device?> checkAndHandlePermissionStatusChange() async {
    try {
      final currentOsPermission = await _isPushNotificationEnabled();
      final lastOsPermission = await _getLastPermissionStatus();

      // If we don't have a last status, save current and return
      if (lastOsPermission == null) {
        await _savePermissionStatus(currentOsPermission);
        return null;
      }

      // No change in OS permission — do nothing
      if (lastOsPermission == currentOsPermission) {
        return null;
      }

      // OS permission changed. Do NOT persist the new status here:
      // registerDevice() compares the incoming value against the saved
      // last-known status to decide whether to PATCH, and saves it itself only
      // after a successful sync. Writing it up front made registerDevice() see
      // "no change" and silently skip the server update (and also suppressed
      // retries, since a failed sync would still have advanced the status).

      if (!currentOsPermission) {
        // OS permission was revoked — always PATCH server false
        PushFireLogger.info(
            'OS notification permission revoked - updating server to disabled');
        final device = await registerDevice();
        return device;
      } else {
        // OS permission was re-granted — check saved preference
        final savedPreference = await _getSavedNotificationPreference();
        if (savedPreference ?? true) {
          PushFireLogger.info(
              'OS notification permission re-granted and preference is enabled - restoring');
          final device = await registerDevice();
          return device;
        } else {
          // Developer opted out — don't touch the server, but acknowledge the
          // OS change so it isn't re-detected on every resume.
          await _savePermissionStatus(currentOsPermission);
          PushFireLogger.info(
              'OS notification permission re-granted but preference is disabled - not restoring');
          return null;
        }
      }
    } catch (e) {
      PushFireLogger.warning('Failed to check permission status change', e);
      return null;
    }
  }

  /// Get last known permission status
  Future<bool?> _getLastPermissionStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_lastPermissionStatusKey);
    } catch (e) {
      PushFireLogger.warning('Failed to get last permission status', e);
      return null;
    }
  }

  /// Save current permission status
  Future<void> _savePermissionStatus(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_lastPermissionStatusKey, enabled);
    } catch (e) {
      PushFireLogger.warning('Failed to save permission status', e);
    }
  }

  /// Get saved notification preference (developer-set value)
  Future<bool?> _getSavedNotificationPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_notificationPreferenceKey);
    } catch (e) {
      PushFireLogger.warning('Failed to get saved notification preference', e);
      return null;
    }
  }

  /// Save notification preference
  Future<void> _saveNotificationPreference(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_notificationPreferenceKey, enabled);
    } catch (e) {
      PushFireLogger.warning('Failed to save notification preference', e);
    }
  }

  /// Request permission with platform-specific settings
  Future<NotificationSettings> _requestPermissionWithPlatformSettings(
      FirebaseMessaging messaging) async {
    if (Platform.isIOS) {
      // iOS-specific settings with comprehensive permissions
      return await messaging.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
        provisional: false,
        sound: true,
      );
    } else if (Platform.isAndroid) {
      // For Android 13+ (API 33+), we need to ensure the permission dialog appears
      // Firebase Messaging's requestPermission should handle this, but we log for debugging
      final isAndroid13Plus = await _isAndroid13OrHigher();
      if (isAndroid13Plus) {
        PushFireLogger.info(
            'Requesting notification permission on Android 13+ (API 33+)');
      }

      // Android-specific settings (simpler as most are handled by system)
      // Note: For Android 13+, POST_NOTIFICATIONS permission must be declared in AndroidManifest.xml
      final settings = await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if (isAndroid13Plus) {
        PushFireLogger.info(
            'Android 13+ permission request completed with status: ${settings.authorizationStatus}');

        // If still denied after request, log a helpful message
        if (isDenied(settings.authorizationStatus)) {
          PushFireLogger.warning(
              'Notification permission denied on Android 13+. '
              'Ensure POST_NOTIFICATIONS permission is declared in AndroidManifest.xml');
        }
      }

      return settings;
    } else {
      // Default fallback for other platforms
      return await messaging.requestPermission();
    }
  }

  /// True for any denied status. Newer firebase_messaging releases add
  /// AuthorizationStatus.deniedPermanently, which older supported versions
  /// lack, so it cannot be named directly.
  @visibleForTesting
  static bool isDenied(AuthorizationStatus status) =>
      status != AuthorizationStatus.authorized &&
      status != AuthorizationStatus.provisional &&
      status != AuthorizationStatus.notDetermined;

  /// Log permission request result with appropriate context
  @visibleForTesting
  static void logPermissionResult(AuthorizationStatus status) {
    // `denied` is handled by `default` so deniedPermanently (newer
    // firebase_messaging only) lands there too, and the default stays
    // reachable on older versions that lack it.
    switch (status) {
      case AuthorizationStatus.authorized:
        PushFireLogger.info(
            'Notification permission granted - app can receive notifications');
        break;
      case AuthorizationStatus.provisional:
        PushFireLogger.info(
            'Provisional notification permission granted - quiet notifications enabled');
        break;
      case AuthorizationStatus.notDetermined:
        PushFireLogger.info('Notification permission not determined');
        break;
      default:
        PushFireLogger.warning(
            'Notification permission denied ($status) - notifications will not be delivered');
    }
  }
}
