# State

## In progress

| Feature | Step | Blockers | Doc |
| --- | --- | --- | --- |
| Release 0.7.0: session races (#23), 409 option A, tag keys (#25), push receipts, tap callback with the push link (#22) | PR #26 to `main` open; code, tests and docs done | Erik merges and pushes tag `v0.7.0`. Then the public changelog entry and docs guides (CLAUDE.md checklist). Push receipts count only when `feature.push_analytics` is on for a project | [features/session-races.md](features/session-races.md), [features/token-conflict-recovery.md](features/token-conflict-recovery.md), [features/tag-keys.md](features/tag-keys.md), [features/push-analytics.md](features/push-analytics.md) |

## Completed

| Feature | Date | Doc |
| --- | --- | --- |
| Identity verification (0.6.0), released on pub.dev: tag `v0.6.0`, PR #19; backend live since 2026-12-03 | 2026-12-06 | [features/identity-verification.md](features/identity-verification.md) |
| Optimal delivery (0.5.0) | 2026-12-05 | [features/optimal-delivery.md](features/optimal-delivery.md) |
| Device recovery (0.4.0) | 2026-12-01 | [features/device-recovery.md](features/device-recovery.md) |

## Open questions for Erik

- Decision [007](decisions/007-initial-message-read-on-request.md) (the SDK reads the initial
  message only on request) is Proposed.

## Backlog

- Subscriber-scoped 404s (`subscriber_not_found` on `update-subscriber` and tag calls) do not clear the cached subscriber yet.
- Remove the deprecated workflow methods in the next major version.
- Optional: a config callback so the auth-provider auto-login can fetch the identity hash itself.
  The Firebase extension 0.3.0 `getIdentityHash` callable returns `{ externalId, identityHash }`.
- Update PushFire-Lib (FlutterFlow) to `pushfire_sdk ^0.7.0` with an identity hash parameter
  (issue #21).
- iOS delivery receipts for a closed app need a Notification Service Extension. Document the
  Flutter setup once the PushFire Swift extension helper is released.
- Backend: `private_login_subscriber_with_anonymous_replacement` deletes or renames any other
  subscriber linked to the device, not only an anonymous one (found for decision 006). Report to
  the backend repo.
- Backend: with identity verification on, a client key cannot detach a device from an identified
  subscriber it does not own, so the 409 recovery keeps the old token in that case.
- The `flutter-push-analytics` worktree holds the uncommitted draft that 0.7.0 ported. Delete it
  after the release (ask Erik first: untracked files).
