-- The files kiln shows as they are at a revision, in read-only buffers.
local git = require("kiln.git")
local ui = require("kiln.ui")

local M = {}

---The full and the short hash of the commit `rev` names, or of the tree when
---it names no commit; nil when it names neither. Inside kiln.async.run.
---@param repo kiln.Repo
---@param rev string
---@return string? hash, string? short
function M.resolve(repo, rev)
  for _, type in ipairs({ "commit", "tree" }) do
    local res = repo:git(
      { "rev-parse", "--verify", "-q", ("%s^{%s}"):format(rev, type) },
      { read = true }
    )
    if res.code == 0 then
      local hash = vim.trim(res.stdout)
      local short = repo:git({ "rev-parse", "--short", hash }, { read = true })
      return hash, vim.trim(short.stdout)
    end
  end
end

---The buffer of `path` as it is in the commit `hash`. It is kept while
---hidden, so that going back finds it, and never read again: what a commit
---holds does not change. Inside kiln.async.run.
---@param repo kiln.Repo
---@param hash string full hash
---@param short string
---@param path string
---@return integer? buf, string? err
function M.buffer(repo, hash, short, path)
  local name = ui.show_name(repo.root, short, path)
  local function existing()
    local buf = ui.buf_named(name)
    if buf and vim.api.nvim_buf_is_loaded(buf) then
      vim.bo[buf].bufhidden = "hide"
      -- The sides of a diff are deleted once hidden (kiln.diffsplit).
      vim.b[buf].kiln_keep = true
      return buf
    end
  end
  local found = existing()
  if found then
    return found
  end
  -- As bytes, so that CRLF line endings can be told and taken off.
  local res = repo:git({ "cat-file", "blob", hash .. ":" .. path }, { read = true, binary = true })
  if res.code ~= 0 then
    return nil, git.summary(res)
  end
  -- Opened by another key meanwhile.
  found = existing()
  if found then
    return found
  end
  local text, eol = res.stdout:gsub("\n$", "")
  local lines = vim.split(text, "\n", { plain = true })
  if require("kiln.diffsplit").dos(lines, eol > 0) then
    lines = vim.tbl_map(function(l)
      return (l:gsub("\r$", ""))
    end, lines)
  end
  local buf = vim.api.nvim_create_buf(false, true)
  ui.take_name(buf, name)
  require("kiln.repo").mark(buf, repo.root)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  vim.bo[buf].bufhidden = "hide"
  vim.b[buf].kiln_keep = true
  -- :Kiln blame there blames the file at that revision.
  vim.b[buf].kiln_rev = hash
  vim.b[buf].kiln_path = path
  local ft = vim.filetype.match({ filename = path, buf = buf })
  if ft then
    vim.bo[buf].filetype = ft
  end
  return buf
end

return M
