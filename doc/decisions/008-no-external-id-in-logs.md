# 008 - The SDK never logs the external ID

Status: Accepted (2026-12-15, owner decision)

## Context

Up to 0.7.0, with `enableLogging` on, some SDK log lines named the external ID on purpose, so
support could trace a request: `Starting subscriber login: <externalId>` and, with an auth
provider, the Firebase or Supabase user ID. The external ID is the app's own user ID and is often
an email. Device logs reach crash collectors and other tooling.

## Decision

The SDK never logs the external ID, the email, name, phone, metadata, tag values, the identity hash
or the full FCM token (a masked token keeps its first and last 10 characters), in a message or in a
logged error. Errors that could quote such a value are logged without it: the workflow target
check does not name the bad value, and a corrupt stored subscriber logs only the error type. A log line that needs to name the subscriber
uses the PushFire subscriber ID, which the SDK owns. API request and response lines carry field
names only, and `PushFireLogger.redact` masks `externalId` and `external_id`.

`test/services/log_secrets_test.dart` runs a full session (login, update, tags, logout, the saved
logout retry, 401, 404 recovery, 409 token conflict and server errors) and fails if any log line
contains the external ID. `test/auth_auto_login_logging_test.dart` covers the Firebase and Supabase
auto-login path through `handleAuthSignedIn`, which both listeners call.

## Alternatives

- Keep the external ID in a few lines for support. Rejected: it is PII in many apps, and the
  subscriber ID traces the same request in the PushFire dashboard.

## Consequences

Support traces a device by its PushFire subscriber ID or device ID, not by the app's user ID.
