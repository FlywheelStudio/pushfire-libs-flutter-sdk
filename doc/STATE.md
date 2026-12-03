# State

## In progress

None.

## Completed

| Feature | Date | Doc |
| --- | --- | --- |
| Device recovery (0.4.0) | 2026-12-01 | [features/device-recovery.md](features/device-recovery.md) |
| Identity verification (unreleased), PR open, backend not deployed | 2026-12-03 | [features/identity-verification.md](features/identity-verification.md) |

## Backlog

- Subscriber-scoped 404s (`subscriber_not_found` on `update-subscriber` and tag calls) do not clear the cached subscriber yet.
- Remove the deprecated workflow methods in the next major version.
- Optional: a config callback so the auth-provider auto-login can fetch the identity hash itself.
