# Changelog

## [0.7.1] - 2026-12-15

### Changed
- **SDK logs no longer contain the external ID.** With `enableLogging` on, earlier versions logged the external ID at login (`Starting subscriber login: <externalId>`) and the Firebase or Supabase user ID on auto-login. The SDK now never logs the external ID, email, name, phone, tag values, identity hash or the full FCM token. This includes logged errors: an invalid workflow target and a corrupt stored subscriber no longer put the value in the log. Log lines that name the subscriber use the PushFire subscriber ID.

## [0.7.0] - 2026-12-08

### Added
- **Notification tap callback with the push link.** `PushFireSDK.instance.onNotificationOpened` is a stream of `PushFireNotificationOpened` events for every tap: the tap that started the app and each tap while the app runs in the background. A listener that subscribes after `initialize()` still gets the cold-start tap. `PushFireSDK.instance.getInitialNotification()` returns the cold-start tap too, the same value on every call, with no second receipt. Each has `link` (the FCM data key `link`, for example `myapp://workout/42`), `data` and `messageId`. The SDK does not open the link: your app decides. PushFire sends `link` from the API release that ships the push link (backend PR #253, not in production on 2026-12-08); until then `link` is null. Handle the cold-start tap in the stream or in `getInitialNotification()`, not both.
- **Push receipts (push analytics).** The SDK reports `opened` for each tap and `delivered` for each push received while the app is in the foreground, to PushFire's `track-message-events`. Receipts recorded offline are sent on the next launch or resume. When push analytics is off for your project, the API answers `403 feature_disabled`; the SDK stops sending for the session and reports no error. `PushFireSDK.handleBackgroundMessage(message, config)` reports `delivered` from your own FirebaseMessaging background handler. `PushFireSDK.instance.handleNotificationOpened(message)` reports a tap your app read itself. On iOS, delivery to a closed app needs a Notification Service Extension; without one, iOS delivery is an estimate and opens stay exact.
- **Tag calls by tag key.** `addTagByKey`, `updateTagByKey` and `removeTagByKey` name the tag by its key (for example `paid_plan`, 1 to 64 characters) instead of its ID. `SubscriberTag.tagKey` holds the key; `tagId` is empty for a call by key. The tag ID methods and the bulk methods do not change.

### Changed
- **The SDK reads `FirebaseMessaging.instance.getInitialMessage()` during `initialize()`** so every open counts. Firebase returns that message only once, so the app's own call after `initialize()` now returns null. Use `onNotificationOpened` or `getInitialNotification()` instead.

### Fixed
- **A late `register-device` reply no longer logs out a user who just logged in.** `loginSubscriber` and `logoutSubscriber` wait for a registration in flight, and the SDK ignores the subscriber in a reply to a request sent before the latest login or logout.
- **A failed logout no longer leaves the device linked to the old user.** When `logout-subscriber` fails offline, on a timeout, `408`, `429` or `5xx`, the SDK saves the logout in secure storage and sends it again on start, on resume, and when `register-device` says the device still belongs to that subscriber. A new login sends it once first, then logs in whatever the result. The local session is still cleared at once and the error still reaches your code.
- **A failed first registration is retried on resume.** Before, a device whose first `register-device` call failed stayed unregistered until the next cold start or token refresh.
- **A new FCM token that another device already has no longer leaves the device on a dead token.** When `update-device` answers `409 device_token_exists`, the SDK registers the token and uses the device that has it. If that device belongs to another subscriber, the SDK detaches it first and never takes that subscriber over. A logged-in subscriber logs in again on that device with its stored identity hash. One attempt per token per app session. When that detach fails (for example `401` with identity verification on), the SDK still uses the device, logs in nobody, logs one warning and does not retry.

## [0.6.0] - 2026-12-06

### Added
- **Identity verification.** `loginSubscriber` takes an optional `identityHash`: the HMAC-SHA256 of the external ID that your server computes with the project's identity secret. The SDK stores it in secure storage (iOS Keychain, Android Keystore, through `flutter_secure_storage`) together with its external ID, and sends it in the `X-PushFire-Identity-Hash` header on `login-subscriber`, `logout-subscriber`, `update-subscriber`, `add-subscriber-tag`, `update-subscriber-tag` and `remove-subscriber-tag`. It never sends a hash stored for a different external ID, and it clears the hash on logout, on `reset()`, and when the server moves the device to another subscriber. New projects require the hash; existing projects require it from 2027-12-03. The SDK never computes the hash. See https://www.pushfire.app/docs/guides/identity-verification
- `setIdentityHash(String hash)` replaces the hash of the logged-in subscriber, for example after you rotate the identity secret.
- `PushFireIdentityVerificationException`, with `PushFireIdentityVerificationRequiredException` (`401 identity_verification_required`) and `PushFireIdentityVerificationFailedException` (`401 identity_verification_failed`). Both extend `PushFireApiException`. The SDK does not retry them, a tag batch (`addTags`, `updateTags`, `removeTags`) stops at the first one, and a device recovery does not start its backoff on them.
- New dependency: `flutter_secure_storage` (`>=9.2.4 <12.0.0`).

### Deprecated
- `createWorkflowExecution`, `createImmediateWorkflowForSubscribers`, `createImmediateWorkflowForSegments`, `createScheduledWorkflowForSubscribers` and `createScheduledWorkflowForSegments`. Starting a workflow needs the secret key (`pf_sk_`), which must never ship in an app; a public key gets `403 public_ceiling`. Call `create-workflow-execution` from your server. These methods will be removed in the next major version.

### Changed
- **Debug logging writes field names only.** With `enableLogging: true`, API requests and responses were logged with redacted values (a masked FCM token, `<redacted>` for PII, plain external IDs). They are now logged as field names only, such as `data.externalId, data.email`. A response body that is not JSON is logged as its length. The identity hash header is never logged.
- The README says that `apiKey` must be the public key (`pf_pk_…`) and never a secret key (`pf_sk_…`).

## [0.5.0]

### Added
- **Automatic time zone on device calls.** Every `register-device` and `update-device` body carries the device's IANA time zone (for example `Europe/Madrid`) in a new `timezone` field, read with `flutter_timezone`. If the lookup fails, the SDK leaves the field out. `Device.timezone` exposes the value.
- **Session ping on resume, at most every 30 minutes.** When the app returns to the foreground, and after `initialize()`, the SDK sends the full device body to `update-device`. Any successful `register-device` or `update-device` call resets the 30-minute timer (`pushfire_last_device_activity_at`), so a resume makes at most one device call. No ping without a registered device; a failed ping never throws.

Optimal delivery uses both to learn each subscriber's best push hour. Needs a PushFire backend with Optimal delivery; an older backend ignores the new field.

### Changed
- **New dependency `flutter_timezone` (`>=4.0.0 <6.0.0`).** The minimum Dart SDK is now 3.4.0 and the minimum Flutter is 3.22.0, as `flutter_timezone` requires. Version 5.x needs Flutter 3.29 or later; on older Flutter, pub picks 4.x.

## [0.4.0]

### Added
- **Daily re-register.** The SDK calls `register-device` at least once every 24 hours, even when the FCM token and the permission did not change. It checks on `initialize()`, on an FCM token refresh and on app resume, and stores the time of the last successful call (`pushfire_last_registered_at`). PushFire marks a device whose token fails as invalidated; `register-device` clears the mark, so a device in use is not purged as dead.
- **Recovery from a deleted device.** When `update-device`, `login-subscriber`, `logout-subscriber` or `setNotificationEnabled` gets `404 device_not_found` (or a "device not found" message from an older backend), the SDK clears the stored device id, registers again with the current token and retries once with the new id. One recovery per operation; after a failed recovery the SDK backs off for 30 seconds, doubling up to 1 hour. A gateway 404 ("Requested function was not found") and `subscriber_not_found` do not start a recovery.
- `PushFireApiException.isDeviceNotFound` and `isSubscriberDeviceNotFound`.

### Changed
- **The cached subscriber is cleared when the server moved the device.** If `register-device` returns a subscriber id that differs from the cached one (for example after a server-side subscriber erase), the SDK clears the cached subscriber and emits `onSubscriberLoggedOut`. It does not log in again by itself.
- **`logoutSubscriber()` no longer throws on `subscriber_device_not_found`.** The device is already detached from the subscriber, so the SDK clears the local session and returns.
- **Error parsing reads the new API error shape.** `PushFireApiException.code` comes from `errors[0].code`, and the message from `errors[].message`, then `message`, then `error`. A field of an unexpected type is ignored instead of failing the parse.
- A recovery registration keeps a saved `setNotificationEnabled(false)`. The default preference is written only when none is saved.

### Fixed
- **Automatic login and logout from the Firebase or Supabase auth listener no longer raise an uncaught async error.** The listeners called `loginSubscriber()` and `logoutSubscriber()` without awaiting or catching them. Errors are now caught and logged.

## [0.3.4]

### Fixed
- **Apps on firebase_core 4.x or 5.x can now add the SDK.** The firebase_core constraint stopped at `<4.0.0`, so `pub get` failed in any app on a current Firebase release. Supported ranges are now firebase_core `>=3.14.0 <6.0.0`, firebase_messaging `<18.0.0`, firebase_auth `<8.0.0`, device_info_plus `<14.0.0`, and package_info_plus `<11.0.0`. permission_handler stays `<13.0.0` because 13.x requires Android compileSdk 37. The direct `firebase_auth_platform_interface` and `firebase_auth_web` dependencies were removed: the SDK never imported them, and their pins blocked newer firebase_auth. Newer firebase_messaging adds `AuthorizationStatus.deniedPermanently`, which is now treated as denied.

  Moving to firebase_core 4.x or 5.x raises the native minimums your app must meet (Firebase iOS SDK and Android BoM versions, minimum iOS deployment target and Android minSdk). Check the FlutterFire changelogs for the major you upgrade to.

## [0.3.3]

### Added
- `loginSubscriber` and `updateSubscriber` accept an optional IANA `timezone` (for example, `America/New_York`). Omitting it leaves the server value unchanged; pass an empty string to clear it. The current `Subscriber` exposes the timezone and preserves it in local storage.

## [0.3.2]

### Security
- **Debug logging no longer writes the FCM token or subscriber PII.** With `enableLogging: true`, three sites wrote secrets verbatim: device registration logged `Device.toJson()`, which carries the full FCM token — a send capability, in logs that other tooling reads and crash collectors sweep up; subscriber login logged the whole payload, including name, email, phone and metadata; and tag operations logged tag values, which routinely hold an email, plan or region. Every request body also reached the API request logger verbatim, repeating the same values at debug level. Bodies are now redacted: the token keeps a first/last-ten mask so it stays correlatable with the server, and everything else becomes `<redacted>`. Identifiers — `externalId`, `deviceId`, `subscriberId`, `tagId` — are left readable, since they are what a support ticket is traced by. Response bodies are redacted too, because `register-device` returns the device row and `login-subscriber` the subscriber row. The API key was never affected; the `Authorization` header is not passed to a logger.

### Fixed
- **`registerDevice` no longer creates duplicate device rows.** It reads the stored device id, makes a network round trip, then writes the id back, with no guard across the awaits. Two callers entering before either wrote both saw no id, both POSTed, and created two device rows for one device — the second write won locally, leaving the first orphaned server-side while it still held the same FCM token. Reachable whenever auto-registration at init, the FCM token-refresh handler, the foreground permission check, or `requestNotificationPermission` overlapped. Registration is now single-flight: concurrent callers join the in-flight attempt, and the guard is released on failure so a failed attempt does not wedge later callers.
- **Overlapping permission checks are coalesced.** The previous guard covered only the app-resume path, so an FCM token refresh arriving during a resume ran two checks at once. `syncNotificationPermission()` and the token-refresh handler now share one guard, and callers that join it receive null, so one permission change still emits exactly one `onDeviceRegistered`.
- **`reset()` now clears everything it promises to.** Two failure modes: a stored subscriber blob whose `id` was null did not count as logged in, so the gated logout skipped it and the blob — name, email, phone — survived a call documented as clearing all local state, meaning that on a shared device the next user's session began holding the previous user's details. And `logoutSubscriber` clears locally then rethrows, so a failed logout request escaped `reset()` and `clearDeviceData()` never ran, leaving the device id, FCM token, permission status and preference behind. Both clears are now unconditional and run after a logout that cannot escape.

## [0.3.1]

### Fixed
- **Notification permission changes now sync to PushFire when the app is resumed, not just on cold start.** When the OS notification permission changed while the app stayed alive (common on some OEMs, e.g. Samsung, which do not kill the app on a settings toggle), the resume-time reconciliation saved the new permission status *before* `registerDevice` compared against it, so `registerDevice` saw "no change" and skipped the server update — leaving the device stuck at its previous `pushNotificationEnabled` value in PushFire (a re-grant kept showing as denied). The saved status is no longer written up front; `registerDevice` now detects the change and PATCHes, and persists the status only after a successful sync (so a failed sync is retried on the next resume instead of being lost). Developer opt-out via `setNotificationEnabled(false)` still survives an OS re-grant.

## [0.3.0]

### Added
- **`syncNotificationPermission()`** — forces an immediate re-check of the OS notification permission and syncs any change to PushFire (re-registering the device when it changed), returning the current `NotificationStatus`. Previously this only happened automatically when the app returned to the foreground, with no way to trigger it on demand.
- **`openNotificationSettings()`** — deep-links the user into the OS settings page for the app (wraps `permission_handler`'s `openAppSettings()`). Use it for the permanently-denied case, where `requestNotificationPermission()` no longer shows a system prompt.
- **`PushFireConfig.getFcmTokenOverride`** — optional `Future<String?> Function()` hook to supply your own (e.g. APNS-aware) FCM token fetcher. Previously only reachable via an internal test-only constructor. A constructor-level override still takes precedence when present.
- **`PushFireConfig.iosRegisterWithoutPrompt`** (iOS only, default `false`) — when `requestNotificationPermission` is `false`, opt in to trigger remote-notification registration without showing the authorization dialog, so an APNS/FCM token can still be obtained. Implemented via provisional authorization. Note: provisional authorization is not "no authorization" — it delivers notifications quietly to Notification Center and the user may be asked later to keep or disable them. For a truly authorization-free registration, call `application.registerForRemoteNotifications()` from your AppDelegate and leave this `false`.

### Fixed
- **iOS auto-registration no longer hard-fails with `apns-token-not-set`.** On iOS the APNS token is delivered asynchronously by Apple after `registerForRemoteNotifications`, so calling `FirebaseMessaging.getToken()` during `initialize()` could throw `[firebase_messaging/apns-token-not-set]` and leave the device unregistered. `DeviceService` now waits for the APNS token (polls `getAPNSToken()` up to 10 times at 500ms) before requesting the FCM token. If the token never arrives (simulator, offline, or registration was never triggered), it skips `getToken()` and returns null instead of throwing — the device registers later via the existing `onTokenRefresh` listener.

### Docs
- Rewrote the README notification-permissions section: documented the denied → settings flow, the automatic and on-demand permission sync, and corrected the "re-request strategy" guidance (re-requesting no longer prompts once permanently denied).

## [0.2.1]

### Fixed
- **API error messages now surface the server's actual error** instead of a generic "API request failed". The parser additionally reads validation-style `{"errors":[{"message":...}]}` responses (joining multiple messages), and when no recognized field is present it falls back to the raw response body. Non-JSON error bodies (e.g. HTML gateway pages) are shown as-is; only a truly empty body falls back to "API request failed with status &lt;n&gt;". (The full body was already available via `PushFireApiException.responseBody`.)

## [0.2.0]

### Changed
- **Default API base URL** is now `https://api.pushfire.app/functions/v1/` (was the raw Supabase functions URL). Functionally identical endpoint; keeps the backend project ref out of the SDK and logs. Override via `PushFireConfig.baseUrl` is unaffected.
- **Clearer API error logging**: failed requests now log a single `API error: <METHOD> <endpoint> -> HTTP <status> code=<code> msg="<message>"` line instead of a misleading "Unexpected error" plus duplicate "X failed" lines across layers.

### Fixed
- **Structured API exceptions are preserved**: a non-2xx response now throws a `PushFireApiException` whose `statusCode`, `code`, and `responseBody` are populated, instead of being re-wrapped into a generic exception with `statusCode == null`.

### ⚠️ Potentially breaking
- **Request timeouts now throw `PushFireNetworkException`** with a clear "timed out after Ns" message. Previously a timeout surfaced as a generic `PushFireApiException` with an "Unexpected error" message. If you catch `PushFireApiException` specifically to handle timeouts, also catch `PushFireNetworkException` — or catch the shared base `PushFireException`. (`SocketException`/`HttpException` already mapped to `PushFireNetworkException`.)

### Internal
- `PushFireApiClient` accepts an injectable `http.Client` for testing; added API client error/timeout/network test coverage.

## [0.1.11]

### Added
- **Notification Preference Management**: Developer-controlled notification opt-out with two-layer control system
  - `setNotificationEnabled(bool)` — toggle PushFire notifications independently of OS permissions
  - `getNotificationStatus()` — returns both OS permission state and PushFire preference
  - `SetNotificationResult` enum — indicates success or OS permission denied
  - `NotificationStatus` model — exposes `isPermissionGranted` (OS) and `isEnabled` (preference)
  - Returns `systemPermissionDenied` when trying to enable with OS permission off (no silent failures)
  - Short-circuits when preference already matches (avoids unnecessary server calls)
  - Saves preference locally before server call — next auto-sync reconciles on failure

### Changed
- **Preference-Aware Auto-Sync**: App resume and token refresh now respect developer-set preference
  - OS revoked → always disables on server
  - OS re-granted + preference enabled → restores notifications
  - OS re-granted + preference disabled → does nothing (respects developer opt-out)
- **registerDevice()**: Uses `osPermission && (savedPreference ?? true)` instead of raw OS check
- **clearDeviceData()**: Also clears the notification preference key

### Fixed
- **OS Permission Tracking**: `registerDevice()` now saves raw OS permission status instead of the effective (combined) value, preventing spurious server calls after preference toggles

## [0.1.10]

### Added
- **Web Platform Guard**: SDK now silently no-ops on web instead of throwing exceptions
  - `initialize()` logs a warning and returns immediately on web
  - All instance methods return safe defaults (null, false, empty list/map, empty streams)
  - `isInitialized` returns `false` on web
  - `dispose()` is a no-op on web
  - Apps using PushFire in multi-platform Flutter projects will no longer crash on web

## [0.1.9]

### Fixed
- **Auth Auto-Login Race Condition**: Prevented auth state listener from overwriting subscriber data on token refreshes and app restarts
  - Both Firebase and Supabase listeners now skip `loginSubscriber` if already logged in as the same user
  - Checks `current.externalId` before calling login to avoid unnecessary API calls
- **Guest Name Fallback**: Removed hardcoded `'Guest'` fallback for subscriber name
  - Auth listeners now pass `null` instead of `'Guest'` when `displayName` is unavailable
  - Prevents overwriting manually-set subscriber names via `updateSubscriber()`

## [0.1.8]

### Added
- **Subscriber Metadata**: Added `metadata` field (`Map<String, dynamic>?`) to the `Subscriber` model
  - Supports arbitrary key-value pairs matching the backend `metadata jsonb` column
  - Wired through the full call chain: `PushFireSDK` → `PushFireSDKImpl` → `SubscriberService` → API
  - Available in both `loginSubscriber()` and `updateSubscriber()` methods

### Fixed
- **Local Persistence**: Replaced query-string encoding with JSON encoding for subscriber data storage
  - Fixes corruption of complex data types (maps, nested values) during local persistence
  - `storeSubscriberData` and `getCurrentSubscriber` now use `json.encode`/`json.decode`
- **Equality & HashCode**: Improved `Subscriber` equality and hash code for correctness
  - Added deep equality comparison supporting nested maps and lists in metadata
  - Fixed hash code to be order-independent and handle nested structures recursively

## [0.1.7]
- Release version 0.1.7

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.7]

### Fixed
- **Supabase Auth Listener**: Fixed auto-subscriber registration for existing sessions
  - Handle `initialSession` event so users already logged in are registered on SDK init
  - Handle `userUpdated` event to re-register subscriber when profile changes
  - Previously only `signedIn` was handled, missing already-authenticated users

## [0.1.6]

### Fixed
- **CI/CD Pipeline**: Fixed release workflow analysis errors
  - Excluded example directory from analysis to prevent firebase_options.dart errors
  - Removed generated plugin files from git tracking
  - Updated workflows to regenerate plugin files before publishing

### Technical Improvements
- **Git Configuration**: 
  - Added generated plugin files to .gitignore
  - Cleaned up tracked generated files from repository
  - Improved workflow reliability for automated publishing

## [0.1.5]

### Added
- **GitHub Actions Workflows**: Automated CI/CD pipeline for testing and publishing
  - CI workflow for continuous integration on pushes and PRs
  - Release workflow that automatically publishes to pub.dev when tags are pushed
  - Automatic version management from git tags
  - GitHub Releases creation with release notes

### Technical Implementation
- **Workflow Automation**: 
  - Automated testing, analysis, and dry-run verification
  - OIDC-based authentication for pub.dev publishing
  - Version extraction and file updates from git tags
  - GitHub Releases with installation instructions

## [0.1.4]

### Fixed
- **Memory Leaks**: Fixed stream subscription memory leaks by properly storing and cancelling all subscriptions
  - FCM token refresh listener now properly cancelled on dispose
  - Firebase auth state listener now properly cancelled on dispose
  - Supabase auth state listener now properly cancelled on dispose
- **Race Conditions**: Fixed race condition in app lifecycle permission checking
  - Added guard flag to prevent overlapping permission checks
  - Proper async handling with `unawaited()` for fire-and-forget futures
- **Double Registration**: Fixed redundant device registration when permission status changes
  - `checkAndHandlePermissionStatusChange()` now returns the registered Device directly
  - Eliminates unnecessary API calls when permission changes are detected
- **Permission Status Inconsistency**: Fixed inconsistency between permission checking and requesting
  - `_isPushNotificationEnabled()` now correctly recognizes both `authorized` and `provisional` status
  - Ensures iOS provisional permission is properly registered as enabled
- **Dependency Conflicts**: Fixed `permission_handler` version constraint to support both 11.x and 12.x
  - Updated constraint from `^11.3.1` to `>=11.3.1 <13.0.0`
  - Resolves conflicts with packages requiring `permission_handler` 12.x

### Enhanced
- **Android 13+ Permission Handling**: Improved Android 13+ (API 33+) notification permission support
  - Added `permission_handler` package for accurate permission status checking
  - Proper handling of `POST_NOTIFICATIONS` runtime permission
  - Better detection of permission status on first launch
- **Automatic Permission Detection**: Added automatic detection of permission status changes
  - Monitors app lifecycle to detect when permissions are enabled after being denied
  - Automatically re-registers device when permission status changes from denied to authorized
  - Checks permission status on app resume and FCM token refresh
- **Permission Status Tracking**: Added persistent tracking of permission status
  - Stores last known permission status in SharedPreferences
  - Detects changes from denied to authorized state
  - Automatically updates device registration when permissions are enabled

### Technical Improvements
- **Resource Management**: Proper cleanup of all stream subscriptions and observers
- **Error Handling**: Improved error handling in permission checking flows
- **Code Quality**: Fixed analyzer warnings and followed Dart best practices
- **Platform Support**: Enhanced Android 13+ support with dedicated permission handling

## [0.1.3]

### Added
- **Notification Permission Control**: Flexible notification permission handling for better user experience
  - `requestNotificationPermission` parameter in `PushFireConfig` to control automatic permission requests
  - `requestNotificationPermission()` method for manual permission requests at appropriate times
  - Platform-specific permission handling for iOS, Android, and Web

### Enhanced
- **Permission Management**:
  - Automatic permission request during SDK initialization (default behavior)
  - Option to disable automatic requests for custom UX flows
  - Manual permission request method with boolean return value
  - Automatic device re-registration when permissions are granted manually

- **Platform-Specific Behavior**:
  - iOS: Proper Firebase Messaging permission settings for alerts, badges, and sounds
  - Android: Runtime permission handling for Android 13+ (API level 33+)
  - Web: Browser notification permission requests through Firebase Messaging

- **Developer Experience**:
  - Comprehensive logging for permission request outcomes
  - Graceful handling of permission denial scenarios
  - Device registration continues even without notification permissions
  - Support for manual permission grants through device settings

### Technical Implementation
- **Configuration Options**: Added `requestNotificationPermission` to `PushFireConfig` class
- **Service Enhancement**: Updated `DeviceService` to handle conditional permission requests
- **SDK Interface**: Added public `requestNotificationPermission()` method to main SDK interface
- **Error Handling**: Robust permission status checking and logging

### Documentation
- **README Updates**: Complete notification permission configuration guide
- **Code Examples**: Detailed examples for automatic and manual permission strategies
- **Best Practices**: Guidelines for optimal permission request timing and user experience

## [0.1.2]

### Added
- **Configuration Options**: Enhanced SDK configuration with additional parameters
  - `timeoutSeconds` parameter for API request timeout configuration
  - `enableLogging` parameter for debug logging control

## [0.1.1]

### Added
- **Authentication Provider Integration**: Automatic subscriber management through authentication providers
  - `AuthProvider` enum with support for `firebase`, `supabase`, and `none` options
  - `authProvider` parameter in `PushFireConfig` for configuring authentication integration
  - Automatic subscriber login/logout based on authentication state changes

### Enhanced
- **Firebase Authentication Integration**:
  - Automatic listening for `authStateChanges()` from `FirebaseAuth.instance`
  - Auto-login with user UID as external ID, plus email, display name, and phone number
  - Auto-logout when user signs out of Firebase Authentication

- **Supabase Authentication Integration**:
  - Automatic listening for `onAuthStateChange` events from Supabase client
  - Auto-login with user ID as external ID, plus email, full_name metadata, and phone number
  - Auto-logout when user signs out of Supabase Authentication

- **Configuration Options**:
  - Added `authProvider` parameter to `PushFireConfig` class
  - Defaults to `AuthProvider.none` for manual subscriber management
  - Comprehensive documentation for all authentication provider options

### Technical Implementation
- **Service Integration**: Authentication state listeners integrated into `PushFireSDKImpl`
- **Dependency Management**: Support for both `firebase_auth` and `supabase_flutter` packages
- **Error Handling**: Graceful handling of authentication state changes and edge cases
- **Logging**: Comprehensive logging for authentication events and state changes

### Documentation
- **README Updates**: Complete authentication provider configuration guide
- **Code Examples**: Detailed examples for Firebase, Supabase, and manual configurations
- **Configuration Reference**: Updated configuration options table with `authProvider` parameter

## [0.1.0] 

### Added
- **Workflow Execution API**: Complete workflow execution system with support for immediate and scheduled workflows
  - `createWorkflowExecution()` - Advanced method for custom workflow execution requests
  - `createImmediateWorkflowForSubscribers()` - Execute workflows immediately for specific subscribers
  - `createImmediateWorkflowForSegments()` - Execute workflows immediately for specific segments
  - `createScheduledWorkflowForSubscribers()` - Schedule workflows for future execution targeting subscribers
  - `createScheduledWorkflowForSegments()` - Schedule workflows for future execution targeting segments

- **New Data Models**:
  - `WorkflowExecutionRequest` - Main request model with validation and JSON serialization
  - `WorkflowTarget` - Target configuration supporting subscribers and segments
  - `WorkflowExecutionType` - Enum for immediate vs scheduled execution types
  - `WorkflowTargetType` - Enum for subscriber vs segment targeting

- **Technical Implementation**:
  - New `WorkflowService` class for API integration and request handling
  - Comprehensive input validation including UUID format verification
  - Proper error handling with `PushFireApiException` integration
  - Full logging support for debugging and monitoring

- **Developer Experience**:
  - Updated example application with complete workflow execution demo UI
  - Comprehensive documentation with code examples for all workflow methods
  - Type-safe API with proper Dart null safety support

## 0.0.9

* Downgraded `package_info_plus` dependency to `^8.3.0` to resolve compatibility issues.


## 0.0.8

* Downgraded `firebase_messaging` dependency from `^15.2.8` to `^15.1.0` to resolve compatibility issues with `firebase_core_platform_interface` 5.4.0.

## 0.0.7

* Updated `firebase_messaging` dependency from `^14.7.9` to `^15.2.8` to resolve compatibility issues with `firebase_core` 3.x.

## 0.0.6

### Changed
- Downgraded `firebase_messaging` dependency from `^15.2.9` to `^14.7.9` to resolve `firebase_core_platform_interface` version conflicts

## 0.0.5 - 2025-06-19

### Changed
- Updated `firebase_core` dependency constraint from `^3.15.1` to `'>=3.14.0 <4.0.0'` to resolve version conflicts

## [0.0.4] - 2025-06-19

### Changed
- Updated device_info_plus dependency constraint from ^9.1.1 to '>=9.1.1 <12.0.0' to resolve version conflicts

## [0.0.2] - 2025-06-19
### Changed
- bump firebase_core to 3.8.0


## [0.0.2] - 2025-06-19

### Changed
- Version bump to 0.0.2

## [0.0.1] - 2025-06-10

### Added
- Initial release of PushFire Flutter SDK
- Basic subscriber management functionality
- Device registration with FCM integration
- Tag management capabilities
- Core API client implementation
- Automatic device registration with FCM integration
- Subscriber management (login, update, logout)
- Tag management (add, update, remove single and multiple tags)
- Configurable SDK with custom API endpoints and settings
- Comprehensive error handling with specific exception types
- Event streams for real-time updates
- Built-in logging system for debugging
- Cross-platform support (iOS and Android)
- Complete API coverage for PushFire service

### Features
- **Device Management**
  - Automatic device registration on SDK initialization
  - FCM token management and refresh handling
  - Device information collection (OS, version, manufacturer, etc.)
  - Persistent device storage

- **Subscriber Management**
  - Login/register subscribers with external ID
  - Update subscriber information (name, email, phone)
  - Logout functionality with data cleanup
  - Persistent subscriber storage

- **Tag Management**
  - Add individual tags to subscribers
  - Update existing tag values
  - Remove tags from subscribers
  - Batch operations for multiple tags
  - Error handling for partial failures

- **Configuration**
  - Customizable API base URL
  - API key authentication
  - Configurable request timeouts
  - Debug logging toggle

- **Error Handling**
  - Specific exception types for different error scenarios
  - Network error handling
  - API error handling with status codes
  - Configuration validation

- **Event Streams**
  - Device registration events
  - Subscriber login/logout events
  - FCM token refresh events
  - Real-time status updates

- **Developer Experience**
  - Comprehensive documentation
  - Example application
  - TypeScript-style documentation
  - Best practices guide
  - Troubleshooting guide

### Dependencies
- `flutter`: SDK integration
- `firebase_messaging`: FCM token management
- `http`: API communication
- `device_info_plus`: Device information collection
- `package_info_plus`: App version information
- `shared_preferences`: Local data persistence
- `logging`: Debug logging system

### Platform Support
- iOS 11.0+
- Android API level 21+
- Flutter 3.0.0+
- Dart 3.0.0+

### API Endpoints Covered
- `POST /devices` - Register device
- `PATCH /devices/{id}` - Update device
- `POST /subscribers/login` - Login subscriber
- `PATCH /subscribers/{id}` - Update subscriber
- `POST /subscribers/logout` - Logout subscriber
- `POST /subscribers/tags` - Add subscriber tag
- `PATCH /subscribers/tags` - Update subscriber tag
- `DELETE /subscribers/tags` - Remove subscriber tag

### Security
- API key authentication for all requests
- Secure storage of sensitive data
- No hardcoded credentials
- HTTPS-only communication

### Performance
- Efficient API request batching
- Minimal memory footprint
- Optimized for mobile devices
- Background processing support

[1.0.0]: https://github.com/pushfire/flutter-sdk/releases/tag/v1.0.0
