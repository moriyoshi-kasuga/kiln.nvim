# 0009. Checks left to git

Status: Accepted

## Context

Before running git, kiln can check for what git would refuse, and after
git stops, it can put things back the way they were. Each such check
looks safe on its own, but together they make a second model of git that
kiln has to keep in step with it: the checks can drift from what the
installed git does, the repairs act on state git has already reported,
and every path is code to test. git refuses most of these cases with a
message of its own, and keeps its own way back, such as
`git rebase --abort` or the reflog.

Leaving everything to git does not hold either. kiln builds operations out
of several git commands, such as a fixup commit followed by a rebase, and
git judges each command alone. It cannot see that the commands together
lose work, and its message names the command kiln ran, not the key the
user pressed.

## Decision

kiln checks before git, or refuses an operation itself, in two cases only:

1. **Where the git commands kiln combines would lose work without a
   word**, such as a discard that writes over a file git does not track.
2. **Where git's message would mislead in the context of the key**, such
   as blaming a rebase the user never started for an operation already in
   progress.

Everything else is left to git:

- What git refuses with a message of its own is not checked first. Its
  message is shown.
- What git leaves behind when it stops or fails is left as git leaves it,
  and kiln reports the way back git keeps, where there is one
  ([0003](0003-data-safety.md)). kiln does not repair it.
- A git command run as its key says behaves as git documents it, even
  where git throws something away, such as uncommitted changes under a
  hard reset. The question before the key covers what git does, not more.

## Consequences

- Some messages a user sees are git's, worded for the command rather than
  the key.
- A check needs one of the two rules as its reason. That a case can
  happen is not reason enough.
- Where a case is left to git, kiln follows changes in what git refuses
  without a change of its own.
