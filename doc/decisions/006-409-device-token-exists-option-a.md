# 006 - On 409 `device_token_exists`, use the device that has the token

Status: Accepted (Erik, 2026-12-07). Option A. Applies to every PushFire app SDK. Built in this
SDK in 0.7.0.

## Context

When FCM gives the app a new token, the SDK sends it to `update-device` for the stored device.
If another device row in the project already has that token, the API answers `409` with code
`device_token_exists`. Up to 0.6.0 the SDK logged a warning and kept the old token. Each launch
sent the same request and got the same 409, so the device could stay on a dead token.

`register-device` (`private_register_device_with_anonymous_subscriber`, backend migration
`20261202030000_push_token_hygiene_and_retry.sql`) returns the existing `deviceId` and its
`subscriberId` for a token that is already in the project.

## Decision

On 409 `device_token_exists`, the SDK calls `register-device` with the new token and uses the
returned device ID.

- **Locally logged in** (an external ID is cached): when the returned subscriber is not the cached
  one, detach the device with `logout-subscriber`. Then call `login-subscriber` on the returned
  device with the cached external ID, name, email and phone, and the identity hash bound to that
  external ID (decision 002).
- **Locally anonymous**: detach the device with `logout-subscriber`. The device moves to a new
  anonymous subscriber. The SDK never takes over the other subscriber. Anonymous subscribers
  belong to one device, so the other device's subscriber is never this device's own.
- The detach sends no identity hash. The stored hash belongs to the local external ID, not to the
  other subscriber, and a wrong hash fails even while verification is off.
- The SDK stores the returned device ID only when every step succeeds and no login or logout ran
  in the meantime (session generation, issue #23). Otherwise it keeps the old device ID and the
  old token and rethrows the 409.
- One attempt per FCM token per app session. A refused attempt never loops.

## Why logout before login

`private_login_subscriber_with_anonymous_replacement` treats any other subscriber linked to the
device as the anonymous one: when the external ID exists it deletes that subscriber (tags,
history, the row); when it does not exist it writes the new external ID onto that subscriber. It
does not check whether that subscriber has an external ID. A login on a device that another
person still has would delete or rename that person. The detach first makes the login safe.

## When the detach is refused

`logout-subscriber` accepts the public key (action `subscribers:edit`). The identity check passes
when verification is off, or when the other subscriber is anonymous. When the project requires
identity verification and the other subscriber has an external ID, the API answers `401
identity_verification_required`, because the app cannot hold that person's hash. The SDK then
keeps its old device and does not log in. That is the safest result: the alternatives delete or
rename the other subscriber, or keep a device whose server subscriber the app cannot control. The
next app session tries once more.

## Alternatives considered

- **Keep the old token (0.6.0 behavior).** Rejected by Erik: the device can stay on a dead token.
- **Log in again without the detach.** Rejected: the login RPC deletes or renames the other
  subscriber.
- **Use the device even when the detach fails.** Rejected: a later login on that device would
  delete or rename the other subscriber.

## Consequences

- A recovery makes up to three requests (`register-device`, `logout-subscriber`,
  `login-subscriber`) once per token per session.
- The re-login sends the cached name, email and phone, because `login-subscriber` overwrites them
  with the values it gets. A value that changed on the server since the last login is replaced
  with the cached one.
- With identity verification on and an identified other subscriber, the device keeps its old
  token. The backend could allow a detach of a device by token; that is a backend change.
