# 0008. Following rewritten commits

Status: Accepted

## Context

The views key what is expanded by commit hash, so a rewrite closed every
commit it replaced: taking hunks out of an older commit one by one meant
expanding it again after each. Keeping them open needs to know which new
commit replaced which old one.

The position of a commit in the log, or its subject, would give a wrong
answer when commits are moved, folded or dropped. The reflog records the new
commits of a rebase but not the ones they replaced. git itself knows the
pairs: it hands them to the `post-rewrite` hook, and writes them to a file in
the rebase directory, which it removes when the rebase ends. Installing a
hook would replace the user's own, and notes that git copies on a rewrite
need a ref that is left behind when Neovim exits during the rebase.

## Decision

1. **The pairs come from git, never from the view.** The rebases kiln runs
   without showing a todo list end with an `exec` line that copies git's list
   to a temporary file of the Neovim that started them. An amend of HEAD
   pairs HEAD before and after it.
2. **It is best effort.** The `exec` line cannot fail the rebase. A list that
   is missing, or that does not read as pairs of hashes, changes nothing:
   the commits show closed, as before. Nothing is reported.
3. **The list is read once,** when the views refresh after a git command or a
   change in the git directory, so a rebase continued after a stop is
   followed as well.

## Consequences

- The file in the rebase directory is not a documented interface. If git
  stops writing it, or writes it differently, the commits show closed again
  and nothing else breaks.
- The `exec` line shows in the todo list and in the step count while a rebase
  stopped by one of these keys is in progress.
- Rebases whose todo list the user edits (`ri` and the like) are not
  followed, so that the list holds only what the user wrote.
