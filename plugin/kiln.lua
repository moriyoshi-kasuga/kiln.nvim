if vim.g.loaded_kiln then
  return
end
vim.g.loaded_kiln = true

-- Refuse to start on a Neovim older than kiln supports, as for git
-- (docs/adr/0006-support-policy.md). Its APIs may be missing there.
local min_nvim = require("kiln.support").nvim
if vim.fn.has(("nvim-%d.%d.%d"):format(min_nvim[1], min_nvim[2], min_nvim[3])) == 0 then
  vim.notify(
    ("kiln: Neovim %d.%d or newer is required"):format(min_nvim[1], min_nvim[2]),
    vim.log.levels.ERROR
  )
  return
end

vim.api.nvim_create_user_command("Kiln", function(cmd)
  local lines = cmd.range > 0 and { cmd.line1, cmd.line2 } or nil
  require("kiln.command").run(cmd.fargs, cmd.args, lines)
end, {
  nargs = "*",
  range = true,
  desc = "kiln: open a view or run git",
  complete = function(arglead, cmdline)
    return require("kiln.command").complete(arglead, cmdline)
  end,
})

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("kiln.highlights", { clear = true }),
  callback = function()
    require("kiln.ui").setup_highlights()
  end,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("kiln.quit", { clear = true }),
  callback = function()
    -- Nothing runs unless kiln has run git.
    if package.loaded["kiln.gitcmd"] then
      require("kiln.gitcmd").wait_before_quitting()
    end
  end,
})

-- A session saves the windows of kiln's buffers but not what they show, and
-- loading it leaves empty buffers with their names. Drop them, with the
-- windows and tab pages they would leave empty.
vim.api.nvim_create_autocmd("SessionLoadPost", {
  group = vim.api.nvim_create_augroup("kiln.session", { clear = true }),
  callback = vim.schedule_wrap(function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if
        vim.api.nvim_buf_is_valid(buf)
        and vim.bo[buf].buftype == ""
        and vim.startswith(vim.api.nvim_buf_get_name(buf), "kiln://")
      then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  end),
})
