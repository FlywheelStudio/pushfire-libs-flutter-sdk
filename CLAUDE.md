# CLAUDE.md

PushFire Flutter SDK (`pushfire_sdk` on pub.dev). It registers the device's FCM token with the
PushFire API (Supabase edge functions at `https://api.pushfire.app/functions/v1/`) and manages the
subscriber session and tags. No backend of its own.

## Commands

- Install: `flutter pub get`
- Analyze (CI): `flutter analyze --no-fatal-infos --no-fatal-warnings lib/`
- Format (CI): `dart format --set-exit-if-changed .`
- Test: `flutter test`
- Publish check: `dart pub publish --dry-run`. Never publish or push a tag: a `v*` tag runs
  `release.yml`, which publishes to pub.dev.

## Map

- `lib/pushfire_sdk.dart` - public facade
- `lib/src/pushfire_sdk_impl.dart` - singleton, init, listeners (FCM refresh, app resume, auth)
- `lib/src/api/` - HTTP client and API error parsing
- `lib/src/services/` - device, subscriber, tag, workflow, push analytics (`message_analytics_service.dart`) and notification tap (`notification_events_service.dart`) services
- `lib/src/models/`, `lib/src/exceptions/`, `lib/src/utils/` - models, exceptions, logger
- `test/` - unit tests (fakes and `MockClient`, no network); `test/support/test_server.dart` is the shared fake API
- `example/` - sample app

## Conventions

- Base branch `main`. Bump `pubspec.yaml` and add a `CHANGELOG.md` entry per release.
- Docs: `doc/INDEX.md` (pub requires the singular `doc/`). No environment variables: the app passes the API key in `PushFireConfig`.

## Changelog (every production release)

Every production release gets a public changelog entry at https://www.pushfire.app/changelog, in
the same session. A production release is a new version published to pub.dev (`pushfire_sdk`).

1. Verify the change is live for users: deployed, and its feature flag (if any) on in production.
   Flagged-off work gets no entry until the flag is on.
2. Write the entry as a Sanity draft. Follow `pushfire-cms` `content/changelog/README.md`
   ([GitHub](https://github.com/FlywheelStudio/pushfire-cms/blob/main/content/changelog/README.md)).
   Write in human terms: what changed, who it helps, how to use it. No commit hashes or internal
   names. Only SDK entries show a version number.
3. Update every public docs guide the change affects (Sanity drafts). When the API changes, also
   update `pushfire-website` `src/app/openapi.json` and `src/lib/llms-txt.ts`.
4. Major release (new surface or integration, breaking change, pricing change): draft a launch blog
   post with setup steps, examples and an FAQ. Link the post and the entry both ways.
5. Tell Erik which drafts are ready. Erik publishes; Claude never publishes.

Release-please PRs keep their generated text. Do not put this checklist in the release PR.
