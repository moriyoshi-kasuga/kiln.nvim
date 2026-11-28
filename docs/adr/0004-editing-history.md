# 0004. Editing history from the views

Status: Accepted

## Context

Taking changes out of an older commit, or dropping, rewording or moving a
commit, are everyday operations. In an interactive rebase each takes several
steps: starting it, editing the todo list and, to take changes out, editing
the commit. kiln can run these steps from a single key. A rebase run this way
can still stop on a conflict, and the user then continues a rebase whose
todo list they did not write.

A rebase also follows the user's git configuration. Some settings, meant for
the rebases the user starts, also apply to the ones kiln starts, such as
squashing fixup commits that were not asked for.

## Decision

1. **History is edited with the keys that edit the worktree.** The keys that
   unstage and discard take files, hunks or lines out of a commit, picked the
   same way. Simple rewrites run without showing a todo list.
2. **An operation that cannot finish cleanly is refused before it starts**
   where kiln can tell. Where git stops on a conflict anyway, the user
   continues or aborts it as with any rebase.
3. **A rebase kiln starts does only what its key asks for.** Configuration
   that would make it do more is overridden.
4. **Every rewrite reports the previous HEAD** ([0003](0003-data-safety.md)).

## Consequences

- Some operations that a rebase could finish with a conflict are refused;
  the interactive rebase and plain git still do them.
- Picking lines in a commit works as picking them for staging does, so the
  two cannot behave differently.
