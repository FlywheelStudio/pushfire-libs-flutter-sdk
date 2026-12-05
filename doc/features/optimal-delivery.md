# Optimal delivery

Version 0.5.0. Supports backend PR #220, decision 045 (Optimal delivery: send each push at the
subscriber's best hour). Release the SDK after that backend release.

## What it does

1. **Time zone.** Every `register-device` (POST) and `update-device` (PATCH) body carries
   `timezone`, the device's IANA zone. The backend ignores an invalid value and never rejects it.
2. **Session ping.** On app resume, and after `initialize()`, the SDK PATCHes `update-device`
   with the full device body at most once every 30 minutes. The backend records one activity
   sample per subscriber per UTC hour from each successful `register-device`, `update-device` and
   `login-subscriber`, and learns the best push hour from them.

## How it works

- `DeviceService._getTimezone()` calls `FlutterTimezone.getLocalTimezone()`. Version 4.x returns
  a `String`; 5.x returns a `TimezoneInfo`. `DeviceService.timezoneIdentifier()` reads both, so
  the SDK accepts both majors. A throw, null or empty value leaves the field out.
  `DateTime.timeZoneName` is not used: it gives abbreviations such as `PST`.
- `Device.timezone` is optional. `toJson()` writes it only when it is set.
- `_registerNewDevice` and `_updateDevice` store the time of each success in
  `pushfire_last_device_activity_at` (milliseconds since the epoch, UTC, as a string; the Swift
  SDK uses the same key).
- `DeviceService.sessionPing()` sends nothing when no device id or FCM token is stored, when a
  registration is in flight, or when the stored time is less than 30 minutes old. A time more than
  a minute in the future counts as due. It uses the stored FCM token, not a fresh fetch, because a
  fetch can show the permission prompt. `pushNotificationEnabled` is the effective value (OS
  permission and saved preference), as in registration. A `device_not_found` goes through
  `recoverAndRetry`. Concurrent pings share one request. It never throws.
- `PushFireSDKImpl._checkPermissionStatusOnResume` runs the permission check, then the daily
  re-register, then `sessionPing()`. A device call earlier in the same resume resets the timer, so
  the ping is skipped.
- `clearDeviceData()` removes the activity time.

## Testing

`test/services/optimal_delivery_test.dart`: timezone in the register and update bodies, the
omit path, both `flutter_timezone` result shapes, the 30-minute throttle with an injected clock,
no ping without a device, the effective permission, concurrency, errors and 404 recovery.

## Gotchas

- `flutter_timezone` 5.x needs Flutter 3.29+ (`meta ^1.16.0`). On older Flutter, pub resolves
  4.x. CI's `lowest-deps` job runs against 4.0.0.
- A cold start does not report a resume, so `initialize()` also calls the throttled ping.
