# Session races (issue #23)

Version 0.7.0. Fixes three device and subscriber state races found in the React Native port. The
React Native and Android betas (`feature/initial-sdk`) fix the same races; this port follows the
Android design.

## What it does

1. **Late register-device reply.** `loginSubscriber` and `logoutSubscriber` wait for a
   registration in flight. A reply to a `register-device` request sent before the latest login or
   logout no longer clears the new session.
2. **Failed logout.** A logout that fails with an error a retry can fix is saved and sent again
   until the server confirms it, so the device stops getting the old user's pushes.
3. **Unretried first registration.** On resume, the SDK registers the device when no device ID is
   stored.

## How it works

- `SubscriberService._generation` changes at the start of login and logout, again just before the
  login stores its subscriber, and in `finally`. `DeviceService._registerNewDevice` reads it
  (`sessionGeneration`) before the POST and passes it to `onRegisteredSubscriber`, which ignores a
  reply with an older value.
- Login, logout and the pending-logout retry run one at a time through `SubscriberService._locked`
  (a future chain). Both call `DeviceService.waitForRegistration()` first.
- Nothing that runs inside a registration takes the session lock. `onRegisteredSubscriber` starts
  the pending-logout retry with `unawaited`, and the 409 recovery (decision 006) uses its own
  requests. Otherwise a login holding the lock and waiting for the registration would deadlock.
- Pending logout: secure storage key `pushfire_pending_logout`, JSON
  `{"deviceId", "subscriberId", "hash"}` (secure storage because it can hold the identity hash,
  decision 003). Saved when `logout-subscriber` fails with a network error, a timeout, `408`, `429`
  or `5xx`. Not saved for an identity error or another `4xx`.
- `retryPendingLogout()` runs at the end of `initialize()`'s first registration, on each resume
  (`PushFireSDKImpl.runResumeChecks`), and when a register reply names the pending subscriber. It
  ends on success, `subscriber_device_not_found` and final errors, and keeps the entry on a
  retryable error. A login sends the pending logout once first, so the old subscriber leaves the
  device before `login-subscriber`. Whatever the result, the login goes on and deletes the entry. A register reply with another subscriber deletes the entry unsent.
- `PushFireSDKImpl.runResumeChecks` (static, testable): no device ID → `registerDevice()`;
  otherwise the permission check and the daily re-register. Then the pending logout, then the
  session ping.

## Testing

`test/services/session_races_test.dart` (20 tests, real `PushFireApiClient` over `MockClient` with
held responses, timeouts on the async-order tests): login and logout wait for a registration; a
reply sent during a login is ignored; a current reply still clears; generation changes; 503 and
network errors saved in secure storage only; 401 and 400 not saved; the retry sends the same
logout with the hash; kept on 5xx, dropped on a final error and on
`subscriber_device_not_found`; a login sends it first and goes on after a 503 or a final error; a register reply triggers or drops it; resume
registers a missing device, sends the pending logout, and skips registration when a device exists.

## Gotchas

- The local session is cleared at once, also when the logout is saved. The app sees
  `onSubscriberLoggedOut` and the error, as before.
- A saved logout whose device was later deleted ends on its first retry (404).
