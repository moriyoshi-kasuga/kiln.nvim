# Requirements

What kiln is, what it covers, and the rules every change keeps. The reasons
behind them are in [adr/](adr/); the details (keys, options, versions) are in
the help file, [doc/kiln.txt](../doc/kiln.txt).

## Purpose

kiln is a Git UI for Neovim in the spirit of fugitive. Its views are plain
buffers where Vim works as usual. Besides the status view, it has a log
view and a branch view that act on commits and branches, and history is
edited from the same views.

Its first user is its maintainer, who uses it for daily development. It is
published for people who work the same way.

## Principles

These hold for every feature.

1. **Views are buffers**, and every command runs from a key
   ([0001](adr/0001-views-are-buffers.md), [0002](adr/0002-key-layout.md)).
2. **Keys that throw something away ask; the others report a way back.**
   kiln has no undo ([0003](adr/0003-data-safety.md)).
3. **Git is the source of truth.** kiln keeps no state of its own about the
   repository ([0003](adr/0003-data-safety.md)).
4. **The editor stays responsive while git runs.** Git runs asynchronously.
   The few synchronous calls, where Neovim needs an answer at once, give up
   after a short timeout.
5. **Stable parsing, respected behavior.** Configuration that changes the
   shape of the output kiln parses is overridden. Configuration that changes
   what git does is respected, except in the rebases kiln starts, which do
   what their key asks for ([0004](adr/0004-editing-history.md)).
6. **Git runs away from the terminal.** Nothing git starts can ask on the
   screen of Neovim, such as ssh for a passphrase; it fails at once
   instead. Commands kiln runs for its keys are not timed out, since hooks
   and large fetches may take long, and the user can stop them. Variables
   that tie git to one repository, such as `GIT_DIR`, are not passed on,
   and git's messages are in English wherever kiln reads them.
7. **Leave to git what git handles.** kiln checks before git only where
   the commands it combines would lose work without a word, or where git's
   message would mislead ([0009](adr/0009-checks-left-to-git.md)).
8. **Built with large repositories in mind.** The views do their work when they
   are shown, and cut long output rather than drawing it in full. What a
   git command the user ran prints is shown whole.

## Scope

- Views of the status, the log, the branches, the difference between two
  revisions and the blame of a file.
- The sides of a conflicted file in Vim's diff mode.
- A record of the git commands kiln ran, with what they printed.
- Staging, unstaging and discarding files, hunks and lines.
- Making commits and editing history, down to taking lines out of a commit
  ([0004](adr/0004-editing-history.md)).
- Branches, remotes and stashes.
- Continuing, skipping or aborting an operation in progress.
- Running any git command, with kiln as its editor, and reading what it
  prints in a buffer.

May be added later: tags in the branch view, and the reflog in the log
view.

Left out unless users ask: a section of recent commits in the status view.

Out of scope, as other tools serve it well:

- Signs, inline blame and other features that stay in the buffers the user
  edits, which plugins such as gitsigns.nvim provide. kiln may map keys in
  such a buffer while a window of kiln shows it.
- Worktrees and submodules beyond working inside them.
- Forge features. kiln does not talk to a forge. Creating, reviewing and
  checking pull requests is left to other tools, such as octo.nvim or a
  mapping that calls `gh`.

## Compatibility

kiln follows semantic versioning. The public interface, and what may change
before 1.0, is stated in `:help kiln-compatibility` and nowhere else.

## Distribution

kiln is distributed from GitHub with semver tags. `CHANGELOG.md` follows
Keep a Changelog. Releases are tagged by hand.

## Testing

See [testing.md](testing.md).
