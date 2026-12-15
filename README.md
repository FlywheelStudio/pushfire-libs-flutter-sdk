# PushFire Flutter SDK

A Flutter SDK for integrating with the PushFire push notification service. This SDK provides easy-to-use APIs for device registration, subscriber management, and tag operations.

## Features

- 🚀 **Automatic Device Registration**: Seamlessly registers devices with FCM tokens
- 👤 **Subscriber Management**: Login, update, and logout subscribers
- 🏷️ **Tag Management**: Add, update, and remove subscriber tags
- 📱 **Cross-Platform**: Works on both iOS and Android
- 🔧 **Configurable**: Customizable API endpoints and settings
- 📊 **Logging**: Built-in logging for debugging
- 🔄 **Event Streams**: Real-time updates via streams
- 🛡️ **Error Handling**: Comprehensive exception handling

## Installation

Add this to your package's `pubspec.yaml` file:

```yaml
dependencies:
  pushfire_sdk: ^0.7.0
```

Then run:

```bash
flutter pub get
```

## Setup

### 1. Firebase Setup

This SDK uses Firebase Cloud Messaging (FCM) for push notifications. You need to:

1. Create a Firebase project at [Firebase Console](https://console.firebase.google.com/)
2. Add your Android/iOS app to the project
3. Install FlutterFire CLI and configure Firebase:
   ```bash
   dart pub global activate flutterfire_cli
   flutterfire configure
   ```
4. This will generate `firebase_options.dart` file with your Firebase configuration
5. Download and add the configuration files:
   - `google-services.json` for Android (place in `android/app/`)
   - `GoogleService-Info.plist` for iOS (place in `ios/Runner/`)
6. Follow the [FlutterFire setup guide](https://firebase.flutter.dev/docs/overview) for platform-specific configuration

### 2. Platform Configuration

#### Android

Add the following to your `android/app/build.gradle`:

```gradle
dependencies {
    implementation 'com.google.firebase:firebase-messaging:23.0.0'
}
```

#### iOS

Enable push notifications in your iOS project:

1. Open `ios/Runner.xcworkspace` in Xcode
2. Select your project target
3. Go to "Signing & Capabilities"
4. Add "Push Notifications" capability
5. Add "Background Modes" capability and enable "Background processing" and "Remote notifications"

## Usage

### 1. Initialize the SDK

Initialize the SDK in your app's `main()` function:

```dart
import 'package:pushfire_sdk/pushfire_sdk.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  
  // Initialize PushFire SDK
  await PushFireSDK.initialize(
    PushFireConfig(
      apiKey: 'pf_pk_your_public_key', // The public key, never pf_sk_
      baseUrl: 'https://api.pushfire.com', // Optional: defaults to production
      enableLogging: true, // Optional: enable for debugging
      timeoutSeconds: 30, // Optional: request timeout
      authProvider: AuthProvider.firebase, // Optional: authentication provider
    ),
  );
  
  runApp(MyApp());
}
```

> **Use the public key.** `apiKey` must be your project's **public** key, which starts with `pf_pk_`.
> Anyone can extract a key from an app binary. **Never ship a secret key (`pf_sk_…`) in an app**: it
> gives full access to your project, including sending pushes to all your users. Keep `pf_sk_` keys
> on your server only.

### 2. Authentication Provider Integration

The PushFire SDK supports automatic subscriber management through authentication providers. When configured, the SDK automatically handles subscriber login/logout based on the user's authentication state.

#### Supported Authentication Providers

- **Firebase Authentication** (`AuthProvider.firebase`)
- **Supabase Authentication** (`AuthProvider.supabase`)  
- **None** (`AuthProvider.none`) - Default, manual subscriber management

#### Firebase Authentication Integration

```dart
await PushFireSDK.initialize(
  PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    authProvider: AuthProvider.firebase,
  ),
);
```

When Firebase Authentication is configured:
- The SDK automatically listens for `authStateChanges()` from `FirebaseAuth.instance`
- When a user signs in, the SDK automatically calls `loginSubscriber()` with:
  - `externalId`: User's UID
  - `email`: User's email (if available)
  - `name`: User's display name or 'Guest' if not available
  - `phone`: User's phone number (if available)
- When a user signs out, the SDK automatically calls `logoutSubscriber()`

The automatic login sends no identity hash the first time a user signs in. If your project requires
[identity verification](#identity-verification), get the hash (for example from the PushFire
Firebase extension) and call `loginSubscriber(externalId: user.uid, identityHash: hash)` after
sign-in. The SDK stores the hash and sends it on later calls for that user.

#### Supabase Authentication Integration

```dart
await PushFireSDK.initialize(
  PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    authProvider: AuthProvider.supabase,
  ),
);
```

When Supabase Authentication is configured:
- The SDK automatically listens for `onAuthStateChange` events from `Supabase.instance.client.auth`
- When a user signs in (`AuthChangeEvent.signedIn`), the SDK automatically calls `loginSubscriber()` with:
  - `externalId`: User's ID
  - `email`: User's email (if available)
  - `name`: User's full_name from metadata or 'Guest' if not available
  - `phone`: User's phone number (if available)
- When a user signs out (`AuthChangeEvent.signedOut`), the SDK automatically calls `logoutSubscriber()`

As with Firebase, if your project requires [identity verification](#identity-verification), call
`loginSubscriber(externalId: user.id, identityHash: hash)` after sign-in with a hash from your server
(for example a Supabase Edge Function).

#### Manual Subscriber Management

```dart
await PushFireSDK.initialize(
  PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    authProvider: AuthProvider.none, // Default
  ),
);
```

When no authentication provider is configured, you must manually manage subscribers using the SDK methods.

### 3. Subscriber Management

#### Login/Register a Subscriber

```dart
try {
  final subscriber = await PushFireSDK.instance.loginSubscriber(
    externalId: 'user123', // Your user ID
    name: 'John Doe',
    email: 'john@example.com',
    phone: '+1234567890',
    timezone: 'America/New_York', // IANA timezone
    identityHash: hashFromYourServer, // See "Identity verification"
  );
  
  print('Subscriber logged in: ${subscriber.id}');
} catch (e) {
  print('Login failed: $e');
}
```

`identityHash` is required for new projects. See [Identity verification](#identity-verification).

#### Update Subscriber

```dart
try {
  final updatedSubscriber = await PushFireSDK.instance.updateSubscriber(
    name: 'John Smith',
    email: 'johnsmith@example.com',
    timezone: 'Europe/London',
  );
  
  print('Subscriber updated: ${updatedSubscriber.name}');
} catch (e) {
  print('Update failed: $e');
}
```

`timezone` is optional for both calls. PushFire accepts IANA timezone names such
as `America/New_York`. Omit it to leave the subscriber timezone unchanged, or
pass `timezone: ''` to clear a previously set timezone. The returned `Subscriber`
also exposes `timezone`. Dart's `DateTime.timeZoneName` may be an abbreviation
such as `EDT`, so do not use it as an IANA timezone identifier.

#### Logout Subscriber

```dart
try {
  await PushFireSDK.instance.logoutSubscriber();
  print('Subscriber logged out');
} catch (e) {
  print('Logout failed: $e');
}
```

The SDK clears the local session even when the logout call fails. When the failure is one a retry
can fix (offline, timeout, `408`, `429`, `5xx`), the SDK keeps the logout and sends it again when
the app starts, when it returns to the foreground, and when PushFire says the device still belongs
to that subscriber. The device then stops getting the old user's pushes. A new login sends the
saved logout once first, then logs in whatever the result.

#### Check Subscriber Status

```dart
// Check if subscriber is logged in
final isLoggedIn = await PushFireSDK.instance.isSubscriberLoggedIn();

// Get current subscriber
final subscriber = await PushFireSDK.instance.getCurrentSubscriber();
if (subscriber != null) {
  print('Current subscriber: ${subscriber.name}');
}
```

### 3. Tag Management

Each tag call names the tag by its ID (UUID) or by its tag key. The tag key is the readable key in
the PushFire console, for example `paid_plan` (1 to 64 characters). Use the `...ByKey` methods
with a key:

```dart
await PushFireSDK.instance.addTagByKey('paid_plan', 'pro');
await PushFireSDK.instance.updateTagByKey('paid_plan', 'team');
await PushFireSDK.instance.removeTagByKey('paid_plan');
```

A tag returned by a `...ByKey` call has `tagKey` set and an empty `tagId`. The bulk methods
(`addTags`, `updateTags`, `removeTags`) take tag IDs.

#### Add Tags

```dart
// Add single tag
try {
  final tag = await PushFireSDK.instance.addTag('user_type', 'premium');
  print('Tag added: ${tag.tagId} = ${tag.value}');
} catch (e) {
  print('Failed to add tag: $e');
}

// Add multiple tags
try {
  final tags = await PushFireSDK.instance.addTags({
    'user_type': 'premium',
    'subscription_plan': 'yearly',
    'region': 'us-west',
  });
  
  print('Added ${tags.length} tags');
} catch (e) {
  print('Failed to add tags: $e');
}
```

#### Update Tags

```dart
// Update single tag
try {
  final tag = await PushFireSDK.instance.updateTag('user_type', 'enterprise');
  print('Tag updated: ${tag.tagId} = ${tag.value}');
} catch (e) {
  print('Failed to update tag: $e');
}

// Update multiple tags
try {
  final tags = await PushFireSDK.instance.updateTags({
    'user_type': 'enterprise',
    'subscription_plan': 'monthly',
  });
  
  print('Updated ${tags.length} tags');
} catch (e) {
  print('Failed to update tags: $e');
}
```

#### Remove Tags

```dart
// Remove single tag
try {
  await PushFireSDK.instance.removeTag('user_type');
  print('Tag removed');
} catch (e) {
  print('Failed to remove tag: $e');
}

// Remove multiple tags
try {
  await PushFireSDK.instance.removeTags(['user_type', 'region']);
  print('Tags removed');
} catch (e) {
  print('Failed to remove tags: $e');
}
```

### 4. Workflow Execution (deprecated)

Start workflows **from your server**, not from the app. Starting a workflow needs a secret key
(`pf_sk_…`), and a secret key must never ship in an app. A public key (`pf_pk_…`) gets
`403 public_ceiling` from `create-workflow-execution`.

These SDK methods are deprecated and will be removed in the next major version:

- `createWorkflowExecution`
- `createImmediateWorkflowForSubscribers`
- `createImmediateWorkflowForSegments`
- `createScheduledWorkflowForSubscribers`
- `createScheduledWorkflowForSegments`

To start a workflow when something happens in the app, call your own backend, and let your backend
call `create-workflow-execution` with the secret key. For example, in Node:

```js
// Server side only. PUSHFIRE_SECRET_KEY is a pf_sk_ key.
await fetch('https://api.pushfire.app/functions/v1/create-workflow-execution', {
  method: 'POST',
  headers: {
    Authorization: `Bearer ${process.env.PUSHFIRE_SECRET_KEY}`,
    'Content-Type': 'application/json',
  },
  body: JSON.stringify({
    data: {
      workflowId: 'welcome-series',
      type: 'Immediate', // or 'Scheduled' with scheduledFor (ISO 8601, UTC)
      target: { type: 'Subscribers', values: [subscriberId] }, // or 'Segments'
    },
  }),
});
```

See the [PushFire API reference](https://www.pushfire.app/docs) for the full request body,
including scheduled runs and segment targets.

### 5. Device Information

```dart
// Get current device
final device = PushFireSDK.instance.currentDevice;
if (device != null) {
  print('Device ID: ${device.id}');
  print('FCM Token: ${device.fcmToken}');
  print('OS: ${device.os} ${device.osVersion}');
}

// Get device ID
final deviceId = await PushFireSDK.instance.getDeviceId();
print('Device ID: $deviceId');

// Get subscriber ID
final subscriberId = await PushFireSDK.instance.getSubscriberId();
print('Subscriber ID: $subscriberId');
```

### 6. Event Streams

Listen to real-time events:

```dart
class MyApp extends StatefulWidget {
  @override
  _MyAppState createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late StreamSubscription _deviceSubscription;
  late StreamSubscription _subscriberSubscription;
  late StreamSubscription _fcmSubscription;
  
  @override
  void initState() {
    super.initState();
    _setupEventListeners();
  }
  
  void _setupEventListeners() {
    // Listen to device registration events
    _deviceSubscription = PushFireSDK.instance.onDeviceRegistered.listen(
      (device) {
        print('Device registered: ${device.id}');
      },
    );
    
    // Listen to subscriber login events
    _subscriberSubscription = PushFireSDK.instance.onSubscriberLoggedIn.listen(
      (subscriber) {
        print('Subscriber logged in: ${subscriber.name}');
      },
    );
    
    // Listen to FCM token refresh events
    _fcmSubscription = PushFireSDK.instance.onFcmTokenRefresh.listen(
      (token) {
        print('FCM token refreshed: $token');
      },
    );
  }
  
  @override
  void dispose() {
    _deviceSubscription.cancel();
    _subscriberSubscription.cancel();
    _fcmSubscription.cancel();
    super.dispose();
  }
  
  // ... rest of your widget
}
```

### 7. Notification taps and the push link

A push from PushFire can carry a link (the FCM data key `link`), for example `myapp://workout/42`
or an `https` universal link. The SDK gives you the link and the data when the user taps the
notification. It does not open the link: your app decides (router, `url_launcher`, ULink).

```dart
// Every tap: the one that started the app and each tap while the app runs
// in the background. Subscribing after initialize() still gets the cold-start tap.
PushFireSDK.instance.onNotificationOpened.listen((opened) {
  final link = opened.link; // null when the push has no link
  if (link != null) router.go(Uri.parse(link).path);
  print(opened.data); // the full FCM data
});
```

The SDK reads `FirebaseMessaging.instance.getInitialMessage()` during `initialize()` and reports
every open to PushFire. Firebase returns that message only once, so your own call to it after
`initialize()` returns null. If you need the cold-start tap outside the stream, call
`PushFireSDK.instance.getInitialNotification()`: it returns the same value on every call and sends
no second receipt. Handle the cold-start tap in the stream or in `getInitialNotification()`, not
in both, or the app opens the screen twice. For a tap the SDK cannot see (for example a local
notification your app showed), call `PushFireSDK.instance.handleNotificationOpened(message)`.

The PushFire API and console send the `link` key from the release that ships the push link
(backend PR #253). Until then, `link` is null for PushFire pushes; `data` and the tap callback work
for every push.

### 8. Error Handling

The SDK provides specific exception types for different error scenarios:

```dart
try {
  await PushFireSDK.instance.loginSubscriber(externalId: 'user123');
} on PushFireNotInitializedException {
  print('SDK not initialized');
} on PushFireSubscriberException catch (e) {
  print('Subscriber error: ${e.message}');
} on PushFireIdentityVerificationException catch (e) {
  // Missing or wrong identity hash. Not retried by the SDK.
  print('Identity verification: ${e.code}');
} on PushFireApiException catch (e) {
  print('API error: ${e.message} (${e.statusCode})');
} on PushFireNetworkException catch (e) {
  print('Network error: ${e.message}');
} catch (e) {
  print('Unknown error: $e');
}
```

### 9. Advanced Usage

#### Reset SDK

```dart
// Reset SDK and clear all data
await PushFireSDK.instance.reset();
```

#### Dispose SDK

```dart
// Dispose SDK resources (call when app is shutting down)
PushFireSDK.dispose();
```

#### Check Initialization Status

```dart
if (PushFireSDK.isInitialized) {
  print('SDK is ready to use');
} else {
  print('SDK needs to be initialized');
}
```

## Identity verification

Identity verification proves to PushFire that the app user owns the external ID the app logs in
with. Without it, anyone who extracts your public key from the app can log in as any of your users,
receive their pushes, and change their tags.

Your server computes an **identity hash** for each user with the project's **identity secret**
(`pfid_…`, from **Settings** in the PushFire console). The app passes the hash to
`loginSubscriber`. The SDK stores it in secure storage (iOS Keychain, Android Keystore) and sends it
in the `X-PushFire-Identity-Hash` header on `login-subscriber`, `logout-subscriber`,
`update-subscriber` and the tag calls.

- **New projects** require it. `loginSubscriber` fails without a hash.
- **Existing projects** can turn it on in the console now. It becomes required for every project
  on **2027-12-03**. A hash that is sent and is wrong is refused even before you turn it on, so you
  can test your integration first.

**1. Compute the hash on your server.** It is HMAC-SHA256 of the external ID (as a string) with the
identity secret, as 64 lowercase hex characters. Never put the identity secret in the app.

```js
// Node, server side only
import { createHmac } from 'node:crypto';

function pushfireIdentityHash(externalId) {
  return createHmac('sha256', process.env.PUSHFIRE_IDENTITY_SECRET)
    .update(String(externalId))
    .digest('hex');
}

// Return it to your signed-in user, for example in your login response.
res.json({ pushfireIdentityHash: pushfireIdentityHash(user.id) });
```

**2. Pass it to `loginSubscriber`.**

```dart
await PushFireSDK.instance.loginSubscriber(
  externalId: user.id,
  identityHash: response.pushfireIdentityHash,
);
```

The SDK clears the hash on `logoutSubscriber()` and `reset()`. It sends a stored hash only for the
external ID it was given for.

**Firebase Auth users.** If you sign users in with Firebase Auth, the PushFire Firebase extension can
issue the hash for the signed-in user, so you need no server code of your own.

**Rotating the secret.** After you rotate the identity secret in the console, the previous secret
stays valid for 7 days. Get a new hash from your server in that time and call:

```dart
await PushFireSDK.instance.setIdentityHash(newHash);
```

**Errors.** The SDK throws a subclass of `PushFireIdentityVerificationException` (itself a
`PushFireApiException` with status 401). The SDK does not retry these. Get a new hash and log in
again.

| Exception | Code | Meaning |
| --- | --- | --- |
| `PushFireIdentityVerificationRequiredException` | `identity_verification_required` | Verification is on and no hash was sent, or the project has no identity secret yet |
| `PushFireIdentityVerificationFailedException` | `identity_verification_failed` | The hash does not match the external ID, or was made with an old secret |

Full guide: https://www.pushfire.app/docs/guides/identity-verification

## Configuration Options

### PushFireConfig

| Parameter | Type | Required | Default | Description |
|-----------|------|----------|---------|-------------|
| `apiKey` | String | Yes | - | Your project's **public** key (`pf_pk_…`). Never a secret key (`pf_sk_…`) |
| `baseUrl` | String | No | `https://api.pushfire.app/functions/v1/` | API base URL |
| `enableLogging` | bool | No | `false` | Enable debug logging |
| `timeoutSeconds` | int | No | `30` | Request timeout in seconds |
| `authProvider` | AuthProvider | No | `AuthProvider.none` | Authentication provider for automatic subscriber management |
| `requestNotificationPermission` | bool | No | `true` | Automatically request notification permissions during SDK initialization |

> **Logging & privacy:** When `enableLogging` is `true`, the SDK logs the field names of each API request and response, never their values. It never logs the external ID, email, name, phone, metadata, tag values, identity hash or API key, and never the full FCM token (a masked token keeps only its first and last 10 characters). Log lines name the PushFire subscriber ID, the device ID and tag IDs, so support can trace a request. Logging is **off by default** and uses `dart:developer`. Do not forward SDK logs from production builds with logging enabled.

## Notification Permissions

The PushFire SDK provides flexible notification permission handling to accommodate different app requirements and user experience strategies.

### Automatic Permission Request

By default, the SDK automatically requests notification permissions during initialization:

```dart
await PushFireSDK.initialize(
  config: PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    requestNotificationPermission: true, // Default behavior
  ),
);
```

### Manual Permission Request

For apps that prefer to request permissions at a more appropriate time in the user journey:

```dart
// Initialize without automatic permission request
await PushFireSDK.initialize(
  config: PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    requestNotificationPermission: false,
  ),
);

// Later, when appropriate for your UX
bool permissionGranted = await PushFireSDK.instance.requestNotificationPermission();
if (permissionGranted) {
  print('Notification permission granted');
} else {
  print('Notification permission denied');
}
```

### Platform-Specific Behavior

The SDK handles platform-specific permission requirements:

- **iOS**: Uses Firebase Messaging's permission system with appropriate settings for alerts, badges, and sounds
- **Android**: Handles runtime permissions for Android 13+ (API level 33+) and gracefully handles older versions
- **Web**: Not supported. On web the SDK does nothing: `initialize()` logs a warning and returns, and the other calls return early

### Handling Permanently Denied Permission

Once the user denies the notification prompt (iOS: any denial; Android: the second
denial), calling `requestNotificationPermission()` again no longer shows a system
dialog — it returns `false` without prompting. At that point the only way for the
user to enable notifications is through the OS settings app. Use
`openNotificationSettings()` to send them there:

```dart
final granted = await PushFireSDK.instance.requestNotificationPermission();
if (!granted) {
  // The prompt was suppressed (permanently denied). Explain why notifications
  // matter, then deep-link the user into the settings app.
  final open = await showEnableNotificationsDialog(); // your own UI
  if (open) {
    await PushFireSDK.instance.openNotificationSettings();
  }
}
```

### Syncing Permission Changes Made in Settings

When the user grants or revokes the notification permission from the OS settings
app, PushFire needs to know so it stops or resumes delivery. The SDK handles this
automatically: it observes the app lifecycle and, whenever the app returns to the
foreground, re-checks the OS permission and updates the device on the server if it
changed. No action is required for the common case.

If you need to force an immediate sync — for example right after the user returns
from `openNotificationSettings()` — call `syncNotificationPermission()`:

```dart
await PushFireSDK.instance.openNotificationSettings();

// ...after the user comes back to your app
final status = await PushFireSDK.instance.syncNotificationPermission();
if (status?.isPermissionGranted ?? false) {
  print('Notifications enabled and synced to PushFire');
}
```

`syncNotificationPermission()` re-checks the OS permission, re-registers the device
with PushFire if it changed, and returns the current `NotificationStatus`.

### Best Practices for Permissions

1. **Context Matters**: Request permissions when users understand the value of notifications
2. **Graceful Degradation**: Your app should work even if permissions are denied
3. **Re-request Strategy**: `requestNotificationPermission()` re-prompts only while the permission is still undetermined. Once it is permanently denied the call returns `false` without a dialog — send the user to `openNotificationSettings()` instead
4. **User Education**: Explain the benefits before requesting permissions

### Permission Status Handling

The SDK automatically:
- Logs permission request outcomes for debugging
- Continues device registration even if permissions are denied
- Detects permission changes made in the OS settings when the app returns to the foreground, and re-registers the device to sync the change to PushFire
- Exposes `syncNotificationPermission()` to force that sync on demand, and `openNotificationSettings()` to deep-link the user into the settings app

## Push analytics

The SDK reports to PushFire when a push is delivered and when the user opens it. PushFire shows
these numbers on broadcasts, workflow push nodes and API messages. The feature is per project
(`feature.push_analytics`). PushFire turns it on per project. When it is off, the API answers
`403 feature_disabled`. The SDK then stops sending for the rest of the session and reports no
error.

Every PushFire push carries a message ID in its data (`pf_mid`). The SDK ignores a push without it.

| Event | When | App code |
| --- | --- | --- |
| `opened` | Tap while the app is in the background (`onMessageOpenedApp`) | None |
| `opened` | Tap that started the app | Call `getInitialNotification()` (see above) |
| `delivered` | Push received while the app is in the foreground (`onMessage`) | None |
| `delivered` | Push received while the app is in the background, Android | Call `handleBackgroundMessage` from your background handler |
| `delivered` | Push received while the app is in the background or closed, iOS | Needs a Notification Service Extension (see below) |

```dart
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  await PushFireSDK.handleBackgroundMessage(message, pushFireConfig);
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
  await PushFireSDK.initialize(pushFireConfig);
  runApp(const MyApp());
}
```

The SDK never registers a background handler itself, because Firebase keeps only one. Each
background run is a new session, so a `403 feature_disabled` there drops the receipt silently.

The SDK stores each receipt on the device first and sends the stored receipts in one request. A
receipt recorded offline goes out on the next launch or resume. The store keeps at most 200
receipts. The SDK also reports once per build whether the iOS app has a Notification Service
Extension, so the PushFire console can show which delivery numbers are exact.

**iOS limit.** iOS does not start the Flutter app for a push in the background or for a closed
app. Only a Notification Service Extension runs then. PushFire sets `mutable-content: 1` on every
push, so iOS runs an extension if the app has one. The extension reports the receipt with
`POST track-message-events` and `"origin": "extension"`. Without an extension, iOS delivery for a
closed app is an estimate (sent minus failed), and opens stay exact.

To get exact iOS delivery, add the PushFire Swift extension helper (Swift SDK 0.5.0 or later):

1. Open `ios/Runner.xcworkspace` in Xcode and add a **Notification Service Extension** target.
2. Add the package `https://github.com/FlywheelStudio/pushfire-swift-sdk` (0.5.0 or later), and add
   only its `PushFireNotificationExtension` product to the extension target. This product does not
   link Firebase.
3. Subclass `PushFireNotificationService` and give it your public key. The Flutter SDK does not
   share its configuration through an App Group, so the extension needs the key itself:

   ```swift
   import PushFireNotificationExtension

   final class NotificationService: PushFireNotificationService {
       override var apiKey: String? { "pf_pk_your_public_key" }
   }
   ```

If the app already has an extension, call the helper from its `didReceive` instead, then call the
content handler:

```swift
PushFireDelivery.reportDelivery(of: request, appGroup: nil, apiKey: "pf_pk_your_public_key") {
    contentHandler(request.content)  // or your changed content
}
```

The [Swift SDK README](https://github.com/FlywheelStudio/pushfire-swift-sdk#push-receipts) has the
details.

## Device Registration and Recovery

The SDK keeps the device registered without app code:

- **Daily re-register.** The SDK calls `register-device` at least once every 24 hours, even when the FCM token and the permission did not change. It checks on `initialize()`, on an FCM token refresh, and when the app returns to the foreground. The call is idempotent for the same token. It also tells PushFire that the token is still in use, so PushFire does not remove the device as dead.
- **Device not found.** If PushFire answers `404` with code `device_not_found` (or a "device not found" message from an older backend) to `update-device`, `login-subscriber`, `logout-subscriber` or `setNotificationEnabled`, the SDK clears the stored device id, registers the device again with the current token, and retries the request once with the new id. It never retries more than once. After a failed recovery, it waits 30 seconds, doubling up to 1 hour, before it tries again.
- **Subscriber removed on the server.** If `register-device` reports that this device now belongs to a different subscriber (for example after you erase the subscriber on the server), the SDK clears the cached subscriber and emits `onSubscriberLoggedOut`. It does not log the subscriber in again by itself. Call `loginSubscriber()` again if the user is still signed in.
- **Logout after an erase.** If the server answers `subscriber_device_not_found`, the device is already detached from that subscriber. `logoutSubscriber()` clears the local session and does not throw.
- **New token already on another device.** If `update-device` answers `409` with code `device_token_exists`, another device row in the project already has the new FCM token. The SDK registers the token and uses that device. If that device belongs to another subscriber, the SDK first detaches it with `logout-subscriber` and never takes that subscriber over. If a subscriber is logged in, the SDK then logs it in again on that device, with the identity hash stored for its external ID. The SDK uses the new device only when every step succeeds, and tries once per token per app session.
- **Login during a registration.** `loginSubscriber()` and `logoutSubscriber()` wait for a registration in flight. The SDK ignores the subscriber in a `register-device` reply that was sent before the latest login or logout, so a late reply cannot log out a user who just logged in.
- **First registration failed.** When the app returns to the foreground and no device is registered (for example the first `register-device` call failed offline), the SDK registers it then.

`PushFireApiException.code` holds the server's stable error code (for example `device_not_found`). The SDK reads `errors[].code` and `errors[].message`, and falls back to the top-level `message` and `error` fields of older backends.

## Optimal delivery

Optimal delivery sends a push at the hour each subscriber is most likely to open the app. The SDK supplies the data automatically. You write no code.

- **Time zone.** Every `register-device` and `update-device` call carries the device's IANA time zone (for example `Europe/Madrid`) in the `timezone` field. The SDK reads it from the platform with [`flutter_timezone`](https://pub.dev/packages/flutter_timezone). If the lookup fails, the SDK leaves the field out.
- **Session ping.** When the app returns to the foreground, and after `initialize()`, the SDK sends the full device body to `update-device` at most once every 30 minutes. Any other successful `register-device` or `update-device` call counts as the ping, so a resume makes at most one device call. The SDK skips the ping when no device is registered. A failed ping is logged and never throws.

PushFire records one activity sample per subscriber per UTC hour from these calls and learns each subscriber's best push hour. This needs a PushFire backend with Optimal delivery. An older backend ignores the `timezone` field.

## Error Types

- `PushFireException` - Base exception class
- `PushFireApiException` - API-related errors
- `PushFireIdentityVerificationException` - Missing or wrong identity hash (HTTP 401). Subclasses: `PushFireIdentityVerificationRequiredException`, `PushFireIdentityVerificationFailedException`
- `PushFireNotInitializedException` - SDK not initialized
- `PushFireConfigurationException` - Configuration errors
- `PushFireDeviceException` - Device registration errors
- `PushFireSubscriberException` - Subscriber operation errors
- `PushFireTagException` - Tag operation errors
- `PushFireNetworkException` - Network connectivity errors

## Best Practices

1. **Initialize Early**: Call `PushFireSDK.initialize()` as early as possible in your app lifecycle
2. **Handle Errors**: Always wrap SDK calls in try-catch blocks
3. **Check Status**: Use `isSubscriberLoggedIn()` before performing subscriber operations
4. **Listen to Events**: Use event streams to react to SDK state changes
5. **Dispose Resources**: Call `PushFireSDK.dispose()` when your app shuts down
6. **Enable Logging**: Use `enableLogging: true` during development for debugging

## Troubleshooting

### Common Issues

1. **SDK Not Initialized**
   - Ensure you call `PushFireSDK.initialize()` before using any other methods
   - Check that initialization completes successfully

2. **Device Registration Fails**
   - Verify Firebase setup is correct
   - Check that FCM is properly configured
   - Ensure device has internet connectivity

3. **API Errors**
   - Verify your API key is correct, and that it is the public key (`pf_pk_…`)
   - `identity_verification_required` or `identity_verification_failed`: see [Identity verification](#identity-verification)
   - Check that the base URL is accessible
   - Ensure your PushFire account is active

4. **Subscriber Operations Fail**
   - Make sure a subscriber is logged in before performing operations
   - Verify the external ID is valid

### Debug Logging

Enable logging to see detailed information about SDK operations:

```dart
await PushFireSDK.initialize(
  PushFireConfig(
    apiKey: 'pf_pk_your_public_key',
    enableLogging: true, // Enable this for debugging
  ),
);
```

## Support

For issues and questions:

1. Check the [troubleshooting section](#troubleshooting)
2. Review the [API documentation](https://docs.pushfire.com)
3. Contact support at support@pushfire.com

## License

This project is licensed under the MIT License - see the LICENSE file for details.
