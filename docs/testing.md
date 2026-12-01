# Testing

How kiln is tested. The requirements the tests protect are in
[requirements.md](requirements.md).

## Runner

Tests run with the small runner in `tests/run.lua`, inside headless Neovim:

```sh
mise run test            # all tests
mise run test -- status  # only the cases whose title contains "status"
```

A spec file `tests/*_spec.lua` returns a list of `{ title, function }` cases.
Helpers live in `tests/helpers.lua`.

## Layers

### 1. Unit tests

Pure functions that take git output as strings, such as parsing and patch
building. They cover odd inputs directly: renames, binary files, missing
final newlines, unusual file names.

### 2. Integration tests

Most behavior is tested against real repositories created in a temporary
directory. A test runs an action and then checks the state of git (index,
worktree, refs, stash), not only what the view shows.

kiln runs git without blocking, so a test calls `h.settle()` after the
action: it returns once no git process kiln started is running, no key waits
for a view to be drawn and no operation is queued, and the test then reads
the state of git directly.
Polling the state of git until it looks right instead is flaky: git writes
what it changes in several steps, and the poll can stop between them.

### 3. View snapshots

What a view draws, lines and highlights, is compared with golden files in
`tests/snapshots/`. Regenerated files are reviewed like code; a missing
snapshot fails in CI.

```sh
KILN_UPDATE_SNAPSHOTS=1 mise run test -- snapshot  # accept an intended change
```

### 4. Property-based tests of line operations

Operations on selected lines are where a bug loses data. They are tested
with random files, random changes and random selections, and the expected
result is computed independently of the patch code. A failing case prints
its seed:

```sh
KILN_PROPERTY_RUNS=200 mise run test -- property                  # more cases
KILN_SEED=5140 KILN_PROPERTY_RUNS=1 mise run test -- "seed 5140"  # replay one
```

### 5. Documentation

`tests/doc_spec.lua` checks the mechanical part of the help file, the README
and CI against the code: that the help builds and names everything the code
defines, with the same defaults and minimum versions. Whether the prose is
right is left to review.

## Mutation testing

`mise run mutate` changes one operator or call at a time in `lua/kiln` and
runs the cases that reach the changed line. A change no case notices points
at behavior the tests do not check; a case that notices nothing the others
miss can go. It writes `.tmp/mutation/report.md`. The whole of `lua/kiln`
takes hours, so name the files to look at:

```sh
mise run mutate -- kiln/patch.lua kiln/picks.lua
```

## Isolation from the user's git configuration

Tests run with an empty global and system git configuration. Separately,
`tests/hostile_spec.lua` runs with configuration that tries to change the
output kiln parses, and expects the same results (requirements: "Stable
parsing, respected behavior"). A setting found to leak is added to that file
and overridden: in `lua/kiln/git.lua` when the override applies to every
call, in the call otherwise.
Settings that change what a rebase does are tested with the rebases kiln
runs in `tests/history_spec.lua`.

## Continuous integration

`.github/workflows/ci.yml` runs the tests on Linux and macOS with the
supported Neovim versions, nightly and the latest git, once with the minimum
git, then the format and type checks.

## Manual checks

`mise run dev` opens a throwaway Neovim inside a generated sandbox repository.
Before a release, the changed views are tried there by hand.
