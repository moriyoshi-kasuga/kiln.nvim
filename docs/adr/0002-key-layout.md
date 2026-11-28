# 0002. Key layout

Status: Accepted

## Context

Without menus ([0001](0001-views-are-buffers.md)), every command needs a key
of its own, and there are dozens of commands, more with each feature. Keys
chosen one by one end up arbitrary and have to be learned one by one. The
views cannot be edited, so most editing keys of Vim are free, but motions,
visual mode and text objects have to keep working.

## Decision

Keys are made to be guessed rather than learned: a user who knows what a
command does and where it belongs can find its key.

- **One prefix per area.** Commands are grouped by area under a one-key
  prefix, and the second key carries the same meaning in every group.
- **A key means the same in every view, and acts on what it names.** What
  it acts on comes from the line under the cursor or the selection, not
  from the view. A key that cannot act there says so instead of doing
  something else.
- **Case tells whether the cursor counts.** The uppercase key does what the
  lowercase one does without looking at the cursor, so that acting on HEAD
  or the current branch never needs the cursor moved first.
- **Vim keeps working.** A key takes only what Vim leaves without use in a
  read-only buffer.
- **What users already know is part of guessing.** A key that fugitive
  users know is kept when it agrees with the rules. When it does not, the
  rules win and the help points to the new key, so that the layout stays
  guessable as commands are added. A familiar key
  breaks a rule only where nearly every user would guess it first, such as
  the keys that move between sections and views, and the help names it.
- **What is pressed most is shortest.**

## Consequences

- A new command gets a key that follows these rules, or no default key.
- The default keys are part of the public interface.
- The help file, not this record, lists the keys and their exceptions.
