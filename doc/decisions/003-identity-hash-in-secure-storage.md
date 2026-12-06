# 003 - The identity hash lives in secure storage

Status: Accepted (Erik, 2026-12-06). Applies to every PushFire app SDK.

## Context

The identity hash (backend decision 047) proves to the API that the app may act as one
subscriber. Anyone who reads the hash from the device can make the hash-protected calls for that
user. Plain app storage (SharedPreferences, `UserDefaults`, AsyncStorage) is not encrypted and is
included in unencrypted device backups.

## Decision

Every app SDK stores the identity hash only in secure storage: the Keychain on iOS, the Keystore
on Android.

## How this SDK does it (0.6.0)

`IdentityHashStore` writes the key `pushfire_identity_hash` through `flutter_secure_storage`
(`FlutterSecureKeyValueStore`): the Keychain on iOS, Keystore-backed encryption on Android. The
value is `{"externalId", "hash"}` as JSON. SharedPreferences never hold the hash. Decision
[002](002-identity-hash-bound-to-external-id.md) binds the stored hash to its external ID. See
[features/identity-verification.md](../features/identity-verification.md).

## Alternatives considered

- Store the hash with the subscriber in SharedPreferences: not encrypted, and readable from a
  backup.
- Keep the hash in memory only: the app must fetch it again after each launch.

## Consequences

- New dependency `flutter_secure_storage` (`>=9.2.4 <12.0.0`).
- An upgrade from flutter_secure_storage 9 straight to 11 loses the stored data (upstream issue).
  The app then gets `identity_verification_required` and must log in with the hash again.
- The SDK keeps the plugin's default iOS Keychain accessibility. A gated call while the device is
  locked reads no hash.
