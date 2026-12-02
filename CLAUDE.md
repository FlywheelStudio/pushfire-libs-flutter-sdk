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
- `lib/src/services/` - device, subscriber, tag and workflow services
- `lib/src/models/`, `lib/src/exceptions/`, `lib/src/utils/` - models, exceptions, logger
- `test/` - unit tests (fakes and `MockClient`, no network)
- `example/` - sample app

## Conventions

- Base branch `main`. Bump `pubspec.yaml` and add a `CHANGELOG.md` entry per release.
- Docs: `doc/INDEX.md` (pub requires the singular `doc/`). No environment variables: the app passes the API key in `PushFireConfig`.
