# State

## In progress

None.

## Completed

| Feature | Date | Doc |
| --- | --- | --- |
| Identity verification (0.6.0), released on pub.dev: tag `v0.6.0`, PR #19; backend live since 2026-12-03 | 2026-12-06 | [features/identity-verification.md](features/identity-verification.md) |
| Optimal delivery (0.5.0) | 2026-12-05 | [features/optimal-delivery.md](features/optimal-delivery.md) |
| Device recovery (0.4.0) | 2026-12-01 | [features/device-recovery.md](features/device-recovery.md) |

## Open questions for Erik

- **409 `device_token_exists`, all SDKs (not decided).** When `update-device` refuses a new token
  because another device in the project has it, this SDK logs a warning and keeps the old token
  (`DeviceService.registerDevice` saves the new token only after a successful call). The next
  launch sends the same request and gets the same 409, so the device can stay on a dead token.
  Should every SDK register the new token and use the returned device ID instead?

## Backlog

- Subscriber-scoped 404s (`subscriber_not_found` on `update-subscriber` and tag calls) do not clear the cached subscriber yet.
- Remove the deprecated workflow methods in the next major version.
- Optional: a config callback so the auth-provider auto-login can fetch the identity hash itself.
  The Firebase extension 0.3.0 `getIdentityHash` callable returns `{ externalId, identityHash }`.
- Tag calls by tag key (decision [004](decisions/004-tag-calls-accept-tag-key.md)). 0.6.0 sends
  `tagId` only.
- Check three device and subscriber state races: late register reply, failed logout, unretried
  first registration (issue #23). The React Native and Android beta PRs (not merged) fix the
  same races.
- Update PushFire-Lib (FlutterFlow) to `pushfire_sdk ^0.6.0` with an identity hash parameter
  (issue #21).
