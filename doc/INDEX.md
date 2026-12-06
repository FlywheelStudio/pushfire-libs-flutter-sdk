# Docs index

- [STATE.md](STATE.md) - in progress, completed, backlog
- [features/optimal-delivery.md](features/optimal-delivery.md) - automatic time zone and session ping for Optimal delivery
- [features/device-recovery.md](features/device-recovery.md) - daily re-register, 404 recovery, erase handling, API error parsing
- [features/identity-verification.md](features/identity-verification.md) - identity hash on subscriber and tag calls, secure storage, typed 401 errors
- [decisions/001-no-automatic-relogin.md](decisions/001-no-automatic-relogin.md) - the SDK clears a stale subscriber and does not log in again by itself
- [decisions/002-identity-hash-bound-to-external-id.md](decisions/002-identity-hash-bound-to-external-id.md) - the identity hash is stored and sent only for its own external ID
- [decisions/003-identity-hash-in-secure-storage.md](decisions/003-identity-hash-in-secure-storage.md) - every app SDK stores the identity hash in the Keychain or the Keystore
- [decisions/004-tag-calls-accept-tag-key.md](decisions/004-tag-calls-accept-tag-key.md) - every SDK accepts a tag key in tag calls (not built here yet)
- [decisions/005-no-bulk-tag-calls-in-the-beta-sdks.md](decisions/005-no-bulk-tag-calls-in-the-beta-sdks.md) - the React Native and Android betas ship without bulk tag calls
