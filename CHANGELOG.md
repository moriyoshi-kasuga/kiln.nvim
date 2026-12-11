# Changelog

All notable changes to kiln are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.0] - 2026-12-12

### Added

- `:Kiln blame` shows the commit of each line in a window beside the file,
  as fugitive's `:Git blame` does. The two windows scroll together, and each
  commit has a color of its own. `-` blames the file as it was before the
  change of the line under the cursor, `<CR>` opens the diff of its commit,
  and the keys on commits act on the commit of the line. `kiln.open()`
  takes `"blame"`, `mappings.blame` sets its keys, and its filetype is
  `kilnblame`. It refuses the options of `git blame` that change what it
  prints, such as `-L` or `--reverse`, and a minor version may refuse more
  of them.
- `ga` in a view opens the file under the cursor with its blame beside it:
  the file of a commit at that commit, the file of the diff view on its
  right side, the file of the status in the worktree. It takes the `ga` of
  Vim in the views; the blame view leaves it to Vim.
- `dv` on an unmerged file, which it refused, and `:Kiln diffsplit` in it
  show the file in the worktree between ours and theirs in a new tab page,
  as fugitive's `:Gvdiffsplit!` does. Their winbars name the commit of each
  side. In the file, `d2o` and `d3o` take ours or theirs, the whole conflict inside the
  markers, and `]x` and `[x` move between the conflicts. The option
  `conflict.mappings` sets these keys.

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

[0.3.0]: https://github.com/moriyoshi-kasuga/kiln.nvim/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/moriyoshi-kasuga/kiln.nvim/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/moriyoshi-kasuga/kiln.nvim/releases/tag/v0.1.0
