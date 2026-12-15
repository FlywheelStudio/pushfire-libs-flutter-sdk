import 'dart:async';
import 'package:flutter/foundation.dart'
    show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuth, User;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sp;
import 'api/pushfire_api_client.dart';
import 'config/pushfire_config.dart';
import 'exceptions/pushfire_exceptions.dart';
import 'models/device.dart';
import 'models/notification_opened.dart';
import 'models/subscriber.dart';
import 'models/subscriber_tag.dart';
import 'models/workflow_execution.dart';
import 'models/notification_status.dart';
import 'models/set_notification_result.dart';
import 'services/device_service.dart';
import 'services/message_analytics_service.dart';
import 'services/notification_events_service.dart';
import 'services/subscriber_service.dart';
import 'services/tag_service.dart';
import 'services/workflow_service.dart';
import 'utils/logger.dart';

/// Main implementation of the PushFire SDK
class PushFireSDKImpl with WidgetsBindingObserver {
  static PushFireSDKImpl? _instance;
  static bool _isInitialized = false;

  late final PushFireConfig _config;
  late final PushFireApiClient _apiClient;
  late final DeviceService _deviceService;
  late final SubscriberService _subscriberService;
  late final TagService _tagService;
  late final WorkflowService _workflowService;
  late final MessageAnalyticsService _messageAnalytics;
  late final NotificationEventsService _notificationEvents;

  Device? _currentDevice;
  Subscriber? _currentSubscriber;

  // Stream controllers for events
  final _deviceRegisteredController = StreamController<Device>.broadcast();
  final _subscriberLoggedInController =
      StreamController<Subscriber>.broadcast();
  final _subscriberLoggedOutController = StreamController<void>.broadcast();
  final _fcmTokenRefreshController = StreamController<String>.broadcast();

  // Stream subscriptions that need to be cancelled on dispose
  StreamSubscription<String>? _fcmTokenRefreshSubscription;
  StreamSubscription<sp.AuthState>? _supabaseAuthSubscription;
  StreamSubscription<User?>? _firebaseAuthSubscription;
  StreamSubscription<Device>? _analyticsDeviceSubscription;

  // The permission check currently in flight, if any. Concurrent callers join
  // it rather than starting a second one. See _guardedPermissionCheck.
  Future<Device?>? _permissionCheck;

  PushFireSDKImpl._();

  /// Get the singleton instance
  static PushFireSDKImpl get instance {
    if (!_isInitialized) {
      throw const PushFireNotInitializedException();
    }
    return _instance!;
  }

  /// Initialize the SDK
  static Future<void> initialize(PushFireConfig config) async {
    if (kIsWeb) {
      debugPrint(
        'PushFire SDK: Web is not supported. '
        'The SDK requires native platform features (FCM, device info, permissions) '
        'that are not available in web browsers. '
        'All SDK calls will be silently ignored.',
      );
      return;
    }

    if (_isInitialized) {
      PushFireLogger.warning('PushFire SDK already initialized');
      return;
    }

    try {
      PushFireLogger.initialize(enableLogging: config.enableLogging);
      PushFireLogger.info('Initializing PushFire SDK');

      _instance = PushFireSDKImpl._();
      await _instance!._initialize(config);

      _isInitialized = true;
      PushFireLogger.info('PushFire SDK initialized successfully');
    } catch (e) {
      PushFireLogger.error('Failed to initialize PushFire SDK', e);
      _instance = null;
      rethrow;
    }
  }

  /// Start the SDK on injected services and message streams instead of
  /// Firebase, so tests drive the real wiring (listeners, lifecycle observer,
  /// events) with fakes. Runs the same steps as [initialize] after Firebase
  /// setup, except the auth provider listeners. Undo with [dispose].
  @visibleForTesting
  static Future<PushFireSDKImpl> initializeForTesting(
    PushFireConfig config, {
    required PushFireApiClient apiClient,
    required DeviceService deviceService,
    required SubscriberService subscriberService,
    Stream<RemoteMessage> onMessage = const Stream.empty(),
    Stream<RemoteMessage> onMessageOpenedApp = const Stream.empty(),
    Future<RemoteMessage?> Function()? getInitialMessage,
    Stream<String> onTokenRefresh = const Stream.empty(),
  }) async {
    if (_isInitialized) {
      throw StateError('PushFire SDK already initialized');
    }
    PushFireLogger.initialize(enableLogging: config.enableLogging);
    final sdk = PushFireSDKImpl._();
    _instance = sdk;
    try {
      await sdk._start(
        config,
        apiClient,
        deviceService,
        subscriberService,
        onMessage: onMessage,
        onMessageOpenedApp: onMessageOpenedApp,
        getInitialMessage: getInitialMessage ?? () async => null,
        onTokenRefresh: () => onTokenRefresh,
      );
    } catch (_) {
      _instance = null;
      rethrow;
    }
    _isInitialized = true;
    return sdk;
  }

  /// Internal initialization
  Future<void> _initialize(PushFireConfig config) async {
    // Validate configuration
    if (config.apiKey.isEmpty) {
      throw const PushFireConfigurationException('API key is required');
    }

    if (config.baseUrl.isEmpty) {
      throw const PushFireConfigurationException('Base URL is required');
    }

    // Initialize Firebase if not already initialized
    try {
      await Firebase.initializeApp();
      PushFireLogger.info('Firebase initialized successfully');
    } catch (e) {
      // Firebase is most likely already initialized (common and harmless).
      // If it is a real failure, downstream FCM calls will surface it.
      PushFireLogger.info(
          'Firebase initializeApp() skipped or failed (continuing): $e');
    }

    Stream<RemoteMessage> guarded(Stream<RemoteMessage> Function() get) {
      try {
        return get();
      } catch (e) {
        PushFireLogger.warning('Could not listen for push messages', e);
        return const Stream.empty();
      }
    }

    final apiClient = PushFireApiClient(config);
    final deviceService = DeviceService(apiClient, config);
    await _start(
      config,
      apiClient,
      deviceService,
      SubscriberService(apiClient, deviceService),
      onMessage: guarded(() => FirebaseMessaging.onMessage),
      onMessageOpenedApp: guarded(() => FirebaseMessaging.onMessageOpenedApp),
      getInitialMessage: () => FirebaseMessaging.instance.getInitialMessage(),
      // onTokenRefresh is deprecated in firebase_messaging 17; its
      // replacement, onRegistered, emits a Firebase Installation ID rather
      // than an FCM token. See DeviceService for why PushFire keeps the token
      // APIs.
      // ignore: deprecated_member_use
      onTokenRefresh: () => FirebaseMessaging.instance.onTokenRefresh,
    );

    // listen for auth events if using any auth provider
    switch (config.authProvider) {
      case AuthProvider.supabase:
        PushFireLogger.info('Listening for auth state changes');
        // Listen for auth state changes
        _supabaseAuthSubscription = sp
            .Supabase.instance.client.auth.onAuthStateChange
            .listen((data) async {
          final event = data.event;
          final session = data.session;
          // Handle auth state changes if needed
          if ((event == sp.AuthChangeEvent.signedIn ||
                  event == sp.AuthChangeEvent.initialSession ||
                  event == sp.AuthChangeEvent.userUpdated) &&
              session != null) {
            final user = session.user;

            // Skip if already logged in as this user
            final current = await _subscriberService.getCurrentSubscriber();
            if (current != null && current.externalId == user.id) {
              PushFireLogger.info(
                  'Subscriber already logged in as ${user.id}, skipping auto-login');
              return;
            }

            final email =
                user.email == null || user.email == '' ? null : user.email;
            final phone =
                user.phone == null || user.phone == '' ? null : user.phone;
            final name = user.userMetadata?['full_name'] == null ||
                    user.userMetadata?['full_name'] == ''
                ? null
                : user.userMetadata?['full_name'];
            await runGuardedAuthAction(
                'Auto-login',
                () => loginSubscriber(
                    externalId: user.id,
                    email: email,
                    phone: phone,
                    name: name));
          } else if (event == sp.AuthChangeEvent.signedOut) {
            await runGuardedAuthAction('Auto-logout', logoutSubscriber);
          }
        });
        break;
      case AuthProvider.firebase:
        PushFireLogger.info('Listening for auth state changes');
        _firebaseAuthSubscription =
            FirebaseAuth.instance.authStateChanges().listen((User? user) async {
          if (user != null) {
            PushFireLogger.info('User signed in: ${user.uid}');

            // Skip if already logged in as this user
            final current = await _subscriberService.getCurrentSubscriber();
            if (current != null && current.externalId == user.uid) {
              PushFireLogger.info(
                  'Subscriber already logged in as ${user.uid}, skipping auto-login');
              return;
            }

            final name = user.displayName == null || user.displayName == ''
                ? null
                : user.displayName;
            final email =
                user.email == null || user.email == '' ? null : user.email;
            final phone = user.phoneNumber == null || user.phoneNumber == ''
                ? null
                : user.phoneNumber;
            await runGuardedAuthAction(
                'Auto-login',
                () => loginSubscriber(
                    externalId: user.uid,
                    email: email,
                    name: name,
                    phone: phone));
          } else {
            PushFireLogger.info('User signed out');
            await runGuardedAuthAction('Auto-logout', logoutSubscriber);
          }
        });
        break;
      default:
        break;
    }

    PushFireLogger.info('SDK services initialized');
  }

  /// Wire the services and listeners. Shared by [initialize] and
  /// [initializeForTesting].
  Future<void> _start(
    PushFireConfig config,
    PushFireApiClient apiClient,
    DeviceService deviceService,
    SubscriberService subscriberService, {
    required Stream<RemoteMessage> onMessage,
    required Stream<RemoteMessage> onMessageOpenedApp,
    required Future<RemoteMessage?> Function() getInitialMessage,
    required Stream<String> Function() onTokenRefresh,
  }) async {
    _config = config;
    _apiClient = apiClient;
    _deviceService = deviceService;
    _subscriberService = subscriberService;
    _subscriberService.onSubscriberDetached = () {
      // The server moved this device to another subscriber (for example
      // after an erase). Mirror the cleared session and tell the app.
      _currentSubscriber = null;
      _subscriberLoggedOutController.add(null);
    };
    _tagService = TagService(_apiClient, _subscriberService);
    _workflowService = WorkflowService(_apiClient);

    // Push receipts and taps. Listen before the first registration, which
    // can wait seconds for the APNs token: a tap in that time would be lost.
    _setupNotificationEvents(
      onMessage: onMessage,
      onMessageOpenedApp: onMessageOpenedApp,
      getInitialMessage: getInitialMessage,
    );

    // Auto-register device
    await _autoRegisterDevice();

    // Send the receipts an earlier launch or a background isolate left in the
    // queue, and the capability report.
    unawaited(_messageAnalytics.flush());

    // Set up FCM token refresh listener
    _setupFcmTokenRefreshListener(onTokenRefresh());

    // Set up app lifecycle observer for permission status monitoring
    _setupAppLifecycleObserver();
  }

  /// Runs an automatic login or logout from an auth listener and logs any
  /// error. The listeners have no caller to receive an error, so an escaped
  /// error would be an uncaught async error in the host app.
  @visibleForTesting
  static Future<void> runGuardedAuthAction(
      String label, Future<Object?> Function() action) async {
    try {
      await action();
    } catch (e) {
      PushFireLogger.warning('$label failed', e);
    }
  }

  /// Auto-register device on initialization
  Future<void> _autoRegisterDevice() async {
    try {
      PushFireLogger.info('Auto-registering device');
      _currentDevice = await _deviceService.registerDevice();
      _deviceRegisteredController.add(_currentDevice!);
      PushFireLogger.info('Device auto-registration completed');
      // A cold start does not report a resume. Ping here too; when the
      // registration above already called the API, the throttle skips it.
      unawaited(_deviceService.sessionPing());
    } catch (e) {
      PushFireLogger.warning('Device auto-registration failed', e);
      // Don't throw here - allow SDK to continue working
    }
    // Send a logout that the server did not confirm in an earlier launch.
    unawaited(_subscriberService.retryPendingLogout());
  }

  /// Report push `delivered` and `opened`, and pass taps to the app.
  void _setupNotificationEvents({
    required Stream<RemoteMessage> onMessage,
    required Stream<RemoteMessage> onMessageOpenedApp,
    required Future<RemoteMessage?> Function() getInitialMessage,
  }) {
    _messageAnalytics = MessageAnalyticsService(
      _apiClient,
      getDeviceId: _deviceService.getDeviceId,
    );
    _notificationEvents = NotificationEventsService(
      _messageAnalytics,
      onMessage: onMessage,
      onMessageOpenedApp: onMessageOpenedApp,
      getInitialMessage: getInitialMessage,
    );
    // Read the tap that started the app now (decision 007), not when the app
    // asks: every open counts.
    unawaited(_notificationEvents.start());
    // A device that registers late (for example when the APNs token arrives
    // after initialize) still gets its capability report and its queue sent.
    _analyticsDeviceSubscription = _deviceRegisteredController.stream
        .listen((_) => unawaited(_messageAnalytics.flush()));
  }

  /// Every notification tap, the cold-start one included (decision 007).
  Stream<PushFireNotificationOpened> get onNotificationOpened =>
      _notificationEvents.onNotificationOpened;

  /// The notification whose tap started the app, or null. Reports `opened`.
  Future<PushFireNotificationOpened?> getInitialNotification() {
    _ensureInitialized();
    return _notificationEvents.initialNotification();
  }

  /// Report `opened` for a message the app read itself. Never throws.
  Future<void> handleNotificationOpened(RemoteMessage message) {
    _ensureInitialized();
    return _notificationEvents.reportOpened(message);
  }

  /// Report `delivered` from the app's FirebaseMessaging background handler.
  ///
  /// The handler runs in its own isolate, where the SDK is usually not
  /// initialized. This sends the receipt with [config] and closes its HTTP
  /// client. A receipt that cannot be sent stays in the queue for the next
  /// launch. Each background isolate is a new session: a `403
  /// feature_disabled` there drops the receipt silently. Never throws.
  static Future<void> handleBackgroundMessage(
    RemoteMessage message,
    PushFireConfig config, {
    @visibleForTesting http.Client? httpClient,
  }) async {
    try {
      if (_isInitialized && _instance != null) {
        await _instance!._messageAnalytics.recordDelivered(message.data);
        return;
      }
      if (MessageAnalyticsService.messageIdFrom(message.data) == null) return;
      final client = PushFireApiClient(config, httpClient: httpClient);
      try {
        await MessageAnalyticsService(
          client,
          getDeviceId: () async => (await SharedPreferences.getInstance())
              .getString(DeviceService.deviceIdKey),
        ).recordDelivered(message.data);
      } finally {
        client.dispose();
      }
    } catch (e) {
      PushFireLogger.warning('Could not report a background push', e);
    }
  }

  /// Set up FCM token refresh listener
  void _setupFcmTokenRefreshListener(Stream<String> onTokenRefresh) {
    _fcmTokenRefreshSubscription = onTokenRefresh.listen((newToken) async {
      try {
        PushFireLogger.info('FCM token refreshed');
        PushFireLogger.logFcmToken(newToken);

        // Check for permission status changes before re-registering, through
        // the same guard the resume path uses: a token refresh arriving during
        // a foreground resume would otherwise run two overlapping checks.
        // The result is deliberately ignored — the registerDevice() below
        // already emits onDeviceRegistered for this refresh, and emitting here
        // too would produce two events for one logical change.
        await _guardedPermissionCheck();

        // Re-register device with new token
        _currentDevice = await _deviceService.registerDevice();
        _deviceRegisteredController.add(_currentDevice!);
        _fcmTokenRefreshController.add(newToken);

        PushFireLogger.info('Device updated with new FCM token');
      } catch (e) {
        PushFireLogger.warning('Failed to update device with new FCM token', e);
      }
    });
  }

  /// Set up app lifecycle observer to detect permission changes
  void _setupAppLifecycleObserver() {
    try {
      WidgetsBinding.instance.addObserver(this);
      PushFireLogger.info(
          'App lifecycle observer set up for permission monitoring');
    } catch (e) {
      // If WidgetsBinding is not available (e.g., in tests), continue without it
      PushFireLogger.warning('Could not set up app lifecycle observer: $e');
    }
  }

  /// Handle app lifecycle changes
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Check for permission status changes when app comes to foreground
      // Use unawaited since this is a synchronous callback, but guard against overlapping calls
      unawaited(_checkPermissionStatusOnResume());
      // Retry the push receipts that an earlier send left in the queue.
      unawaited(_messageAnalytics.flush());
    }
  }

  /// Run the permission-change check under the overlap guard shared by every
  /// caller — the foreground resume, the FCM token-refresh handler and
  /// [syncNotificationPermission].
  ///
  /// A caller that arrives while a check is running joins it rather than
  /// starting a second one, and receives null: the owner of the check reports
  /// the change, so one permission change produces exactly one event no matter
  /// how many callers are waiting.
  ///
  /// Returns the re-registered device when this caller's check synced a
  /// change, null otherwise.
  Future<Device?> _guardedPermissionCheck() {
    final existing = _permissionCheck;
    if (existing != null) {
      PushFireLogger.info('Permission check already in progress - joining it');
      return existing.then((_) => null);
    }

    final check = _runPermissionCheck();
    _permissionCheck = check;
    return check;
  }

  /// Wraps the check so the guard is released on both success and failure.
  Future<Device?> _runPermissionCheck() async {
    try {
      return await _deviceService.checkAndHandlePermissionStatusChange();
    } finally {
      _permissionCheck = null;
    }
  }

  /// Check permission status when app resumes
  /// This method is safe to call multiple times - it guards against overlapping executions
  Future<void> _checkPermissionStatusOnResume() async {
    PushFireLogger.info(
        'App resumed - checking notification permission status');
    await runResumeChecks(
      deviceService: _deviceService,
      subscriberService: _subscriberService,
      permissionCheck: _guardedPermissionCheck,
      onDeviceRegistered: (device) {
        _currentDevice = device;
        _deviceRegisteredController.add(device);
      },
    );
  }

  /// The work done on each app resume. Extracted so it can be tested without
  /// a live SDK singleton, which needs Firebase.
  ///
  /// 1. No device id stored (the first registration failed or had no token):
  ///    register now instead of waiting for a cold start (issue #23).
  ///    Otherwise sync a changed OS permission, then run the daily
  ///    re-register when it is due (an app can stay alive for days).
  /// 2. Send a logout that the server has not confirmed (issue #23).
  /// 3. Optimal delivery session ping. It is throttled to one per 30 minutes,
  ///    and a device call in step 1 counts as one, so a resume makes at most
  ///    one device call.
  ///
  /// Never throws.
  @visibleForTesting
  static Future<void> runResumeChecks({
    required DeviceService deviceService,
    required SubscriberService subscriberService,
    required Future<Device?> Function() permissionCheck,
    required void Function(Device device) onDeviceRegistered,
  }) async {
    try {
      Device? device;
      if (await deviceService.getDeviceId() == null) {
        PushFireLogger.info('No device registered yet - registering on resume');
        device = await deviceService.registerDevice();
      } else {
        device = await permissionCheck();
        if (device == null && await deviceService.isRegistrationDue()) {
          PushFireLogger.info('Daily device re-registration is due on resume');
          device = await deviceService.registerDevice();
        }
      }
      if (device != null) onDeviceRegistered(device);
    } catch (e) {
      PushFireLogger.warning(
          'Failed to check permission status on app resume', e);
    }
    await subscriberService.retryPendingLogout();
    await deviceService.sessionPing();
  }

  /// Login subscriber
  Future<Subscriber> loginSubscriber({
    required String externalId,
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
    String? identityHash,
  }) async {
    _ensureInitialized();

    _currentSubscriber = await _subscriberService.loginSubscriber(
      externalId: externalId,
      name: name,
      email: email,
      phone: phone,
      metadata: metadata,
      timezone: timezone,
      identityHash: identityHash,
    );

    _subscriberLoggedInController.add(_currentSubscriber!);
    return _currentSubscriber!;
  }

  /// Update subscriber
  Future<Subscriber> updateSubscriber({
    String? name,
    String? email,
    String? phone,
    Map<String, dynamic>? metadata,
    String? timezone,
  }) async {
    _ensureInitialized();

    final currentSubscriber = await _subscriberService.getCurrentSubscriber();
    if (currentSubscriber?.id == null) {
      throw const PushFireSubscriberException('No subscriber logged in');
    }

    // Always use current subscriber's externalId (backend doesn't allow updates)
    await _subscriberService.updateSubscriber(
      subscriberId: currentSubscriber!.id!,
      externalId: currentSubscriber.externalId,
      name: name,
      email: email,
      phone: phone,
      metadata: metadata,
      timezone: timezone,
    );

    // Update the local subscriber state (externalId remains unchanged)
    _currentSubscriber = currentSubscriber.copyWith(
      name: name,
      email: email,
      phone: phone,
      metadata: metadata,
      timezone: timezone,
    );

    // Store updated subscriber data
    await _subscriberService.storeSubscriberData(_currentSubscriber!);

    return _currentSubscriber!;
  }

  /// Logout subscriber
  Future<void> logoutSubscriber() async {
    _ensureInitialized();

    try {
      await _subscriberService.logoutSubscriber();
    } finally {
      // SubscriberService clears persisted local data even when the logout
      // API call fails, so always mirror that cleared session in memory and
      // emit the logout event. Any error still propagates to the caller.
      _currentSubscriber = null;
      _subscriberLoggedOutController.add(null);
    }
  }

  /// Replace the identity hash of the logged-in subscriber
  Future<void> setIdentityHash(String hash) async {
    _ensureInitialized();
    await _subscriberService.setIdentityHash(hash);
  }

  /// Add tag to current subscriber
  Future<SubscriberTag> addTag(String tagId, String value) async {
    _ensureInitialized();
    return await _tagService.addTag(tagId, value);
  }

  /// Update tag for current subscriber
  Future<SubscriberTag> updateTag(String tagId, String value) async {
    _ensureInitialized();
    return await _tagService.updateTag(tagId, value);
  }

  /// Remove tag from current subscriber
  Future<void> removeTag(String tagId) async {
    _ensureInitialized();
    return await _tagService.removeTag(tagId);
  }

  /// Add a tag by its tag key
  Future<SubscriberTag> addTagByKey(String tagKey, String value) async {
    _ensureInitialized();
    return await _tagService.addTagByKey(tagKey, value);
  }

  /// Update a tag by its tag key
  Future<SubscriberTag> updateTagByKey(String tagKey, String value) async {
    _ensureInitialized();
    return await _tagService.updateTagByKey(tagKey, value);
  }

  /// Remove a tag by its tag key
  Future<void> removeTagByKey(String tagKey) async {
    _ensureInitialized();
    return await _tagService.removeTagByKey(tagKey);
  }

  /// Add multiple tags
  Future<List<SubscriberTag>> addTags(Map<String, String> tags) async {
    _ensureInitialized();
    return await _tagService.addTags(tags);
  }

  /// Update multiple tags
  Future<List<SubscriberTag>> updateTags(Map<String, String> tags) async {
    _ensureInitialized();
    return await _tagService.updateTags(tags);
  }

  /// Remove multiple tags
  Future<void> removeTags(List<String> tagIds) async {
    _ensureInitialized();
    return await _tagService.removeTags(tagIds);
  }

  // Workflow execution methods

  /// Create a workflow execution
  Future<Map<String, dynamic>> createWorkflowExecution(
    WorkflowExecutionRequest request,
  ) async {
    _ensureInitialized();
    return await _workflowService.createWorkflowExecution(request);
  }

  /// Create an immediate workflow execution for subscribers
  Future<Map<String, dynamic>> createImmediateWorkflowForSubscribers({
    required String workflowId,
    required List<String> subscriberIds,
  }) async {
    _ensureInitialized();
    return await _workflowService.createImmediateWorkflowForSubscribers(
      workflowId: workflowId,
      subscriberIds: subscriberIds,
    );
  }

  /// Create an immediate workflow execution for segments
  Future<Map<String, dynamic>> createImmediateWorkflowForSegments({
    required String workflowId,
    required List<String> segmentIds,
  }) async {
    _ensureInitialized();
    return await _workflowService.createImmediateWorkflowForSegments(
      workflowId: workflowId,
      segmentIds: segmentIds,
    );
  }

  /// Create a scheduled workflow execution for subscribers
  Future<Map<String, dynamic>> createScheduledWorkflowForSubscribers({
    required String workflowId,
    required List<String> subscriberIds,
    required DateTime scheduledFor,
  }) async {
    _ensureInitialized();
    return await _workflowService.createScheduledWorkflowForSubscribers(
      workflowId: workflowId,
      subscriberIds: subscriberIds,
      scheduledFor: scheduledFor,
    );
  }

  /// Create a scheduled workflow execution for segments
  Future<Map<String, dynamic>> createScheduledWorkflowForSegments({
    required String workflowId,
    required List<String> segmentIds,
    required DateTime scheduledFor,
  }) async {
    _ensureInitialized();
    return await _workflowService.createScheduledWorkflowForSegments(
      workflowId: workflowId,
      segmentIds: segmentIds,
      scheduledFor: scheduledFor,
    );
  }

  /// Get current device
  Device? get currentDevice => _currentDevice;

  /// Get current subscriber
  Future<Subscriber?> getCurrentSubscriber() async {
    _ensureInitialized();
    _currentSubscriber ??= await _subscriberService.getCurrentSubscriber();
    return _currentSubscriber;
  }

  /// Check if subscriber is logged in
  Future<bool> isSubscriberLoggedIn() async {
    _ensureInitialized();
    return await _subscriberService.isSubscriberLoggedIn();
  }

  /// Get device ID
  Future<String?> getDeviceId() async {
    _ensureInitialized();
    return await _deviceService.getDeviceId();
  }

  /// Get subscriber ID
  Future<String?> getSubscriberId() async {
    _ensureInitialized();
    return await _subscriberService.getSubscriberId();
  }

  /// Get SDK configuration
  PushFireConfig get config {
    _ensureInitialized();
    return _config;
  }

  /// Manually request notification permissions
  Future<bool> requestNotificationPermission() async {
    _ensureInitialized();
    return await _deviceService.requestNotificationPermission();
  }

  /// Set notification preference for the current device
  Future<SetNotificationResult> setNotificationEnabled(bool enabled) async {
    _ensureInitialized();
    final result = await _deviceService.setNotificationEnabled(enabled);
    if (result == SetNotificationResult.success) {
      // Update local device reference
      final deviceId = await _deviceService.getDeviceId();
      if (_currentDevice != null && deviceId != null) {
        _currentDevice = _currentDevice!.copyWith(
          pushNotificationEnabled: enabled,
        );
        _deviceRegisteredController.add(_currentDevice!);
      }
    }
    return result;
  }

  /// Get current notification status
  Future<NotificationStatus> getNotificationStatus() async {
    _ensureInitialized();
    return await _deviceService.getNotificationStatus();
  }

  /// Re-check the OS notification permission and sync the change to PushFire.
  ///
  /// The SDK already does this automatically when the app returns to the
  /// foreground, but call this to force an immediate sync — for example right
  /// after sending the user to the settings app via [openNotificationSettings].
  /// If the OS permission changed since the last check the device is
  /// re-registered with the updated status.
  ///
  /// Returns the current [NotificationStatus] after syncing.
  Future<NotificationStatus> syncNotificationPermission() async {
    _ensureInitialized();
    final device = await _guardedPermissionCheck();
    if (device != null) {
      _currentDevice = device;
      _deviceRegisteredController.add(device);
    }
    return await _deviceService.getNotificationStatus();
  }

  /// Open the OS settings page for this app so the user can grant the
  /// notification permission manually.
  ///
  /// Returns true if the settings page was opened.
  Future<bool> openNotificationSettings() async {
    _ensureInitialized();
    return await _deviceService.openNotificationSettings();
  }

  /// Check if SDK is initialized
  static bool get isInitialized => _isInitialized;

  // Event streams

  /// Stream of device registration events
  Stream<Device> get onDeviceRegistered => _deviceRegisteredController.stream;

  /// Stream of subscriber login events
  Stream<Subscriber> get onSubscriberLoggedIn =>
      _subscriberLoggedInController.stream;

  /// Stream of subscriber logout events
  Stream<void> get onSubscriberLoggedOut =>
      _subscriberLoggedOutController.stream;

  /// Stream of FCM token refresh events
  Stream<String> get onFcmTokenRefresh => _fcmTokenRefreshController.stream;

  /// Clear all data and reset SDK
  Future<void> reset() async {
    _ensureInitialized();

    PushFireLogger.info('Resetting SDK');

    await clearAllLocalState(
      subscriberService: _subscriberService,
      deviceService: _deviceService,
      isSubscriberLoggedIn: isSubscriberLoggedIn,
      logoutSubscriber: logoutSubscriber,
    );

    await _messageAnalytics.clear();

    // Reset current state
    _currentDevice = null;
    _currentSubscriber = null;

    PushFireLogger.info('SDK reset completed');
  }

  /// The local-state teardown performed by [reset].
  ///
  /// Extracted so it can be tested without a live SDK singleton, which needs
  /// Firebase.
  ///
  /// Both clears are unconditional and run after a logout that cannot escape:
  ///
  /// - A stored subscriber blob whose `id` is null does not count as logged in,
  ///   so the gated logout skips it and the blob — name, email, phone — would
  ///   survive a call that documents itself as clearing all local state.
  /// - `logoutSubscriber` clears locally and then rethrows when the server call
  ///   fails. Letting that escape would skip [DeviceService.clearDeviceData],
  ///   leaving the device id, FCM token and permission state behind.
  @visibleForTesting
  static Future<void> clearAllLocalState({
    required SubscriberService subscriberService,
    required DeviceService deviceService,
    required Future<bool> Function() isSubscriberLoggedIn,
    required Future<void> Function() logoutSubscriber,
  }) async {
    try {
      if (await isSubscriberLoggedIn()) {
        await logoutSubscriber();
      }
    } catch (e) {
      PushFireLogger.warning(
          'Logout during reset failed - clearing local state anyway', e);
    }

    await subscriberService.clearSubscriberData();
    await deviceService.clearDeviceData();
  }

  /// Dispose SDK resources
  void dispose() {
    if (!_isInitialized) return;

    PushFireLogger.info('Disposing SDK');

    // Remove app lifecycle observer
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (e) {
      // Ignore if observer wasn't added or WidgetsBinding is not available
    }

    // Drop the in-flight permission check, if any
    _permissionCheck = null;

    // Cancel stream subscriptions to prevent memory leaks
    _fcmTokenRefreshSubscription?.cancel();
    _fcmTokenRefreshSubscription = null;
    _supabaseAuthSubscription?.cancel();
    _supabaseAuthSubscription = null;
    _firebaseAuthSubscription?.cancel();
    _firebaseAuthSubscription = null;
    _analyticsDeviceSubscription?.cancel();
    _analyticsDeviceSubscription = null;
    _notificationEvents.dispose();

    _apiClient.dispose();
    _deviceRegisteredController.close();
    _subscriberLoggedInController.close();
    _subscriberLoggedOutController.close();
    _fcmTokenRefreshController.close();

    _instance = null;
    _isInitialized = false;

    PushFireLogger.info('SDK disposed');
  }

  /// Ensure SDK is initialized
  void _ensureInitialized() {
    if (!_isInitialized) {
      throw const PushFireNotInitializedException();
    }
  }
}
