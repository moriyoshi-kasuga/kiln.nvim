# kiln.nvim

A Git UI for Neovim in the spirit of
[vim-fugitive](https://github.com/tpope/vim-fugitive). Its views are plain
buffers where the motions, visual mode and yanking of Vim work, and it is
configured from a single Lua table.

<img width="1000" height="600" alt="status" src="https://github.com/user-attachments/assets/f261af2c-6d06-4f01-9059-a5a682c2ece7" />

- **Buffers, not menus.** Commands run from keys, most of them grouped by
  area under one prefix, such as `c` for commits and `r` for history. `g?`
  lists the keys of a view.
- **Blame that goes back.** `:Kiln blame` shows the commit of each line
  beside the file, `-` blames the file as it was before the change of a
  line, and `<CR>` opens the diff of its commit. `ga` blames the file under
  the cursor in any view, at the commit it is shown at.
- **Fine-grained.** Stage, unstage and discard files, hunks or the lines of a
  visual selection.
- **History from the views.** Take files, hunks or lines out of an old commit,
  reword, drop and move commits, fold staged changes into a commit, all
  without editing a todo list.
- **Asks before discarding.** Keys that throw something away ask first, and
  the others report the way back, such as the previous HEAD of a rewrite.
- **Out of the way.** git runs in the background, and the views follow
  changes made outside kiln.

## Why kiln

kiln starts from fugitive: plain buffers, the motions of Vim, and a key to
stage a file, a hunk or a line. Its focus is the log and the branches: a log
view and a branch view act on commits and branches with a key each, the same
keys as in the status view, and history is edited from them without a todo
list. It lives in the editor, so when a rebase stops on a conflict, the file
is a buffer away.

It is written for those who like working in the buffers of fugitive and want
the log and history editing to work the same way. It does not cover all of
fugitive, and the two can be installed together.

## Tour

<details>
<summary>Edit history from the log: fold a <code>fixup!</code> commit into its commit with <code>rf</code>, and move a commit with <code>rj</code></summary>

<img width="1000" height="600" alt="log" src="https://github.com/user-attachments/assets/e6a65e2b-aeef-4760-ab2b-7f1f38c29479" />

</details>

<details>
<summary>Compare a branch with HEAD with <code>&gt;</code> in the branch view, and review what it added with <code>gd</code>, the way a pull request shows it</summary>

<img width="1000" height="600" alt="branch" src="https://github.com/user-attachments/assets/f5a38be9-4275-4db6-9622-b14a54a392c4" />

</details>

<details>
<summary>Blame a file with <code>:Kiln blame</code>, go back past the change of a line with <code>-</code>, and open the diff of its commit with <code>&lt;CR&gt;</code></summary>

<img width="1000" height="600" alt="blame" src="https://github.com/user-attachments/assets/583652e0-297f-433a-85f4-56548d289205" />

</details>

<details>
<summary>Resolve a conflict between ours and theirs with <code>dv</code>, take a side with <code>d2o</code> or <code>d3o</code>, and continue with <code>rr</code></summary>

<img width="1000" height="600" alt="conflict" src="https://github.com/user-attachments/assets/b99a94a1-1b11-4f0f-bbe6-68034e399ba7" />

</details>

## Requirements

- Neovim 0.12 or newer
- git 2.49 or newer
- Linux or macOS

Run `:checkhealth kiln` to verify them.

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ "moriyoshi-kasuga/kiln.nvim", lazy = false, version = "*", opts = {} }
```

kiln defines only its command and a few autocommands at startup, so it does
not need lazy-loading. Loaded on `:Kiln` instead, `setup()` would not run
before then, and `:checkhealth kiln` could not check the configuration.
`lazy = false` keeps it loaded at startup when lazy.nvim is set to lazy-load
by default. `version = "*"` installs the latest release; without it, the
latest commit of `main` is installed, with changes not yet in the
changelog.

With `vim.pack`:

```lua
vim.pack.add({
  { src = "https://github.com/moriyoshi-kasuga/kiln.nvim", version = vim.version.range("*") },
})
require("kiln").setup()
```

## Quick start

`:Kiln` opens the status view. Move to a file under Unstaged, press `s` to
stage it and `cc` to commit, write the message and `:wq`. `g?` lists every
key of the view you are in.

## Usage

```text
:Kiln                         " status view
:Kiln log [rev...] [-- path]  " log, e.g. :Kiln log -- %
:'<,'>Kiln log                " the commits that changed the selected lines
:Kiln branch                  " branch view
:Kiln diff main...HEAD        " what the current branch changed
:Kiln diffsplit [rev]         " the current file beside the index or rev
:Kiln blame [rev]             " the commit of each line of the current file
:Kiln git <args>              " any git command; log, show, diff in a buffer
```

The main keys:

| Key | Action |
|-----|--------|
| `s` `u` `x` | Stage, unstage, discard. On a commit, `u` and `x` take changes out of it |
| `>` `<` `=` | Show, hide, toggle the files of a commit or the diff of a file |
| `<CR>` | Open what is under the cursor |
| `<S-CR>` | Open the file as it is now, at the same line |
| `cc` `ca` `ce` `cw` | Commit, amend, amend keeping the message, reword HEAD |
| `cf` `cs` `ci` `cq` | Create a `fixup!` or `squash!` commit for a commit, or fold the staged changes into it now as a fixup or a squash |
| `cp` `cr` | Cherry-pick, revert the commits under the cursor or selected |
| `rw` `rd` `rf` `rq` `rj` `rk` `ri` | Reword, drop, fold its `fixup!` or `squash!` commits into it, move down, move up, rebase interactively |
| `rr` `rs` `ra` | Continue, skip, abort the operation in progress (rebase, merge, cherry-pick, revert, am) |
| `oo` `on` | Switch to a branch, create one |
| `oO` `oN` | The same, ignoring the cursor (branch from HEAD) |
| `pf` `pl` `pp` | Fetch, pull, push |
| `<C-c>` | Stop the git commands kiln runs |
| `Zz` `Za` `Zp` | Stash, apply, pop |
| `gs` `gl` `gb` `gd` | Status, log, branch and diff views |
| `gL` | Log of HEAD, whatever is under the cursor |
| `ga` | Open the file under the cursor with its blame beside it |
| `gi` | Ignore the untracked file under the cursor |
| `R` | Refresh the view, for changes it did not see |
| `.` | Start `:Kiln git` with the files or commits under the cursor |
| `g?` | Every key of the view |
| `gq` | Close the view (`q` is left to record macros; map it in Configuration) |

The commit message opens in a buffer: `:wq` commits, and `:q` (or `:q!`
once edited) aborts. The same goes for the messages of `rw` and `rq` and the
todo list of `ri`. When a rebase or a cherry-pick stops on a conflict, the
status view lists the files under Unmerged: `<CR>` opens one at the conflict,
`dv` shows it between ours and theirs, `s` marks it resolved once the markers
are gone, and `rr` continues.

Everything else is in `:help kiln`: every key, the configuration, custom
mappings and the Lua API.

## Configuration

```lua
require("kiln").setup({
  kind = "tab", -- where views open: tab, replace, split, vsplit, float, previous
  commit = { kind = "float" },
  mappings = {
    -- keys of every view; false removes a default mapping
    common = { ["gq"] = false, ["q"] = "close" },
    status = {
      ["S"] = { "stage", mode = "n" },
    },
  },
})
```

See `:help kiln-config` for the options and `:help kiln-mappings` for
mappings, actions and the `ctx` that custom mappings receive.

## Versioning

kiln follows semantic versioning. `:help kiln-compatibility` states the
public interface and what may change before 1.0, and the
[changelog](CHANGELOG.md) lists every change to it.

## Development

Tasks run with [mise](https://mise.jdx.dev). The pinned tools are declared
per task, so they never replace the `nvim` on your PATH.

```sh
mise run dev            # throwaway Neovim inside a generated sandbox repository
mise run dev /some/repo # same, inside another repository
mise run sandbox        # recreate the sandbox repository
mise run test
mise run fmt            # fmt:check and typecheck run in CI too
mise run demo           # record demo/*.tape as GIFs in .tmp/demo; needs vhs on PATH
```

What kiln is and the rules every change keeps are in
[docs/requirements.md](docs/requirements.md), the decisions behind them in
[docs/adr/](docs/adr/), and how kiln is tested in
[docs/testing.md](docs/testing.md).

## Works well with

- What kiln leaves out ([scope](docs/requirements.md#scope)):
  - [gitsigns.nvim](https://github.com/lewis6991/gitsigns.nvim): signs, inline blame and hunks in the buffers you edit.
  - [octo.nvim](https://github.com/pwntester/octo.nvim): GitHub issues and pull requests.
- A richer view of what kiln shows:
  - [codediff.nvim](https://github.com/esmuellert/codediff.nvim): diffs side by side, in the style of VS Code.

## License

[MIT](LICENSE)
