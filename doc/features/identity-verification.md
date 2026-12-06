# Identity verification

Version 0.6.0, released on pub.dev 2026-12-06 (tag `v0.6.0`). Implements the SDK side of backend
decision 047 (`pushfire-backend` `docs/decisions/047-identity-verification.md`, live in production
since backend v1.32.0 on 2026-12-03, off for every project until the project turns it on).
Existing projects keep unverified access until 2027-12-03. SDK decisions:
[002](../decisions/002-identity-hash-bound-to-external-id.md) (hash bound to its external ID),
[003](../decisions/003-identity-hash-in-secure-storage.md) (secure storage),
[004](../decisions/004-tag-calls-accept-tag-key.md) (tag keys, not built yet).

## What it does

1. `loginSubscriber(identityHash:)` sends the hash in `X-PushFire-Identity-Hash` and stores it in
   secure storage with its external ID.
2. Later calls send the stored hash on the six gated endpoints: `login-subscriber`,
   `logout-subscriber`, `update-subscriber`, `add-subscriber-tag`, `update-subscriber-tag`,
   `remove-subscriber-tag`. Never on `register-device` or `update-device`.
3. `setIdentityHash(hash)` replaces the hash of the logged-in subscriber (secret rotation).
4. HTTP 401 with `identity_verification_required` or `identity_verification_failed` throws a typed
   exception. Nothing retries it.
5. The SDK never computes the hash. The identity secret must not ship in an app.

## How it works

- `lib/src/storage/identity_hash_store.dart`: `IdentityHashStore` over a `SecureKeyValueStore`
  (`FlutterSecureKeyValueStore` in production, a fake in tests). Key `pushfire_identity_hash`,
  value JSON `{"externalId", "hash"}`. `hashFor(externalId)` returns the hash only for the same
  external ID. An in-memory copy avoids a Keychain read per call. A failed read is not cached, so
  the next call reads again.
- `PushFireApiClient.post/patch/delete(..., identityHash:)` adds the header only for endpoints in
  `PushFireApiClient.identityEndpoints`. `_handleResponse` maps the two 401 codes to
  `PushFireIdentityVerificationRequiredException` / `...FailedException` (both extend
  `PushFireIdentityVerificationException extends PushFireApiException`).
- `SubscriberService.loginSubscriber`: hash = the argument, or the hash stored for the same external
  ID. On success it saves the hash; with no hash it deletes a hash stored for another external ID.
  A failed login saves nothing.
- `logoutSubscriber` reads the hash before any local clear. `clearSubscriberData()` clears the
  hash, which covers logout, `reset()` and `onSubscriberDetached`.
- `TagService` gets the hash from `SubscriberService.currentIdentityHash()`. The batch methods
  rethrow an identity exception at once instead of trying the remaining tags.
- `DeviceService.recoverAndRetry`: an identity exception from the retried call counts as a
  successful recovery (the device came back), so it does not start the backoff.

## External services

- PushFire API, decision 047. Header `X-PushFire-Identity-Hash`, 64 lowercase hex characters.
- Firebase extension 0.3.0: the `getIdentityHash` callable returns `{ externalId, identityHash }`
  for the signed-in Firebase Auth user. The SDK does not call it; the app passes the result to
  `loginSubscriber`.

## Testing

`test/services/identity_verification_test.dart`:

- The five decision 047 vectors with `package:crypto` (dev dependency only), plus `123` as an int.
- Header present on all six endpoints, absent without a hash, never on `register-device` /
  `update-device`.
- 401 codes map to the typed exceptions; other 401 codes and a 403 do not.
- Secure storage holds the hash, SharedPreferences does not; read back after a restart.
- Logout sends the hash then clears it, also when the logout call fails.
- A hash for another external ID is never sent.
- No retry on identity errors; recovery does not loop; tag batches stop at the first error.
- A secure storage read error gives no hash and is retried.

## Gotchas

- **Automatic login sends no new hash.** The Firebase and Supabase listeners call
  `loginSubscriber` without a hash. With verification on, the first automatic login fails with
  `identity_verification_required` (caught and logged). The app must call `loginSubscriber` with
  the hash itself. Later launches skip the automatic login for the same user.
- **iOS Keychain survives an uninstall.** That is why the hash is bound to its external ID.
- **Keychain accessibility** is the plugin default (unlocked). A gated call while the device is
  locked reads no hash. The option class differs between flutter_secure_storage 9 (`IOSOptions`)
  and 11 (`AppleOptions`), so the SDK does not set it.
- **Open state races (issue #23).** A late `register-device` reply, a failed logout and an
  unretried first registration can leave the device or subscriber state out of date. Not fixed
  in 0.6.0.
- **flutter_secure_storage 9 to 11 directly** loses stored data (upstream: upgrade to 10 first).
  The app then gets `identity_verification_required` and must log in with the hash again.
