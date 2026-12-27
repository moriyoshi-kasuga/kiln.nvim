-- Ignoring untracked files: their patterns go to the end of the file git reads
-- them from, open in a window, and the user looks at them and writes it.
local async = require("kiln.async")
local git = require("kiln.git")
local ui = require("kiln.ui")

local M = {}

---The pattern that ignores `path` (relative to the root) and nothing else; nil
---for a name that a line of the file cannot hold.
---@param path string
---@return string?
function M.pattern(path)
  -- git drops a CR at the end of a line.
  if path:find("\n") or path:sub(-1) == "\r" then
    return nil
  end
  -- After the leading slash, # and ! have no meaning.
  local escaped = "/" .. path:gsub("[\\*?%[]", "\\%0")
  -- git drops the spaces at the end of a line that are not escaped.
  return (escaped:gsub(" +$", function(spaces)
    return ("\\ "):rep(#spaces)
  end))
end

---The paths of the untracked files under the cursor or selected, without
---those in a directory that is among them.
---@param ctx kiln.Ctx
---@return string[]
local function untracked(ctx)
  local paths = {} ---@type string[]
  for _, f in ipairs(ctx.files) do
    local dir = paths[#paths]
    local inside = dir and vim.endswith(dir, "/") and vim.startswith(f.path, dir)
    if f.source == "untracked" and not inside then
      table.insert(paths, f.path)
    end
  end
  return paths
end

---Open the exclude file of the repository, or with a count the .gitignore at
---its root, with `patterns` at its end that it does not have yet.
---@param ctx kiln.Ctx
---@param patterns string[]
local function open(ctx, patterns)
  local repo, origin, kind = ctx._view.repo, ctx._view.origin_win, ctx._kind
  local shared = (ctx._count or 0) > 0
  async.run(function()
    local path = vim.fs.joinpath(repo.root, ".gitignore")
    if not shared then
      local res = repo:git(
        { "rev-parse", "--path-format=absolute", "--git-path", "info/exclude" },
        { read = true }
      )
      if res.code ~= 0 then
        ui.notify(git.summary(res), vim.log.levels.ERROR)
        return
      end
      path = vim.fs.normalize(vim.trim(res.stdout))
      vim.fn.mkdir(vim.fs.dirname(path), "p")
    end
    ui.open_target({ path = path }, origin, kind)
    local buf = vim.api.nvim_get_current_buf()
    if not vim.startswith(path, repo.root .. "/") then
      -- The exclude file of a linked worktree or a submodule: writing it is no
      -- change in the worktree that kiln.watch would see.
      vim.api.nvim_create_autocmd("BufWritePost", {
        group = vim.api.nvim_create_augroup("kiln.ignore." .. repo.root, { clear = true }),
        buffer = buf,
        callback = function()
          local status = repo.views.status
          if status then
            status:changed()
          end
        end,
      })
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local new = vim.tbl_filter(function(p)
      return not vim.list_contains(lines, p)
    end, patterns)
    if #new > 0 then
      local empty = #lines == 1 and lines[1] == ""
      vim.api.nvim_buf_set_lines(buf, empty and 0 or -1, -1, false, new)
    end
    if #patterns > 0 then
      local last = vim.fn.index(vim.api.nvim_buf_get_lines(buf, 0, -1, false), patterns[#patterns])
      vim.api.nvim_win_set_cursor(0, { last + 1, 0 })
    end
  end)
end

---@param ctx kiln.Ctx
function M.add(ctx)
  local paths = untracked(ctx)
  if #paths == 0 then
    ui.notify("no untracked file under the cursor")
    return
  end
  local patterns = {}
  for _, path in ipairs(paths) do
    local pattern = M.pattern(path)
    if not pattern then
      ui.notify(
        require("kiln.parse").quote(path) .. " cannot be ignored by name: it holds a line ending",
        vim.log.levels.WARN
      )
      return
    end
    table.insert(patterns, pattern)
  end
  open(ctx, patterns)
end

---@param ctx kiln.Ctx
function M.edit(ctx)
  open(ctx, {})
end

return M
