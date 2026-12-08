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
  (`_tokenConflictAttempts`). Read the session generation, POST `register-device` through
  `_postRegisterDevice` (no `onRegisteredSubscriber` call, so the cached subscriber is not
  cleared), then call `onTokenOwnedByAnotherDevice(deviceId, subscriberId)`. Use the device only
  when it returns true and the generation did not change; otherwise rethrow the 409.
- `SubscriberService.adoptDeviceOwningToken`:
  1. Returned subscriber differs from the cached one (always true when anonymous): POST
     `logout-subscriber {deviceId, subscriberId}` with no identity hash.
     `subscriber_device_not_found` counts as detached; any other error returns false.
  2. No cached subscriber: return true.
  3. Cached subscriber: POST `login-subscriber {deviceId, externalId, name?, email?, phone?}`
     with the hash stored for that external ID. Store the subscriber with the returned ID and the
     new device ID. Any error returns false.
- It takes no session lock and does not wait for the registration: it runs inside one.

## Testing

`test/services/token_conflict_test.dart` (12 tests): 409 → register → adopt; repeated 409 makes no
second attempt; anonymous with a foreign subscriber → detach with no hash, no login, nothing
stored; refused detach keeps the old device and token; `subscriber_device_not_found` counts as
detached; logged in with a foreign subscriber → detach (no hash) then login with the hash and the
cached profile; logged in with the same subscriber → login only; a hash for another external ID
is not sent; failed re-login keeps the old device and the session; refused detach skips the
login; a login queued behind the recovery finishes (no deadlock); another 409 code does not
recover.

## Gotchas

- **The login RPC deletes or renames another subscriber on the device**
  (`private_login_subscriber_with_anonymous_replacement` does not check that the "anonymous"
  subscriber has no external ID). That is why the SDK detaches first and never logs in when the
  detach fails.
- With identity verification on and an identified other subscriber, the detach gets `401` and the
  device keeps its old token. Each new app session tries once more.
- The re-login overwrites name, email and phone on the server with the cached values.
