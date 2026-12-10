-- Two versions of a file side by side in Neovim's diff mode, in a new tab.
-- A side in the worktree is the file itself, so it can be edited and saved.
-- The index side can be edited too, and writing it stages its lines; the
-- other sides are read-only buffers of what git has.
local async = require("kiln.async")
local ui = require("kiln.ui")

local M = {}

---@class kiln.DiffSide
---@field path string path in the repository
---@field rev? string revision to read the file from ("" is the index)
---@field label? string names the revision in the buffer name
---@field worktree? boolean the file in the worktree

---Write the lines of `buf` to the index as the content of `path`, keeping its
---mode. Refused when the index entry is no longer the blob the buffer was
---loaded from (`b:kiln_index_blob`): writing would undo what was staged since.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param buf integer
---@param path string
local function write_index(repo, buf, path)
  local ls = repo:git({ "ls-files", "--stage", "-z", "--", path }, { read = true })
  local mode, blob, stage = ls.stdout:match("^(%d+) (%x+) (%d)\t")
  if not mode then
    ui.notify(path .. " is no longer in the index; nothing written", vim.log.levels.WARN)
    return
  end
  if stage ~= "0" or blob ~= vim.b[buf].kiln_index_blob then
    ui.notify(
      ("the index entry of %s changed since it was loaded; nothing written"):format(path),
      vim.log.levels.WARN
    )
    return
  end
  local nl = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local text = table.concat(lines, nl)
  -- A buffer of one empty line is an empty file, as Vim writes it.
  if (vim.bo[buf].eol or vim.bo[buf].fixeol) and not (#lines == 1 and lines[1] == "") then
    text = text .. nl
  end
  -- The buffer holds the file as the index does, after the filters: running
  -- them again, as git add would on the worktree file, can change it. With
  -- core.autocrlf, it would turn every CRLF the index holds into LF.
  local hash = repo:git({ "hash-object", "-w", "--stdin", "--no-filters" }, { stdin = text })
  if hash.code ~= 0 then
    ui.notify(
      "could not write " .. path .. " to the index: " .. vim.trim(hash.stderr),
      vim.log.levels.ERROR
    )
    return
  end
  local info = ("%s,%s,%s"):format(mode, vim.trim(hash.stdout), path)
  local res = repo:git({ "update-index", "--cacheinfo", info })
  if res.code ~= 0 then
    ui.notify(
      "could not write " .. path .. " to the index: " .. vim.trim(res.stderr),
      vim.log.levels.ERROR
    )
    return
  end
  if vim.api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modified = false
    vim.b[buf].kiln_index_blob = vim.trim(hash.stdout)
  end
  ui.notify("wrote " .. path .. " to the index")
  repo:refresh_views()
end

---The buffer of a side that git holds, named after the side, filled with
---`lines`. A buffer already open for the side is filled again, so that it
---shows what git has now, unless it holds edits not written yet. The index
---side of a file in the index can be edited: writing it stages its lines.
---@param repo kiln.Repo
---@param side kiln.DiffSide
---@param lines string[]
---@param editable? boolean
---@param fileformat? "unix"|"dos" the line endings to write back
---@return integer
local function scratch(repo, side, lines, editable, fileformat)
  -- A side git holds has a revision; only the worktree side has none.
  local name = ui.show_name(repo.root, side.label or side.rev --[[@as string]], side.path)
  local buf = ui.buf_named(name)
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
    require("kiln.repo").mark(buf, repo.root)
    vim.b[buf].kiln_path = side.path
    -- Wiped once no window shows it, after the window is closed: a buffer
    -- wiped while its window closes makes Neovim update the diff in the
    -- middle of resizing the windows left, and a DiffUpdated autocommand
    -- that looks at the windows then crashes Neovim
    -- (https://github.com/neovim/neovim/issues/43015). Once kiln requires a
    -- Neovim with the fix, go back to bufhidden=wipe and drop the autocommand.
    -- Edits not written yet keep the buffer, hidden, until they are written
    -- or discarded.
    vim.bo[buf].bufhidden = "hide"
    vim.api.nvim_create_autocmd("BufWinLeave", {
      buffer = buf,
      callback = function()
        vim.schedule(function()
          if
            vim.api.nvim_buf_is_valid(buf)
            and not vim.bo[buf].modified
            and #vim.fn.win_findbuf(buf) == 0
          then
            vim.api.nvim_buf_delete(buf, { force = true })
          end
        end)
      end,
    })
    local ft = vim.filetype.match({ filename = side.path, buf = buf })
    if ft then
      vim.bo[buf].filetype = ft
    end
    -- :Kiln blame there blames the file at that revision, and the index
    -- as the buffer holds it.
    if side.rev and side.rev ~= "" then
      vim.b[buf].kiln_rev = side.rev
    end
  elseif vim.bo[buf].modified then
    return buf
  end
  -- Not readonly while it is filled again, which would warn W10.
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].fileformat = fileformat or "unix"
  vim.bo[buf].modified = false
  if editable then
    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].readonly = false
    vim.api.nvim_clear_autocmds({ event = "BufWriteCmd", buffer = buf })
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = buf,
      callback = function()
        -- After the operations already queued, such as a stage, so that the
        -- check of the index entry and the write see the same index.
        repo:enqueue(function()
          write_index(repo, buf, side.path)
        end)
      end,
    })
  else
    vim.api.nvim_clear_autocmds({ event = "BufWriteCmd", buffer = buf })
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].modifiable = false
    vim.bo[buf].readonly = true
  end
  return buf
end

---Whether the lines of a file, split at LF, all end with CRLF, as Neovim
---decides for `fileformat` "dos". A last line without a final newline has no
---line ending to tell. Mixed line endings stay "unix", their CRs in the lines.
---@param lines string[]
---@param eol boolean the last line ends with a newline
---@return boolean
function M.dos(lines, eol)
  local last = eol and #lines or #lines - 1
  if last < 1 then
    return false
  end
  for i = 1, last do
    if lines[i]:sub(-1) ~= "\r" then
      return false
    end
  end
  return true
end

---The buffer of a side. A file missing on that side (added, deleted, or a
---root commit's parent) is an empty buffer. Inside kiln.async.run.
---@param repo kiln.Repo
---@param side kiln.DiffSide
---@return integer
local function load(repo, side)
  if side.worktree then
    local path = vim.fs.joinpath(repo.root, side.path)
    if vim.uv.fs_stat(path) then
      local buf = vim.fn.bufadd(path)
      vim.fn.bufload(buf)
      vim.bo[buf].buflisted = true
      return buf
    end
    return scratch(repo, { path = side.path, label = "worktree" }, {})
  end
  -- The blob is resolved first, so that the buffer holds exactly the blob
  -- recorded for the index side.
  local rp = repo:git(
    -- The index as :0:, so that a path such as 1:x is not read as a stage.
    { "rev-parse", "--verify", "-q", (side.rev == "" and ":0" or side.rev) .. ":" .. side.path },
    { read = true }
  )
  local blob = rp.code == 0 and vim.trim(rp.stdout) or nil
  -- As bytes: in text mode the CR of CRLF line endings would be lost, and
  -- writing the index side would change every line.
  local res = blob and repo:git({ "cat-file", "blob", blob }, { read = true, binary = true })
  if not res or res.code ~= 0 then
    return scratch(repo, side, {})
  end
  local text, eol = res.stdout:gsub("\n$", "")
  local lines = vim.split(text, "\n", { plain = true })
  local dos = M.dos(lines, eol > 0)
  if dos then
    lines = vim.tbl_map(function(l)
      return (l:gsub("\r$", ""))
    end, lines)
  end
  local index = side.rev == ""
  -- Written back to the index, the file keeps its line endings.
  local buf = scratch(repo, side, lines, index, dos and "dos" or "unix")
  if not vim.bo[buf].modified then
    -- Written back to the index, a file without a final newline stays so.
    -- An empty file has no last line to end: lines added to it, as to a
    -- file added with git add -N, end with one.
    vim.bo[buf].eol = eol > 0 or text == ""
    vim.bo[buf].fixeol = eol > 0 or text == ""
    vim.bo[buf].modified = false
    -- Edits not written yet keep the blob they were made on.
    vim.b[buf].kiln_index_blob = index and blob or nil
  end
  return buf
end

---Open `left` and `right` side by side in a new tab, the cursor on the right,
---at line `lnum` of it when given.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param left kiln.DiffSide
---@param right kiln.DiffSide
---@param lnum? integer
local function show(repo, left, right, lnum)
  local lbuf = load(repo, left)
  local rbuf = load(repo, right)
  if lbuf == rbuf then
    ui.notify("both sides are the same buffer", vim.log.levels.WARN)
    return
  end
  vim.cmd("tabnew")
  local placeholder = vim.api.nvim_get_current_buf()
  vim.api.nvim_win_set_buf(0, rbuf)
  vim.cmd("diffthis")
  vim.cmd("leftabove vsplit")
  vim.api.nvim_win_set_buf(0, lbuf)
  vim.cmd("diffthis")
  vim.cmd("wincmd l")
  if vim.api.nvim_buf_is_valid(placeholder) and placeholder ~= lbuf and placeholder ~= rbuf then
    vim.api.nvim_buf_delete(placeholder, { force = true })
  end
  if lnum then
    local last = vim.api.nvim_buf_line_count(rbuf)
    vim.api.nvim_win_set_cursor(0, { math.min(math.max(lnum, 1), last), 0 })
  end
end

---Open `left` and `right` side by side in a new tab, the cursor on the right,
---at line `lnum` of it when given. A function for `lnum` is called first,
---inside kiln.async.run, to find the line.
---@param repo kiln.Repo
---@param left kiln.DiffSide
---@param right kiln.DiffSide
---@param lnum? integer|fun(): integer?
function M.open(repo, left, right, lnum)
  async.run(function()
    if type(lnum) == "function" then
      lnum = lnum()
    end
    show(repo, left, right, lnum --[[@as integer?]])
  end)
end

---Open the file at `path` in the worktree beside its version at `rev`, or in
---the index when `rev` is nil, as `:Kiln diffsplit` does.
---@param repo kiln.Repo
---@param path string path in the repository
---@param rev? string
function M.open_file(repo, path, rev)
  async.run(function()
    -- A revision that does not exist would show as an empty side, the way a
    -- file the revision does not have is shown.
    if rev then
      local res = repo:git({ "rev-parse", "--verify", "-q", rev .. "^{tree}" }, { read = true })
      if res.code ~= 0 then
        ui.notify("unknown revision " .. rev, vim.log.levels.ERROR)
        return
      end
    end
    local left = rev and { rev = rev, path = path } or { rev = "", label = "index", path = path }
    show(repo, left, { worktree = true, path = path })
  end)
end

return M
