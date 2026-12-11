# 0005. Non-goals

Status: Superseded by [requirements.md](../requirements.md#scope)

## Context

A Git UI can grow without limit, and every feature has to be maintained and
kept consistent with the rest. Staying plain only works if the scope is
limited on purpose, and several areas are already served well by other
tools.

## Decision

kiln does not provide:

- **Anything inside the buffers the user edits**, such as signs or inline
  blame, which plugins such as gitsigns.nvim provide.
- **Worktrees and submodules** beyond working inside them.
- **Forge features.** kiln does not talk to a forge. Creating, reviewing
  and checking pull requests is left to other tools, such as octo.nvim or a
  mapping that calls `gh`.

## Consequences

- Requests in these areas are discussed against this record. Revisiting a
  non-goal takes a new record that supersedes this one.
