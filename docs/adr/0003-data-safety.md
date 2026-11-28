# 0003. Data safety

Status: Accepted

## Context

kiln puts destructive git operations a key or two away, and staging single
lines builds patches by hand, where a bug can corrupt the index or the
worktree. Work lost this way, such as uncommitted changes, often cannot be
brought back.

Asking before every operation that could lose something makes the questions
noise: a reword or an amend is what the key was pressed for. Asking only
when git cannot restore the work does not hold up either, since digging
through the reflog is not a way back most people take in the middle of
their work. What the user can predict is the key.

An undo is the usual answer to mistakes, but kiln could only undo the few
operations whose state it records itself. A partial undo is hard to predict,
and its records would be state about the repository that git does not know.

## Decision

1. **Keys that throw something away ask first**, and the questions can be
   turned off. An operation that throws away what others see, on a remote,
   always asks.
2. **Every other key runs as pressed**, and reports the way back git keeps,
   such as the previous HEAD after a rewrite.
3. **kiln has no undo.**
4. **Git is the source of truth.** kiln keeps no state of its own about the
   repository. Views are rebuilt from what git reports, and operations act on
   what git reports at that time.

Questions that choose how to do an operation are not confirmations, and
stay when the confirmations are turned off.

## Consequences

- Every operation that can lose something either asks or reports a way back.
- With the questions off, a discarded change cannot be brought back.
- A feature that needs kiln to remember repository state between git calls
  is redesigned or not built.
