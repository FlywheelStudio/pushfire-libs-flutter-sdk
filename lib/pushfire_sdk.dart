library pushfire_sdk;

// Export public API
export 'src/config/pushfire_config.dart';
export 'src/models/device.dart';
export 'src/models/subscriber.dart';
export 'src/models/subscriber_tag.dart';
export 'src/models/workflow_execution.dart';
export 'src/models/notification_status.dart';
export 'src/models/notification_opened.dart';
export 'src/models/set_notification_result.dart';
export 'src/exceptions/pushfire_exceptions.dart';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter/foundation.dart' show kIsWeb;

import 'src/pushfire_sdk_impl.dart';
import 'src/config/pushfire_config.dart';
import 'src/models/device.dart';
import 'src/models/subscriber.dart';
import 'src/models/subscriber_tag.dart';
import 'src/models/workflow_execution.dart';
import 'src/models/notification_status.dart';
import 'src/models/notification_opened.dart';
import 'src/models/set_notification_result.dart';

/// Main PushFire SDK class
///
/// This is the primary interface for interacting with the PushFire service.
/// Initialize the SDK once at app startup and use the singleton instance
/// for all subsequent operations.
///
/// **Web platform:** The SDK does not support web. All methods will silently
/// no-op and return safe defaults when running in a browser.
///
/// Example usage:
/// ```dart
/// // Initialize SDK with the project's public key (pf_pk_...).
/// // Never put a secret key (pf_sk_...) in an app.
/// await PushFireSDK.initialize(
///   PushFireConfig(
///     apiKey: 'pf_pk_your_public_key',
///     enableLogging: true,
///   ),
/// );
///
/// // Login subscriber. Your server computes identityHash.
/// await PushFireSDK.instance.loginSubscriber(
///   externalId: '12345',
///   name: 'John Doe',
///   email: 'john@example.com',
///   identityHash: hashFromYourServer,
/// );
///
/// // Add tags
/// await PushFireSDK.instance.addTag('user_type', 'premium');
/// ```
class PushFireSDK {
  PushFireSDK._();

  /// Initialize the PushFire SDK
  ///
  /// This must be called once before using any other SDK methods.
  /// Typically called in your app's main() function or during app initialization.
  ///
  /// On web, this logs a warning and does nothing.
  ///
  /// [config] - Configuration for the SDK including API key and settings
  ///
  /// Throws [PushFireConfigurationException] if configuration is invalid
  /// Throws [PushFireDeviceException] if device registration fails
  static Future<void> initialize(PushFireConfig config) async {
    await PushFireSDKImpl.initialize(config);
  }

  /// Get the singleton SDK instance
  ///
  /// Throws [PushFireNotInitializedException] if SDK is not initialized
  static PushFireSDK get instance {
    return PushFireSDK._();
  }

  /// Check if the SDK is initialized
  ///
  /// Always returns false on web since the SDK does not support web.
  static bool get isInitialized => !kIsWeb && PushFireSDKImpl.isInitialized;

  // Subscriber methods

  /// Login or register a subscriber
  ///
  /// [identityHash] proves to PushFire that this app user owns [externalId].
  /// Your server computes it as HMAC-SHA256 of [externalId] with the
  /// project's identity secret, as 64 lowercase hex characters. The SDK stores
  /// it in secure storage (iOS Keychain, Android Keystore) and sends it as
  /// the `X-PushFire-Identity-Hash` header on subscriber and tag calls. Never
  /// compute it in the app: the identity secret must not ship in an app.
  ///
  /// New projects require the hash. Existing projects can send it now and
  /// must send it from 2027-12-03. See
  /// https://www.pushfire.app/docs/guides/identity-verification
  ///
  /// When [identityHash] is null, the SDK sends the hash stored for this same
  /// [externalId], if any.
  ///
  /// Throws [PushFireIdentityVerificationRequiredException] or
  /// [PushFireIdentityVerificationFailedException] when the API refuses the
  /// hash. The SDK does not retry these.
  ///
  /// Returns null on web.
  Future<Subscriber?> loginSubscriber({
    required String externalId,
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
    String? identityHash,
  }) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.loginSubscriber(
      externalId: externalId,
      name: name,
      email: email,
      phone: phone,
      metadata: metadata,
      timezone: timezone,
      identityHash: identityHash,
    );
  }

  /// Replace the identity hash of the logged-in subscriber
  ///
  /// Call it with a new hash from your server, for example after the
  /// project's identity secret was rotated or after a
  /// [PushFireIdentityVerificationFailedException]. The SDK sends it on the
  /// next subscriber and tag calls. The SDK clears the hash on logout.
  ///
  /// Throws [PushFireSubscriberException] when no subscriber is logged in.
  ///
  /// Does nothing on web.
  Future<void> setIdentityHash(String hash) async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.setIdentityHash(hash);
  }

  /// Update current subscriber information
  ///
  /// Returns null on web.
  Future<Subscriber?> updateSubscriber({
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
  }) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.updateSubscriber(
      name: name,
      email: email,
      phone: phone,
      metadata: metadata,
      timezone: timezone,
    );
  }

  /// Logout current subscriber
  ///
  /// Does nothing on web.
  Future<void> logoutSubscriber() async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.logoutSubscriber();
  }

  /// Get current subscriber
  ///
  /// Returns null on web.
  Future<Subscriber?> getCurrentSubscriber() async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.getCurrentSubscriber();
  }

  /// Check if a subscriber is currently logged in
  ///
  /// Returns false on web.
  Future<bool> isSubscriberLoggedIn() async {
    if (kIsWeb) return false;
    return await PushFireSDKImpl.instance.isSubscriberLoggedIn();
  }

  // Tag methods

  /// Add a tag to the current subscriber
  ///
  /// Returns null on web.
  Future<SubscriberTag?> addTag(String tagId, String value) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.addTag(tagId, value);
  }

  /// Update a tag value for the current subscriber
  ///
  /// Returns null on web.
  Future<SubscriberTag?> updateTag(String tagId, String value) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.updateTag(tagId, value);
  }

  /// Remove a tag from the current subscriber
  ///
  /// Does nothing on web.
  Future<void> removeTag(String tagId) async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.removeTag(tagId);
  }

  /// Add a tag to the current subscriber, named by its tag key
  ///
  /// [tagKey] is the readable key of the tag in the PushFire console, for
  /// example `paid_plan` (1 to 64 characters). Use it instead of the tag ID
  /// (UUID). The returned tag has [SubscriberTag.tagKey] set and an empty
  /// [SubscriberTag.tagId].
  ///
  /// Throws [ArgumentError] for an empty key or one longer than 64
  /// characters. Returns null on web.
  Future<SubscriberTag?> addTagByKey(String tagKey, String value) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.addTagByKey(tagKey, value);
  }

  /// Update a tag value for the current subscriber, named by its tag key
  ///
  /// See [addTagByKey]. Returns null on web.
  Future<SubscriberTag?> updateTagByKey(String tagKey, String value) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.updateTagByKey(tagKey, value);
  }

  /// Remove a tag from the current subscriber, named by its tag key
  ///
  /// See [addTagByKey]. Does nothing on web.
  Future<void> removeTagByKey(String tagKey) async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.removeTagByKey(tagKey);
  }

  /// Add multiple tags at once
  ///
  /// Returns empty list on web.
  Future<List<SubscriberTag>> addTags(Map<String, String> tags) async {
    if (kIsWeb) return [];
    return await PushFireSDKImpl.instance.addTags(tags);
  }

  /// Update multiple tags at once
  ///
  /// Returns empty list on web.
  Future<List<SubscriberTag>> updateTags(Map<String, String> tags) async {
    if (kIsWeb) return [];
    return await PushFireSDKImpl.instance.updateTags(tags);
  }

  /// Remove multiple tags at once
  ///
  /// Does nothing on web.
  Future<void> removeTags(List<String> tagIds) async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.removeTags(tagIds);
  }

  // Workflow execution methods

  /// Create a workflow execution
  ///
  /// Returns empty map on web.
  ///
  /// Deprecated: a public key (pf_pk_) cannot start a workflow, and a secret
  /// key (pf_sk_) must never ship in an app. Removal in the next major
  /// version.
  @Deprecated('Starting a workflow needs the secret key (pf_sk_). '
      'Call create-workflow-execution from your server.')
  Future<Map<String, dynamic>> createWorkflowExecution(
    WorkflowExecutionRequest request,
  ) async {
    if (kIsWeb) return {};
    return await PushFireSDKImpl.instance.createWorkflowExecution(request);
  }

  /// Create an immediate workflow execution for subscribers
  ///
  /// Returns empty map on web.
  ///
  /// Deprecated: a public key (pf_pk_) cannot start a workflow, and a secret
  /// key (pf_sk_) must never ship in an app. Removal in the next major
  /// version.
  @Deprecated('Starting a workflow needs the secret key (pf_sk_). '
      'Call create-workflow-execution from your server.')
  Future<Map<String, dynamic>> createImmediateWorkflowForSubscribers({
    required String workflowId,
    required List<String> subscriberIds,
  }) async {
    if (kIsWeb) return {};
    return await PushFireSDKImpl.instance.createImmediateWorkflowForSubscribers(
      workflowId: workflowId,
      subscriberIds: subscriberIds,
    );
  }

  /// Create an immediate workflow execution for segments
  ///
  /// Returns empty map on web.
  ///
  /// Deprecated: a public key (pf_pk_) cannot start a workflow, and a secret
  /// key (pf_sk_) must never ship in an app. Removal in the next major
  /// version.
  @Deprecated('Starting a workflow needs the secret key (pf_sk_). '
      'Call create-workflow-execution from your server.')
  Future<Map<String, dynamic>> createImmediateWorkflowForSegments({
    required String workflowId,
    required List<String> segmentIds,
  }) async {
    if (kIsWeb) return {};
    return await PushFireSDKImpl.instance.createImmediateWorkflowForSegments(
      workflowId: workflowId,
      segmentIds: segmentIds,
    );
  }

  /// Create a scheduled workflow execution for subscribers
  ///
  /// [scheduledFor] is an absolute instant; a local DateTime is converted to UTC before being sent.
  ///
  /// Returns empty map on web.
  ///
  /// Deprecated: a public key (pf_pk_) cannot start a workflow, and a secret
  /// key (pf_sk_) must never ship in an app. Removal in the next major
  /// version.
  @Deprecated('Starting a workflow needs the secret key (pf_sk_). '
      'Call create-workflow-execution from your server.')
  Future<Map<String, dynamic>> createScheduledWorkflowForSubscribers({
    required String workflowId,
    required List<String> subscriberIds,
    required DateTime scheduledFor,
  }) async {
    if (kIsWeb) return {};
    return await PushFireSDKImpl.instance.createScheduledWorkflowForSubscribers(
      workflowId: workflowId,
      subscriberIds: subscriberIds,
      scheduledFor: scheduledFor,
    );
  }

  /// Create a scheduled workflow execution for segments
  ///
  /// [scheduledFor] is an absolute instant; a local DateTime is converted to UTC before being sent.
  ///
  /// Returns empty map on web.
  ///
  /// Deprecated: a public key (pf_pk_) cannot start a workflow, and a secret
  /// key (pf_sk_) must never ship in an app. Removal in the next major
  /// version.
  @Deprecated('Starting a workflow needs the secret key (pf_sk_). '
      'Call create-workflow-execution from your server.')
  Future<Map<String, dynamic>> createScheduledWorkflowForSegments({
    required String workflowId,
    required List<String> segmentIds,
    required DateTime scheduledFor,
  }) async {
    if (kIsWeb) return {};
    return await PushFireSDKImpl.instance.createScheduledWorkflowForSegments(
      workflowId: workflowId,
      segmentIds: segmentIds,
      scheduledFor: scheduledFor,
    );
  }

  // Device and utility methods

  /// Get current device information
  ///
  /// Returns null on web.
  Device? get currentDevice {
    if (kIsWeb) return null;
    return PushFireSDKImpl.instance.currentDevice;
  }

  /// Get current device ID
  ///
  /// Returns null on web.
  Future<String?> getDeviceId() async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.getDeviceId();
  }

  /// Get current subscriber ID
  ///
  /// Returns null on web.
  Future<String?> getSubscriberId() async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.getSubscriberId();
  }

  /// Get SDK configuration
  ///
  /// Returns null on web.
  PushFireConfig? get config {
    if (kIsWeb) return null;
    return PushFireSDKImpl.instance.config;
  }

  /// Manually request notification permissions
  ///
  /// Returns false on web.
  Future<bool> requestNotificationPermission() async {
    if (kIsWeb) return false;
    return await PushFireSDKImpl.instance.requestNotificationPermission();
  }

  /// Set the notification preference for this device.
  ///
  /// Returns [SetNotificationResult.success] if updated, or
  /// [SetNotificationResult.systemPermissionDenied] if trying to enable
  /// while OS permission is denied.
  ///
  /// Returns null on web.
  Future<SetNotificationResult?> setNotificationEnabled(bool enabled) async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.setNotificationEnabled(enabled);
  }

  /// Get the current notification status.
  ///
  /// Returns the OS permission state and the PushFire notification preference.
  ///
  /// Returns null on web.
  Future<NotificationStatus?> getNotificationStatus() async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.getNotificationStatus();
  }

  /// Re-check the OS notification permission and sync any change to PushFire.
  ///
  /// The SDK syncs automatically when the app returns to the foreground, but
  /// call this to force an immediate sync — typically right after the user
  /// returns from the settings page opened via [openNotificationSettings].
  ///
  /// Returns the current [NotificationStatus] after syncing, or null on web.
  Future<NotificationStatus?> syncNotificationPermission() async {
    if (kIsWeb) return null;
    return await PushFireSDKImpl.instance.syncNotificationPermission();
  }

  /// Open the OS settings page for this app so the user can grant the
  /// notification permission manually.
  ///
  /// Useful when the permission has been permanently denied and
  /// [requestNotificationPermission] no longer shows a system prompt.
  ///
  /// Returns true if the settings page was opened. Returns false on web.
  Future<bool> openNotificationSettings() async {
    if (kIsWeb) return false;
    return await PushFireSDKImpl.instance.openNotificationSettings();
  }

  // Notification taps and push receipts

  /// Every tap on a notification: the tap that started the app, and each tap
  /// while the app runs in the background.
  ///
  /// The SDK reads the tap that started the app during `initialize()`. When
  /// no listener exists yet, it keeps that event for the first listener, so
  /// you can subscribe after `initialize()`. Later listeners get only later
  /// taps. Each event carries the push link (`link`, from the FCM data key `link`)
  /// and the full FCM `data`. The SDK does not open the link: route it
  /// yourself, for example with your router, `url_launcher` or ULink. The SDK
  /// also reports the tap as `opened` to PushFire push analytics.
  ///
  /// Handle the cold-start tap in one place: this stream or
  /// [getInitialNotification], not both, or the app opens the screen twice.
  /// Returns an empty stream on web.
  Stream<PushFireNotificationOpened> get onNotificationOpened {
    if (kIsWeb) return const Stream.empty();
    return PushFireSDKImpl.instance.onNotificationOpened;
  }

  /// The notification whose tap started the app from the terminated state,
  /// or null.
  ///
  /// The SDK reads `FirebaseMessaging.instance.getInitialMessage()` during
  /// `initialize()`, reports the tap as `opened` once, and also emits it on
  /// [onNotificationOpened]. Firebase returns that message only once, so the
  /// app's own call after `initialize()` returns null: use this method
  /// instead. It returns the same value on every call and sends no second
  /// receipt. Never throws. Returns null on web or before `initialize()`.
  Future<PushFireNotificationOpened?> getInitialNotification() async {
    if (kIsWeb || !PushFireSDKImpl.isInitialized) return null;
    try {
      return await PushFireSDKImpl.instance.getInitialNotification();
    } catch (_) {
      return null;
    }
  }

  /// Report that the user opened a PushFire notification that the SDK cannot
  /// see: a message the app read with
  /// `FirebaseMessaging.instance.getInitialMessage()` itself, or a tap on a
  /// local notification the app showed for a push.
  ///
  /// The SDK reports taps from `onMessageOpenedApp` and the initial message
  /// by itself. A second report of the same message
  /// is not sent twice. A message without `pf_mid` is ignored. Never throws.
  /// Does nothing on web or before `initialize()`.
  Future<void> handleNotificationOpened(RemoteMessage message) async {
    if (kIsWeb || !PushFireSDKImpl.isInitialized) return;
    try {
      await PushFireSDKImpl.instance.handleNotificationOpened(message);
    } catch (_) {
      // Reporting must not fail the host app.
    }
  }

  /// Report `delivered` for a push that reached the app's FirebaseMessaging
  /// background handler.
  ///
  /// Call it from your own handler. The SDK does not register one, because
  /// `FirebaseMessaging.onBackgroundMessage` keeps only one handler:
  ///
  /// ```dart
  /// @pragma('vm:entry-point')
  /// Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  ///   await Firebase.initializeApp();
  ///   await PushFireSDK.handleBackgroundMessage(message, pushFireConfig);
  /// }
  /// ```
  ///
  /// Android runs the handler for PushFire pushes when the app is not in the
  /// foreground, but not after the user force-stops the app. iOS runs it only for a
  /// push with `content-available`, which PushFire does not set, so delivery
  /// on iOS needs a Notification Service Extension (see the README). Never
  /// throws. Does nothing on web.
  static Future<void> handleBackgroundMessage(
      RemoteMessage message, PushFireConfig config) async {
    if (kIsWeb) return;
    await PushFireSDKImpl.handleBackgroundMessage(message, config);
  }

  // Event streams

  /// Stream of device registration events
  ///
  /// Returns empty stream on web.
  Stream<Device> get onDeviceRegistered {
    if (kIsWeb) return const Stream.empty();
    return PushFireSDKImpl.instance.onDeviceRegistered;
  }

  /// Stream of subscriber login events
  ///
  /// Returns empty stream on web.
  Stream<Subscriber> get onSubscriberLoggedIn {
    if (kIsWeb) return const Stream.empty();
    return PushFireSDKImpl.instance.onSubscriberLoggedIn;
  }

  /// Stream of subscriber logout events
  ///
  /// Returns empty stream on web.
  Stream<void> get onSubscriberLoggedOut {
    if (kIsWeb) return const Stream.empty();
    return PushFireSDKImpl.instance.onSubscriberLoggedOut;
  }

  /// Stream of FCM token refresh events
  ///
  /// Returns empty stream on web.
  Stream<String> get onFcmTokenRefresh {
    if (kIsWeb) return const Stream.empty();
    return PushFireSDKImpl.instance.onFcmTokenRefresh;
  }

  // Advanced methods

  /// Reset SDK and clear all data
  ///
  /// Does nothing on web.
  Future<void> reset() async {
    if (kIsWeb) return;
    await PushFireSDKImpl.instance.reset();
  }

  /// Dispose SDK resources
  ///
  /// Does nothing on web.
  static void dispose() {
    if (kIsWeb) return;
    if (PushFireSDKImpl.isInitialized) {
      PushFireSDKImpl.instance.dispose();
    }
  }
}
