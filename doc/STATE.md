# State

## In progress

None.

## Completed

| Feature | Date | Doc |
| --- | --- | --- |
| Identity verification (0.6.0), PR #19 open | 2026-12-06 | [features/identity-verification.md](features/identity-verification.md) |
| Optimal delivery (0.5.0) | 2026-12-05 | [features/optimal-delivery.md](features/optimal-delivery.md) |
| Device recovery (0.4.0) | 2026-12-01 | [features/device-recovery.md](features/device-recovery.md) |

## Backlog

- Subscriber-scoped 404s (`subscriber_not_found` on `update-subscriber` and tag calls) do not clear the cached subscriber yet.
- Remove the deprecated workflow methods in the next major version.
- Optional: a config callback so the auth-provider auto-login can fetch the identity hash itself.
