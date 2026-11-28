# kiln.nvim

A Git UI for Neovim in the spirit of fugitive. Read
[docs/requirements.md](docs/requirements.md) before changing behavior, and the
record in [docs/adr/](docs/adr/) that covers the area before changing a
design decision.

## Done

A change is done when `mise run test`, `mise run fmt:check` and
`mise run typecheck` pass. Behavior is tested against a real repository and
checks the state of git, not only the view ([docs/testing.md](docs/testing.md)).
Snapshot updates are reviewed line by line before they are committed.

## Designing a change

- **fugitive first.** For anything a user sees or presses, look up what
  fugitive does and follow it unless there is a stated reason to differ.
- **Vim keeps working.** Keys follow [0002](docs/adr/0002-key-layout.md), and
  the same key does the same thing in every view.
- **Small kiln.** Where git refuses an operation with its own error or offers
  its own way back (`git rebase --abort`, the reflog), leave it to git. Add a
  check only where the commands kiln combines would lose work silently, or
  where git's message would mislead
  ([0009](docs/adr/0009-checks-left-to-git.md)).
- **No special cases in the configuration.** An option that needs rules of
  its own for one buffer or view is dropped, and the user is pointed to Vim
  (`:q`, a `FileType` autocommand) instead.

## Docs

Each fact has one home:

- `doc/kiln.txt` holds every key, option, default, version and behavior a
  user relies on. Prefer stating the rule over listing keys that follow it.
- The README holds the overview, installation and main keys.
- ADRs hold the decision and why, never lists of keys, options or versions.
  A changed decision gets a new record that supersedes the old one.
- `CHANGELOG.md` is written at release time: every user-visible change
  since the previous tag, gathered from `git log`. Commits do not touch it
  between releases, so a breaking change says so in its commit body.

`tests/doc_spec.lua` checks the mechanical part; whether the prose is
still true is checked by reading it.

## Writing

- Commit subjects are one imperative sentence without a prefix ("Open the log
  of HEAD with gL"). The body, when needed, says why.
- One commit per topic.
- Tracked files use ASCII punctuation in prose: no em dashes, ellipses or
  arrows.
