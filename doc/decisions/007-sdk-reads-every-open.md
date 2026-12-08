# 007 - The SDK reads every notification open itself

Status: Accepted (Erik, 2026-12-08). Replaces the Proposed version of this record ("The SDK reads
the initial message only on request"), which was never released. That version replaced the draft
"002 - The SDK does not read the initial message by default" in the `feature/push-analytics`
worktree, which was never committed.

## Context

A tap that starts the app from the terminated state arrives through
`FirebaseMessaging.instance.getInitialMessage()`. Firebase returns that message once and then
clears it. A tap while the app runs in the background arrives on
`FirebaseMessaging.onMessageOpenedApp`.

The Proposed version let the app decide when to read the initial message. An app that never
called `getInitialNotification()` then reported no cold-start opens, so its open count was too
low. Erik wants PushFire to count every open.

Issue #22 asks for a tap callback with the push link.

## Decision

- During `initialize()` the SDK reads `getInitialMessage()` once per launch, reports `opened`, and
  emits the tap on `onNotificationOpened`.
- When no listener exists yet, the SDK keeps that event for the first listener. An app that
  subscribes after `initialize()` still gets it. Later listeners get only later taps.
- The SDK listens to `onMessageOpenedApp` itself, reports `opened` for each tap, and emits it.
- `getInitialNotification()` returns the same `PushFireNotificationOpened` on every call and sends
  no second receipt. The receipt queue also drops a second `opened` for the same `pf_mid`.
- `handleNotificationOpened(message)` stays, for a tap the SDK cannot see (for example a local
  notification the app showed).

## Alternatives considered

- **Read the initial message only on request (the Proposed version).** Rejected by Erik: opens
  are lost in every app that does not call the getter.
- **A config flag to turn the automatic read off.** Not added. An app that needs the raw Firebase
  message uses `opened.data`, which carries the full FCM data.

## Consequences

- After `initialize()`, the app's own `FirebaseMessaging.instance.getInitialMessage()` returns
  null, because the SDK already read the message. An app that routed from that call must switch to
  `onNotificationOpened` or `getInitialNotification()`. The CHANGELOG names this under Changed.
- The cold-start tap reaches both `onNotificationOpened` (first listener) and
  `getInitialNotification()`. An app handles it in one of the two, or it opens the screen twice.
- A buffered event that no listener ever takes stays in memory until `dispose()`: one object.
