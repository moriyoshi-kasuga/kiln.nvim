# 0007. No dependencies

Status: Accepted

## Context

kiln runs git asynchronously, but what it does with the result is not: it
starts git, waits for it to finish, and then parses and draws at once. That
needs only a way to wait for a process inside a coroutine, a small layer on
top of `vim.system` and coroutines that is easy to maintain. The tests need
as little: running cases in headless Neovim and comparing the results. A
dependency would be one more thing for users to install and for kiln to
stay compatible with.

## Decision

- At runtime kiln depends on Neovim and git only. Optional features of
  Neovim, such as treesitter parsers, are used when present.
- Development needs no plugins or test frameworks either. Tests run on a
  small runner of their own.

## Consequences

- kiln maintains its own async layer and test helpers.
- A dependency is added only when writing it ourselves would be clearly
  worse, and that takes a new record.
