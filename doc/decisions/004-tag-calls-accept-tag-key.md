# 004 - Tag calls accept a tag key

Status: Accepted (Erik, 2026-12-06). Applies to every PushFire SDK. Built in this SDK in 0.7.0.

## Context

The tag endpoints (`add-subscriber-tag`, `update-subscriber-tag`, `remove-subscriber-tag`)
accept exactly one of `tagId` and `tagKey` (backend decision 017, released in backend v1.31.0).
A tag key is a readable name that is unique per project, so an app does not need to look up the
tag's UUID first.

## Decision

Every SDK accepts a `tagKey` in its tag calls.

## Status in this SDK

Version 0.7.0 adds `addTagByKey(tagKey, value)`, `updateTagByKey(tagKey, value)` and
`removeTagByKey(tagKey)`, the names the Android beta uses. `TagService` sends `tagKey` and no
`tagId`. The SDK refuses an empty key or one longer than 64 characters before any request. The
API does not return the tag ID, so a `SubscriberTag` from a call by key has `tagKey` set and an
empty `tagId`. See [features/tag-keys.md](../features/tag-keys.md).

## Consequences

- Apps on 0.6.0 and earlier must pass the tag id.
- The tag-key calls are additive: the tag-id calls stay.
- The bulk methods (`addTags`, `updateTags`, `removeTags`) take tag IDs only.
