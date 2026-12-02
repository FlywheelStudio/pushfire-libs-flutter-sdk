# 001 - No automatic re-login after the server detaches the device

Status: Accepted (2026-12-01; Erik may revise)

## Context

`register-device` returns the id of the subscriber that the device belongs to. After a
server-side subscriber erase (backend PR #212, decision 018), a dead-token purge (#205, decision
023) or `delete-device`,
that id can differ from the cached subscriber. The SDK still holds the old name, email and phone.

## Decision

The SDK clears the cached subscriber and emits `onSubscriberLoggedOut`. It does not call
`login-subscriber` again with the cached data. `logoutSubscriber()` treats
`subscriber_device_not_found` as "already logged out" and does not throw.

## Alternatives

- Log in again with the cached external id and profile. Rejected: after an erase, that recreates
  the person's data that the customer deleted on purpose.
- Keep the cached subscriber. Rejected: later subscriber calls fail with `subscriber_not_found`.

## Consequences

An app that wants the session back calls `loginSubscriber()` again. With an auth provider, the
next auth event logs in again, because the cached subscriber no longer matches.
