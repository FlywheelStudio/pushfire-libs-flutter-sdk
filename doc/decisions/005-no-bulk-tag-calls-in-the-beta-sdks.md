# 005 - Bulk tag calls stay out of the beta SDKs

Status: Accepted (Erik, 2026-12-06). Applies to the React Native and Android betas.

## Context

The API has no bulk tag endpoint. This SDK's `addTags`, `updateTags` and `removeTags` send one
request per tag. The React Native and Android SDKs started on 2026-12-06 as betas.

## Decision

The beta SDKs ship without bulk tag calls.

## Consequences

- This SDK keeps `addTags`, `updateTags` and `removeTags`. They shipped before this decision,
  and this decision does not remove them.
- Apps on the beta SDKs call the single tag methods in a loop.
- The React Native SDK lists bulk tag calls in its backlog.
