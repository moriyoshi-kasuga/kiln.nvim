-- Minimal config for trying kiln in a throwaway Neovim (`mise run dev`).
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
vim.opt.runtimepath:prepend(root)
-- Plugin managers build the help tags on install; here kiln is used in place.
vim.cmd.helptags(vim.fs.joinpath(root, "doc"))
vim.opt.swapfile = false
vim.opt.number = true
vim.opt.termguicolors = true

vim.cmd.runtime("plugin/kiln.lua")
require("kiln").setup({})

vim.keymap.set("n", "<Space>gs", "<Cmd>Kiln<CR>")
vim.keymap.set("n", "<Space>gl", "<Cmd>Kiln log<CR>")
