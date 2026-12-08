# Tag calls by tag key (issue #25)

Version 0.7.0. Implements decision [004](../decisions/004-tag-calls-accept-tag-key.md).

## What it does

`addTagByKey(tagKey, value)`, `updateTagByKey(tagKey, value)` and `removeTagByKey(tagKey)` name
the tag by its readable key instead of its UUID.

## How it works

- `TagService._send` builds one body for the three endpoints with exactly one of `tagId` and
  `tagKey` (the API refuses both or neither, backend `subscriberTagRefSchema`). The identity hash
  goes in the header, as for the tag-ID calls.
- A key must have 1 to 64 characters (`TagService.maxTagKeyLength`). The SDK throws
  `ArgumentError` before any request.
- `SubscriberTag.tagKey` (nullable) is new. The API returns no tag ID, so a call by key returns an
  empty `tagId`. `fromJson` without `tagKey` still requires `tagId`, as before.
- The tag-ID methods and the bulk methods do not change. Bulk calls take tag IDs only (decision
  005 keeps them in this SDK).

## Testing

`test/services/tag_key_test.dart`: body, method and endpoint for each call; identity hash header;
tag-ID calls unchanged; key length checks; bulk calls; `SubscriberTag` JSON round trip.
