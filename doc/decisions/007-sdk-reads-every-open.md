# 007 - The SDK reads the initial message only on request

Status: Proposed (2026-12-08; Erik decides). Replaces the draft "002 - The SDK does not read the
initial message by default" in the `feature/push-analytics` worktree, which was never committed.

## Context

A tap that starts the app from the terminated state arrives through
`FirebaseMessaging.instance.getInitialMessage()`. Firebase returns that message once and then
clears it. Many apps read it for navigation. If the SDK read it during `initialize()`, the app's
own call would return null and the app would stop opening the right screen.

Issue #22 asks for an initial-message getter with the push link.

## Decision

The SDK never reads the initial message by itself.
`PushFireSDK.instance.getInitialNotification()` reads it on the first call, reports `opened`, and
returns the same `PushFireNotificationOpened` on every later call. An app that keeps calling the
Firebase method passes the message to `PushFireSDK.instance.handleNotificationOpened` so the open
is counted.

## Alternatives considered

- **Read it during `initialize()` and offer the getter.** Rejected: an upgrade would break
  cold-start navigation in every app that calls the Firebase method after `initialize()`, with no
  error.
- **A config flag (`trackInitialMessage`) that lets the SDK read it.** Dropped: the getter gives
  the same result with no flag.

## Consequences

An app that calls neither method does not report the opens that start the app, so its open count
is too low. The README and `llms.txt` name the step.
