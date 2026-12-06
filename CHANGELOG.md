# Changelog

All notable changes to kiln are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - 2026-12-06

### Added

- The help says how to take one side of a whole conflicted file, as
  fugitive's `2X` and `3X` do: `:Kiln git checkout --ours -- %` or
  `--theirs`, then `s`.

### Changed

- **Breaking:** `gq` closes the windows of a view as `:quit` does, and quits
  Neovim in the last window. It no longer brings back the buffer the view
  replaced; `CTRL-^` and the jumplist go back to it.
- `]c`, `]m`, `]/`, `]]` and the keys that go the other way take a count,
  and in visual mode extend the selection.
- `=` over a selection toggles each item on its own, in every view.
- `dv` on a line of a diff opens the right side at that line.
- `i` on a file without hunks, such as a binary file, goes on to the next
  file or hunk, and on an untracked directory to its first file.
- `%` in a file kiln shows at a revision, such as a side of `dv`, names that
  file in `:Kiln log` and `:Kiln git`. In a view, `:Kiln log` refuses it, as
  `:Kiln git` does.
- `:Kiln log` refuses `--output`, which wrote the log to a file, and
  `--skip`, which made every page show the same commits.

### Fixed

- A rewrite that kiln refused, or that was given up by closing its message
  buffer, left the staged changes unstaged.
- `gq`, and closing a message buffer, failed with E444 in the last window
  while a floating window was open.
- A view opened with `:Kiln` over another view in a tab page of its own went
  to the next tab page when closed, not to the one it was opened from.
- A staged copy, listed when `diff.renames` is `copies`, did not name its
  source, and `x` refused to discard it.
- A file opened at a revision could show the file of the same name in
  another repository, or its old content after its branch had moved.

## [0.1.0] - 2026-11-29

The first release.

[0.2.0]: https://github.com/moriyoshi-kasuga/kiln.nvim/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/moriyoshi-kasuga/kiln.nvim/releases/tag/v0.1.0
