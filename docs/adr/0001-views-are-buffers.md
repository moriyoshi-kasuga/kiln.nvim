# 0001. Views are buffers

Status: Accepted

## Context

Git UIs for Neovim take two approaches. fugitive shows plain buffers and runs
commands from keys. neogit, in the manner of magit, opens a menu from a key
and picks a command with a second key. Menus show the commands there are;
plain buffers leave Vim the only mode to know and lead from a key straight
to its command. kiln is for users who want to stay in Vim's buffers.

## Decision

Everything that shows content is a buffer in which Vim works as usual, and
every command runs from a key directly. There are no menus.

- Discoverability comes from a regular key layout
  ([0002](0002-key-layout.md)) and a help buffer listing the keys.
- Picking or entering a value uses the pickers and prompts of Neovim, so
  that the user's choice of picker applies, and questions use Vim's confirm
  dialog.
- Text that git wants edited, such as a commit message, opens in a buffer.
  Writing it hands it to git; closing it without writing aborts.
- The views of the repository share their keys and switch into one another.
  Buffers that only serve them, such as text git wants edited or a record
  of what git printed, are not views: the keys of the views do not act
  there.
- kiln draws in its own buffers only, never in the buffers the user edits.

## Consequences

- A command with several options becomes several actions, each with its own
  key, or is left to running git through kiln.
- Features that live in the edited buffer are out of scope
  ([requirements.md](../requirements.md#scope)).
