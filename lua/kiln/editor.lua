-- Lets git use this Neovim as its editor.
--
-- git runs bin/kiln-editor.lua as GIT_EDITOR. The helper connects back over
-- RPC, reports the file git wants edited (helper_attach) and then polls for an
-- exit code (helper_poll). Each git process gets a session with a handler that
-- decides what to do with the file.
local M = {}

local HELPER = vim.fs.joinpath(
  vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))),
  "bin",
  "kiln-editor.lua"
)

---Quote `s` for sh, which runs GIT_EDITOR. vim.fn.shellescape() quotes for
---'shell' instead, and fish's quoting doubles backslashes that sh keeps.
---@param s string
---@return string
local function sh_quote(s)
  return "'" .. (s:gsub("'", [['\'']])) .. "'"
end

---@class kiln.EditorSession
---@field attach fun(path: string): boolean called when git asks to edit `path`
---@field exit_code? integer waiting to be picked up by the helper
---@field closed? boolean a buffer of the session was closed without writing

---@type table<string, kiln.EditorSession>
local sessions = {}
local counter = 0

---Sessions with a buffer open, waiting for the user to write or close it,
---with what aborts the edit.
---@type table<string, fun()>
M.waiting = {}

---@param attach fun(path: string): boolean
---@return string id
function M.register(attach)
  counter = counter + 1
  local id = ("%d-%d"):format(vim.fn.getpid(), counter)
  sessions[id] = { attach = attach }
  return id
end

---@param id string
function M.unregister(id)
  sessions[id] = nil
end

---Tell the waiting helper to exit with `code` (0 accepts the file, other values abort).
---@param id string
---@param code integer
function M.respond(id, code)
  local s = sessions[id]
  if s then
    s.exit_code = code
  end
end

---Whether a buffer of session `id` was closed without writing, which made
---git give up.
---@param id string
---@return boolean
function M.closed(id)
  local s = sessions[id]
  return s ~= nil and s.closed == true
end

---Environment that makes git (and git rebase) edit files through session `id`.
---@param id string
---@return table<string, string>
function M.env(id)
  local server = vim.v.servername
  if server == "" then
    server = vim.fn.serverstart()
  end
  local editor = table.concat({
    sh_quote(vim.v.progpath),
    "--headless",
    "--clean",
    "-l",
    sh_quote(HELPER),
  }, " ")
  -- sequence.editor would take the rebase todo list away from kiln.
  return {
    GIT_EDITOR = editor,
    GIT_SEQUENCE_EDITOR = editor,
    KILN_SERVER = server,
    KILN_SESSION = id,
  }
end

---Called by the helper (over RPC) with the file git wants edited.
---@param id string
---@param path string
---@return boolean
function M.helper_attach(id, path)
  local s = sessions[id]
  if not s then
    return false
  end
  return s.attach(path)
end

---Called by the helper repeatedly until it gets an exit code.
---@param id string
---@return integer?
function M.helper_poll(id)
  local s = sessions[id]
  if not s then
    return 1
  end
  local code = s.exit_code
  s.exit_code = nil
  return code
end

---Edit `path` in a buffer for session `id`: `:w` saves and hands the file
---back to git, closing the buffer without writing aborts. As in any buffer,
---closing it with unwritten changes takes a `!`. Errors (from an
---autocommand of the user, for example) are raised after the buffer is gone.
---@param id string
---@param path string
---@param kind kiln.Kind
---@return integer buf
function M.edit(id, path, kind)
  local buf = vim.api.nvim_create_buf(false, false)
  local ok, err = pcall(M._setup_edit, buf, id, path, kind)
  if not ok then
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    error(err, 0)
  end
  return buf
end

---@param buf integer
---@param id string
---@param path string
---@param kind kiln.Kind
function M._setup_edit(buf, id, path, kind)
  local ui = require("kiln.ui")
  local done = false
  -- The session makes the name unique: two commands of one repository edit
  -- the same file of its git directory.
  vim.api.nvim_buf_set_name(buf, ("kiln://edit/%s%s"):format(id, path))
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn.readfile(path))
  vim.bo[buf].modified = false
  vim.bo[buf].filetype = vim.filetype.match({ filename = path, buf = buf }) or "text"

  local function finish(code)
    if done then
      return
    end
    done = true
    M.waiting[id] = nil
    M.respond(id, code)
    if code ~= 0 and sessions[id] then
      sessions[id].closed = true
    end
  end
  -- Set when the buffer opens: what closing its window goes back to.
  local back = {}
  -- Closing the windows first, as a view does: deleting the buffer shown in
  -- the current window leaves an empty buffer there when no buffer is listed.
  -- By then the buffer was written or given up, so unwritten changes in it
  -- do not keep its window open.
  local function close()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.bo[buf].modified = false
      ui.close_buf(buf, back)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end
  M.waiting[id] = function()
    finish(1)
    close()
  end
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      vim.fn.writefile(vim.api.nvim_buf_get_lines(buf, 0, -1, false), path)
      vim.bo[buf].modified = false
      finish(0)
      vim.schedule(close)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufWinLeave", "BufHidden", "BufWipeout" }, {
    buffer = buf,
    callback = function()
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(buf) or #vim.fn.win_findbuf(buf) == 0 then
          finish(1)
          if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end
      end)
    end,
  })
  -- A split opened from a float view would sit under it, out of sight.
  if ui.is_float(0) and vim.list_contains({ "split", "vsplit", "previous" }, kind) then
    kind = "float"
  end
  if kind == "tab" then
    back.tab = vim.api.nvim_get_current_tabpage()
  end
  local win, replaced = ui.open_buf(buf, kind)
  if replaced then
    back.win, back.buf = win, replaced
  end
end

return M
