# Docs index

- [STATE.md](STATE.md) - in progress, completed, backlog
- [features/push-analytics.md](features/push-analytics.md) - delivered and opened receipts, the notification tap callback with the push link
- [features/session-races.md](features/session-races.md) - late register reply, saved and retried logout, first registration retried on resume (issue #23)
- [features/token-conflict-recovery.md](features/token-conflict-recovery.md) - 409 `device_token_exists`: use the device that has the token
- [features/tag-keys.md](features/tag-keys.md) - tag calls by tag key (issue #25)
- [features/optimal-delivery.md](features/optimal-delivery.md) - automatic time zone and session ping for Optimal delivery
- [features/device-recovery.md](features/device-recovery.md) - daily re-register, 404 recovery, erase handling, API error parsing
- [features/identity-verification.md](features/identity-verification.md) - identity hash on subscriber and tag calls, secure storage, typed 401 errors
- [decisions/001-no-automatic-relogin.md](decisions/001-no-automatic-relogin.md) - the SDK clears a stale subscriber and does not log in again by itself
- [decisions/002-identity-hash-bound-to-external-id.md](decisions/002-identity-hash-bound-to-external-id.md) - the identity hash is stored and sent only for its own external ID
- [decisions/003-identity-hash-in-secure-storage.md](decisions/003-identity-hash-in-secure-storage.md) - every app SDK stores the identity hash in the Keychain or the Keystore
- [decisions/004-tag-calls-accept-tag-key.md](decisions/004-tag-calls-accept-tag-key.md) - every SDK accepts a tag key in tag calls (built in 0.7.0)
- [decisions/005-no-bulk-tag-calls-in-the-beta-sdks.md](decisions/005-no-bulk-tag-calls-in-the-beta-sdks.md) - the React Native and Android betas ship without bulk tag calls
- [decisions/006-409-device-token-exists-option-a.md](decisions/006-409-device-token-exists-option-a.md) - on 409 `device_token_exists`, use the device that has the token (option A)
- [decisions/007-sdk-reads-every-open.md](decisions/007-sdk-reads-every-open.md) - the SDK reads every notification open itself, the cold-start tap included (Accepted)
- [decisions/008-no-external-id-in-logs.md](decisions/008-no-external-id-in-logs.md) - the SDK never logs the external ID or subscriber PII (Accepted)
