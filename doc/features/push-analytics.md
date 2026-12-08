# Push analytics and the notification tap callback

Version 0.7.0. Reports push `delivered` and `opened` receipts to PushFire (backend decision 049,
`track-message-events`, live since backend v1.35.0, gated per project by `feature.push_analytics`)
and passes taps with the push link to the app (issue #22, backend decision 051 / PR #253, not in production yet). SDK
decision: [007](../decisions/007-sdk-reads-every-open.md) (the SDK reads every open itself).
 Ported from the uncommitted draft in the `flutter-push-analytics` worktree.

## What it does

1. **Opened.** A tap while the app runs in the background (`FirebaseMessaging.onMessageOpenedApp`)
   reports `opened` and emits `onNotificationOpened`. During `initialize()` the SDK reads the tap
   that started the app, reports `opened` once, and emits it; the first listener gets it, also
   when it subscribes later. `getInitialNotification()` returns the same value and sends no
   second receipt.
2. **Delivered.** A push received in the foreground (`FirebaseMessaging.onMessage`) reports
   `delivered`, origin `app`. `PushFireSDK.handleBackgroundMessage(message, config)` reports it
   from the app's own background handler.
3. **Tap callback.** `PushFireNotificationOpened` carries `link` (FCM data key `link`), `data` and
   `messageId` (`pf_mid`). The SDK does not open the link.
4. **Capability report.** `pushAnalytics: true` and, on iOS, `notificationExtension` (whether the
   app bundle has a Notification Service Extension), once per value.

## How it works

- `lib/src/services/notification_events_service.dart`: `NotificationEventsService` takes the
  `onMessage` and `onMessageOpenedApp` streams and a `getInitialMessage` function, so tests run
  with no Firebase. `start()` (called by `initialize()`) reads the initial message through `initialNotification()`,
  which caches its future: one Firebase read, one `opened`. With no listener, the event waits in
  `_pendingInitial`; `onNotificationOpened` is a `Stream.multi` that hands it to the first
  listener, then forwards the broadcast stream.
- `lib/src/services/message_analytics_service.dart`: `MessageAnalyticsService`.
  - `record` adds `{messageId, type, occurredAt, origin}` to the queue (SharedPreferences
    `pushfire_message_events`, JSON list), then `flush`. One event per (`messageId`, `type`). Max
    200 events; the oldest is dropped. `occurredAt` is ISO-8601 UTC with milliseconds.
  - `messageIdFrom` accepts a non-empty `pf_mid` of at most 100 characters (the API limit).
  - `flush` reloads SharedPreferences (a background isolate can have written the queue), then
    sends `POST track-message-events` with up to 100 events per call until the queue is empty. One
    flush at a time; a call during a flush joins it and the flush runs once more.
  - `200`: the sent events leave the queue; their keys stay in memory, so a second report of the
    same tap in the same launch is not sent.
  - `403 feature_disabled`: drop the queue, stop for the session (in-memory flag), no error. The
    capability report counts as sent, because the server records capabilities even with the flag
    off.
  - Any other failure: the events stay for the next flush.
- Flush triggers in `PushFireSDKImpl`: end of `initialize()`, app resume, every
  `onDeviceRegistered` event, each recorded event.
- `lib/src/utils/notification_extension_detector.dart`: lists `PlugIns/*.appex` next to
  `Platform.resolvedExecutable` and searches each `Info.plist` (binary or XML) for
  `NSExtensionPointIdentifier` and `com.apple.usernotifications.service`. `true`, `false`, or
  `null` (bundle unreadable; the key is then left out).
- `PushFireSDKImpl.handleBackgroundMessage`: when the SDK is initialized in the isolate, it records
  through the running service. Otherwise it builds a `PushFireApiClient` from the given config,
  reads the device ID from SharedPreferences, records `delivered`, and closes the client.
- `reset()` clears the queue and the stored capability report. No path throws into the app.

## Public API

- `PushFireSDK.instance.onNotificationOpened` → `Stream<PushFireNotificationOpened>`
- `PushFireSDK.instance.getInitialNotification()` → `Future<PushFireNotificationOpened?>`
- `PushFireSDK.instance.handleNotificationOpened(RemoteMessage)`
- `PushFireSDK.handleBackgroundMessage(RemoteMessage, PushFireConfig)` (static)
- `PushFireNotificationOpened { String? link; Map<String, dynamic> data; String? messageId; }`

## External services

- PushFire API `track-message-events`, action `devices:edit`, same `Authorization` header as
  `update-device`. Body `{ data: { deviceId?, capabilities?, events: [{ messageId, type,
  occurredAt?, origin? }] } }`; reply `200 { data: { accepted, duplicate, rejected } }`. A bad or
  foreign message ID counts as `rejected`, never as an error.
- The push worker adds `pf_mid` and `link` to the FCM data, and `mutable-content: 1` to every APNs
  payload.

## Testing

- `test/services/notification_events_test.dart`: link parsing; background tap emits and reports;
  a non-PushFire push is emitted but not reported; `start` reads the initial message once, reports
  and emits it; `getInitialNotification` after `start` returns the same value with no second
  receipt; a listener that subscribes after `start` gets the buffered event, a second listener
  only later taps; a failing Firebase call gives null; dedupe; foreground delivered; `403
  feature_disabled` stops the session; the background handler sends, skips a push without
  `pf_mid`, and keeps a failed receipt.
- `test/services/message_analytics_service_test.dart` (ported): payload parsing, body, dedupe, the
  cap of 200, batches of 100, corrupt queue, `403 feature_disabled` (queue dropped, capabilities
  stored), another `403`, retries, the capability report.
- `test/utils/notification_extension_detector_test.dart` (ported).
- Not covered: the FirebaseMessaging streams on a device, and the detector on a real iOS build.

## Gotchas

- **iOS delivery for a closed app.** iOS runs no Flutter code then. Only a Notification Service
  Extension can report it (`origin: "extension"`). The PushFire Swift extension helper is not
  released, so a Flutter app has no ready-made extension yet. Without one, iOS delivery is an
  estimate and opens stay exact.
- **Background handler.** The SDK never calls `FirebaseMessaging.onBackgroundMessage`: Firebase
  keeps one handler, and the SDK would replace the app's. Each background isolate is a new session,
  so a `403 feature_disabled` there drops the receipt silently. Two isolates can write the queue
  at the same time; the last write wins and a receipt can be lost.
- **Initial message.** Firebase returns it once and the SDK reads it during `initialize()`, so the
  app's own `FirebaseMessaging.instance.getInitialMessage()` returns null after that. The
  cold-start tap reaches both `onNotificationOpened` and `getInitialNotification()`: handle it in
  one of them.
- **Android background delivery.** FlutterFire's `FlutterFirebaseMessagingReceiver` sends every
  message that arrives while the app is not in the foreground, notification payload included, to
  the background handler. After a force stop Android delivers nothing to the app, so no receipt.
  Not checked on a device in this release.
