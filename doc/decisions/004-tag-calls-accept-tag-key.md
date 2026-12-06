# 004 - Tag calls accept a tag key

Status: Accepted (Erik, 2026-12-06). Applies to every PushFire SDK. Not built in this SDK yet.

## Context

The tag endpoints (`add-subscriber-tag`, `update-subscriber-tag`, `remove-subscriber-tag`)
accept exactly one of `tagId` and `tagKey` (backend decision 017, released in backend v1.31.0).
A tag key is a readable name that is unique per project, so an app does not need to look up the
tag's UUID first.

## Decision

Every SDK accepts a `tagKey` in its tag calls.

## Status in this SDK

Version 0.6.0 does not do this yet. `addTag(tagId, value)`, `updateTag(tagId, value)`,
`removeTag(tagId)` and the batch methods take a tag id, and `TagService` sends only `tagId`.
Adding tag-key calls is in the backlog in [STATE.md](../STATE.md). The method names are open. The
Android beta uses `addTagByKey`, `updateTagByKey` and `removeTagByKey`.

## Consequences

- Apps on 0.6.0 must pass the tag id.
- When the tag-key calls ship, they are additive: the tag-id calls stay.
