-- The oldest Neovim and git kiln supports (docs/adr/0006-support-policy.md).
-- plugin/kiln.lua reads this module at startup, before it knows that the
-- Neovim is new enough, so it uses nothing newer than require.
return {
  nvim = { 0, 12, 0 },
  git = { 2, 49, 0 },
}
