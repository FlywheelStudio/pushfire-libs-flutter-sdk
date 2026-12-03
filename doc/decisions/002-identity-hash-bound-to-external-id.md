# 002: The identity hash is stored with its external ID

Date: 2026-12-03. Status: Proposed (review by Moh in the identity verification PR).

## Context

Backend decision 047 adds an identity hash per user. The hash is an HMAC of one external ID. iOS
Keychain items survive an app uninstall, but SharedPreferences (where the SDK keeps the subscriber)
do not. The Firebase and Supabase auth listeners call `loginSubscriber` without a hash. A hash for
the wrong user is refused even when verification is off.

## Decision

- Store `{externalId, hash}` in secure storage. Send the hash only on a call for that external ID.
- `loginSubscriber` without a hash reuses the hash stored for the same external ID, and deletes a
  hash stored for another one after a successful login.
- `setIdentityHash` with no logged-in subscriber throws `PushFireSubscriberException`.
- `identity_verification_failed` keeps the stored hash. The app replaces it with
  `setIdentityHash` or a new login.

## Alternatives considered

- One global hash value: a reinstall or an auto-login for another user would send a wrong hash.
- `setIdentityHash` before login stores a pending hash: no external ID to bind it to.
- Clear the hash on `identity_verification_failed`: the next call would then fail with
  `identity_verification_required`, which hides the real cause.

## Consequences

- Apps with an auth provider must call `loginSubscriber(identityHash:)` themselves for the first
  login of each user when verification is on.
