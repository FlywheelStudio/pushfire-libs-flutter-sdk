# 409 `device_token_exists` recovery

Version 0.7.0. Implements decision [006](../decisions/006-409-device-token-exists-option-a.md)
(option A, Erik 2026-12-07).

## What it does

When `update-device` refuses a new FCM token with `409 device_token_exists`, the SDK registers
the token, takes the device ID that already has it, and moves the local session onto it.

## How it works

- `DeviceService._performRegistration`, changed-token branch: a `PushFireApiException` with
  `isDeviceTokenExists` goes to `_adoptDeviceOwningToken`.
- `_adoptDeviceOwningToken`: skip (rethrow) when this session already tried the token
  (`_tokenConflictAttempts`). POST `register-device` through `_postRegisterDevice` (no
  `onRegisteredSubscriber` call, so the cached subscriber is not cleared). A failure there
  rethrows and keeps the old device. Otherwise use the returned device, then call
  `onTokenOwnedByAnotherDevice(deviceId, subscriberId)` and only log its errors.
- `SubscriberService.adoptDeviceOwningToken` (never throws, no retry):
  1. Returned subscriber differs from the cached one (always true when anonymous): POST
     `logout-subscriber {deviceId, subscriberId}` with no identity hash.
     `subscriber_device_not_found` counts as detached. Any other error (401 included) ends the
     step with one warning: no login, nothing stored.
  2. No cached subscriber: done.
  3. Cached subscriber, and no login or logout ran since the step began: POST
     `login-subscriber {deviceId, externalId, name?, email?, phone?}` with the hash stored for
     that external ID. Store the subscriber with the returned ID and the new device ID. An error
     logs a warning.
- It takes no session lock and does not wait for the registration: it runs inside one.

## Testing

`test/services/token_conflict_test.dart` (14 tests): 409 → register → adopt; a failed
register-device keeps the old device and a repeated 409 makes no second attempt; anonymous with a
foreign subscriber → detach with no hash, no login, nothing stored; anonymous with a 401 detach →
uses the device, stores no subscriber, one warning, no second detach, and a later login with a
hash goes to the adopted device; anonymous with a 503 detach also uses the device;
`subscriber_device_not_found` counts as detached; logged in with a foreign subscriber → detach (no
hash) then login with the hash and the cached profile; logged in with the same subscriber → login
only; a hash for another external ID is not sent; a failed re-login keeps the device and the local
session; a 401 detach while logged in → uses the device, no login, one warning, no retry; a logout
during the detach wins (no re-login); a login queued behind the recovery finishes (no deadlock);
another 409 code does not recover.

## Gotchas

- **The login RPC deletes or renames another subscriber on the device**
  (`private_login_subscriber_with_anonymous_replacement` does not check that the "anonymous"
  subscriber has no external ID). That is why the SDK detaches first and never logs in when the
  detach fails.
- With identity verification on and an identified other subscriber, the detach gets `401`. The
  app uses the device anyway and logs in nobody; the server still links it to the other
  subscriber, so it receives that subscriber's pushes until a login. A later login then deletes or
  renames that subscriber (login RPC, decision 006 "Known risk"); the backend fix is in progress.
- The re-login overwrites name, email and phone on the server with the cached values.
