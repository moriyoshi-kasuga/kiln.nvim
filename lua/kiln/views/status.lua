local View = require("kiln.view")
local git = require("kiln.git")
local parse = require("kiln.parse")
local patch = require("kiln.patch")
local ui = require("kiln.ui")
local diffhl = require("kiln.diffhl")
local commits = require("kiln.commits")
local config = require("kiln.config")
local checks = require("kiln.checks")

---@class kiln.StatusFile
---@field section string
---@field path string
---@field entry kiln.StatusEntry
---@field letter string
---@field diff? kiln.FileDiff
---@field children? kiln.StatusFile[] an expanded untracked directory: the files in it
---@field conflicts? kiln.Conflict[] unmerged files: the conflicts left in the worktree file, nil
---  when the file is not there

---@class kiln.StatusSection
---@field key "unmerged"|"untracked"|"unstaged"|"staged"|"unpushed"|"unpulled"|"stashes"
---@field title string
---@field files kiln.StatusFile[] empty for commit sections
---@field commits? kiln.Commit[] set for commit sections
---@field overflow? boolean more commits than shown
---@field range? kiln.CommitRange what its heading stands for, for commits that are no stashes
---@field format? fun(c: kiln.Commit): kiln.TextChunk[], kiln.TextChunk[]? how its commit lines look

---@class kiln.StatusView: kiln.CommitOwner
---@field folded table<string, boolean> commit sections folded down to their heading
---@field state? { status: kiln.Status, sections: kiln.StatusSection[], operation?: kiln.StatusOperation, head_commit?: kiln.Commit }
local Status = setmetatable({}, { __index = View })
Status.__index = Status

local M = {}

---@param repo kiln.Repo
---@return kiln.StatusView
function M.new(repo)
  local self = View.new(Status, "status", repo) --[[@as kiln.StatusView]]
  self.details, self.diffs, self.folded = {}, {}, {}
  local group = vim.api.nvim_create_augroup("kiln.status." .. self.buf, { clear = true })
  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    buffer = self.buf,
    callback = function()
      self:refresh()
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      if #vim.fn.win_findbuf(self.buf) > 0 then
        self:refresh()
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = self.buf,
    once = true,
    callback = function()
      vim.api.nvim_del_augroup_by_id(group)
    end,
  })
  return self
end

---@param section string
---@param path string
local function file_id(section, path)
  return ("f:%s:%s"):format(section, path)
end

---The side of a hunk that stage / unstage does not change.
---Unstaged hunks keep the worktree (new) side, staged hunks keep HEAD (old) side.
---@param section string
---@param hunk kiln.Hunk
---@return integer start, integer finish exclusive end on that side
local function stable_range(section, hunk)
  if section == "staged" then
    return hunk.old_start, hunk.old_start + hunk.old_count
  end
  return hunk.new_start, hunk.new_start + hunk.new_count
end

---@param files kiln.FileDiff[]
---@return table<string, kiln.FileDiff>
local function by_path(files)
  local out = {}
  for _, f in ipairs(files) do
    out[f.path] = f
  end
  return out
end

---Diffs for the expanded files of one section, keyed by path.
---Only expanded files are diffed so that large repositories stay fast.
---@param section "unstaged"|"staged"
---@param files kiln.StatusFile[]
---@return table<string, kiln.FileDiff>
function Status:fetch_diffs(section, files)
  local paths = {}
  for _, f in ipairs(files) do
    if self.expanded[file_id(section, f.path)] then
      table.insert(paths, f.path)
      -- Both sides are needed for git to detect the rename.
      if f.entry.orig_path then
        table.insert(paths, f.entry.orig_path)
      end
    end
  end
  if #paths == 0 then
    return {}
  end
  local args = { "diff" }
  if section == "staged" then
    table.insert(args, "--cached")
  end
  vim.list_extend(args, git.DIFF_FLAGS)
  table.insert(args, "--")
  vim.list_extend(args, paths)
  local res = self.repo:git(args, { read = true, diff = true })
  return by_path(parse.diff(res.stdout))
end

-- Untracked files longer than this are not shown line by line.
local MAX_UNTRACKED_LINES = 5000
-- Larger files are not read at all: reading and splitting them blocks Neovim.
local MAX_UNTRACKED_BYTES = 1024 * 1024
-- git looks for a NUL byte this far into a file to call it binary.
local BINARY_CHECK_BYTES = 8000

---The content of an untracked file as a diff that adds every line.
---@param root string
---@param path string
---@return kiln.FileDiff
local function untracked_diff(root, path)
  ---@type kiln.FileDiff
  local d = {
    path = path,
    old_path = path,
    header = {},
    hunks = {},
    new_file = true,
    deleted = false,
    rename = false,
    typechange = false,
    binary = false,
    submodule = false,
  }
  local full = vim.fs.joinpath(root, path)
  local st = vim.uv.fs_lstat(full)
  if st and st.type == "link" then
    d.info = "Symlink to " .. (vim.uv.fs_readlink(full) or "?")
    return d
  elseif not st or st.type ~= "file" then
    d.info = "(not a regular file)"
    return d
  elseif st.size > MAX_UNTRACKED_BYTES then
    d.info = ("(%.1f MiB, too large to show)"):format(st.size / (1024 * 1024))
    return d
  end
  local f = io.open(full, "rb")
  local data = f and f:read("*a") or ""
  if f then
    f:close()
  end
  if data:sub(1, BINARY_CHECK_BYTES):find("\0", 1, true) then
    d.binary = true
    return d
  elseif data == "" then
    return d
  end
  local eol = data:sub(-1) == "\n"
  local lines = vim.split(eol and data:sub(1, -2) or data, "\n", { plain = true })
  if #lines > MAX_UNTRACKED_LINES then
    d.info = ("(%d lines, too long to show)"):format(#lines)
    return d
  end
  local body = {}
  for _, l in ipairs(lines) do
    table.insert(body, "+" .. l)
  end
  if not eol then
    table.insert(body, "\\ No newline at end of file")
  end
  local n = #lines == 1 and "1" or ("1," .. #lines)
  d.hunks = {
    {
      header = "@@ -0,0 +" .. n .. " @@",
      old_start = 0,
      old_count = 0,
      new_start = 1,
      new_count = #lines,
      lines = body,
    },
  }
  return d
end

---The conflicts marked in the worktree file at `path`, nil when it cannot be
---read.
---@param path string
---@return kiln.Conflict[]?
local function read_conflicts(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or vim.fn.filereadable(path) == 0 then
    return nil
  end
  return parse.conflicts(lines)
end

---Fetch the state from git. Must run inside a coroutine.
function Status:fetch()
  local repo = self.repo
  local st = repo:git({ "status", "--porcelain=v2", "-z", "--branch" }, { read = true })
  if st.code ~= 0 then
    error(git.output(st), 0)
  end
  local status = parse.status(st.stdout)
  local operation = self:fetch_operation()

  local sections = {
    { key = "unmerged", title = "Unmerged", files = {} },
    { key = "untracked", title = "Untracked", files = {} },
    { key = "unstaged", title = "Unstaged", files = {} },
    { key = "staged", title = "Staged", files = {} },
  }
  local idx = {}
  for _, s in ipairs(sections) do
    idx[s.key] = s.files
  end
  for _, e in ipairs(status.entries) do
    local function add(key, letter)
      table.insert(idx[key], { section = key, path = e.path, entry = e, letter = letter })
    end
    if e.type == "untracked" then
      add("untracked", "?")
    elseif e.type == "unmerged" then
      add("unmerged", "U")
      local f = idx.unmerged[#idx.unmerged]
      f.conflicts = read_conflicts(vim.fs.joinpath(repo.root, e.path))
    else
      local x, y = e.xy:sub(1, 1), e.xy:sub(2, 2)
      if y ~= "." then
        add("unstaged", y)
      end
      if x ~= "." then
        add("staged", x)
      end
    end
  end
  self:fetch_untracked(idx.untracked)
  for _, key in ipairs({ "unstaged", "staged" }) do
    local diffs = self:fetch_diffs(key, idx[key])
    for _, f in ipairs(idx[key]) do
      f.diff = diffs[f.path]
    end
  end
  vim.list_extend(sections, self:fetch_commit_sections(status, operation))
  local head_commit = status.oid and self:fetch_log({ "-1", "HEAD", "--" })[1] or nil
  return {
    status = status,
    sections = sections,
    operation = operation,
    head_commit = head_commit,
  }
end

---Load what the expanded untracked entries show: the files of a directory,
---the content of a file.
---@param files kiln.StatusFile[]
function Status:fetch_untracked(files)
  local root = self.repo.root
  for _, f in ipairs(files) do
    if self.expanded[file_id("untracked", f.path)] then
      if vim.endswith(f.path, "/") then
        local res = self.repo:git(
          { "ls-files", "--others", "--exclude-standard", "-z", "--", f.path },
          { read = true }
        )
        local children = {}
        for _, p in ipairs(vim.split(res.stdout, "\0", { trimempty = true })) do
          table.insert(children, {
            section = "untracked",
            path = p,
            entry = { type = "untracked", xy = "??", path = p, submodule = false },
            letter = "?",
          })
        end
        table.sort(children, function(a, b)
          return a.path < b.path
        end)
        f.children = children
        self:fetch_untracked(children)
      else
        f.diff = untracked_diff(root, f.path)
      end
    end
  end
end

---Commits of `git log <args>`, at most commits.MAX.
---@param args string[]
---@return kiln.Commit[] commits, boolean overflow
function Status:fetch_log(args)
  return commits.fetch(self.repo, args)
end

---The unpushed and unpulled commits, as fugitive shows them. Without an
---upstream, commits that are on no remote count as unpushed, as long as the
---repository has a remote at all, and no rebase is in progress: its
---detached HEAD has no upstream, and the commits it rewrites are no
---commits to push, which fugitive does not list either.
---@param status kiln.Status
---@param operation? kiln.StatusOperation
---@return kiln.StatusSection[]
function Status:fetch_commit_sections(status, operation)
  if not status.oid then
    return {}
  end
  local out = {}
  ---@param range fun(list: kiln.Commit[], overflow: boolean): kiln.CommitRange
  local function add(key, title, args, range)
    local list, overflow = self:fetch_log(args)
    table.insert(out, {
      key = key,
      title = title,
      files = {},
      commits = list,
      overflow = overflow,
      range = range(list, overflow),
    })
  end
  local up = status.upstream
  if up then
    -- No counts means the upstream is gone; the queries then find nothing.
    if (status.ahead or 1) > 0 then
      add("unpushed", "Unpushed to " .. up, { "@{upstream}..HEAD", "--" }, function()
        return { diff = up .. "...HEAD", revs = { up .. "..HEAD" } }
      end)
    end
    if (status.behind or 1) > 0 then
      add("unpulled", "Unpulled from " .. up, { "HEAD..@{upstream}", "--" }, function()
        return { diff = "HEAD..." .. up, revs = { "HEAD.." .. up } }
      end)
    end
  elseif not (operation and operation.name == "rebase") then
    local remotes = self.repo:git({ "remote" }, { read = true })
    if remotes.code == 0 and vim.trim(remotes.stdout) ~= "" then
      add(
        "unpushed",
        "Unpushed to *",
        { "HEAD", "--not", "--remotes", "--" },
        function(list, overflow)
          -- No branch to compare with: from the oldest commit, when it is listed.
          local oldest = not overflow and list[#list]
          return {
            diff = oldest and oldest.short .. "^..HEAD" or nil,
            revs = { "HEAD", "--not", "--remotes" },
          }
        end
      )
    end
  end
  table.insert(out, self:fetch_stashes())
  return out
end

---A stash entry: its name and message, and at the right edge, outside the
---text, how long ago it was made, which tells apart entries whose messages
---are all "WIP on main".
---@param c kiln.Commit
---@return kiln.TextChunk[] chunks, kiln.TextChunk[] virt
local function stash_format(c)
  return { { c.stash, "KilnHash" }, { " " }, { c.subject } }, { { c.author_reldate, "KilnInfo" } }
end

---@return kiln.StatusSection
function Status:fetch_stashes()
  local res = self.repo:git(
    { "stash", "list", "--format=" .. parse.LOG_FORMAT, "--date=format:%Y-%m-%d %H:%M" },
    { read = true }
  )
  local list = res.code == 0 and parse.log(res.stdout) or {}
  for i, c in ipairs(list) do
    c.stash = ("stash@{%d}"):format(i - 1)
    c.refs = {}
  end
  return { key = "stashes", title = "Stashes", files = {}, commits = list, format = stash_format }
end

---@class kiln.StatusOperation
---@field name string rebase, merge and so on
---@field step? string
---@field commit? kiln.Commit the commit being applied, or where the operation stopped
---@field message? string

---The operation in progress (rebase, merge and so on), if any, and where it stands.
---@return kiln.StatusOperation?
function Status:fetch_operation()
  local ops = require("kiln.ops")
  local name = ops.operation(self.repo.root, function(args)
    return self.repo:git(args, { read = true })
  end)
  if not name then
    return nil
  end
  local out = { name = name }
  local gd = self.repo:git({ "rev-parse", "--absolute-git-dir" }, { read = true })
  if gd.code == 0 then
    local p = ops.progress(vim.trim(gd.stdout), name)
    out.step, out.message = p.step, p.message
    if p.commit then
      out.commit = self:fetch_log({ "-1", p.commit, "--" })[1]
    end
  end
  return out
end

---@param file kiln.StatusFile
---@return string? info a one line summary when the diff cannot be shown hunk by hunk
local function diff_info(file)
  local d = file.diff
  if not d then
    return "(no diff available)"
  elseif d.info then
    return d.info
  elseif d.binary then
    return "Binary file"
  elseif d.submodule then
    local a = (d.old_blob or ""):sub(1, 12)
    local b = (d.new_blob or ""):sub(1, 12)
    return ("Submodule commit %s..%s"):format(a, b)
  elseif #d.hunks == 0 and d.old_mode and d.new_mode and d.old_mode ~= d.new_mode then
    return ("Mode changed from %s to %s"):format(d.old_mode, d.new_mode)
  elseif #d.hunks == 0 and d.new_file and file.section == "untracked" then
    return "(empty file)"
  elseif #d.hunks == 0 then
    return "(no content changes)"
  end
end

-- What each side did to an unmerged file, as git status says it.
local CONFLICT_KINDS = {
  DD = "both deleted",
  AU = "added by us",
  UD = "deleted by them",
  UA = "added by them",
  DU = "deleted by us",
  AA = "both added",
  UU = "both modified",
}

---Lines for the conflicts of an unmerged file: what `>` shows instead of a diff.
---@param add fun(chunks: kiln.TextChunk[], node?: kiln.Node)
---@param fid string
---@param file kiln.StatusFile
local function add_conflicts(add, fid, file)
  local function info(text)
    add({ { "  " }, { text, "KilnInfo" } }, {
      kind = "info",
      id = fid .. ":info",
      section = file.section,
      file = file,
    })
  end
  -- A side deleted the file: there are no markers, and the way out is to
  -- keep the file or to delete it, then to stage it.
  local deleted = file.entry.xy:find("D", 1, true) ~= nil
  local stage = ui.key("stage", nil, "status")
  if not file.conflicts then
    info(
      deleted and ("(not in the worktree) %s takes the deletion"):format(stage)
        or "(not in the worktree)"
    )
    return
  elseif #file.conflicts == 0 then
    info(
      deleted
          and ("%s keeps the file; delete it, then %s, to take the deletion"):format(stage, stage)
        or "(no conflict markers left)"
    )
    return
  end
  for ci, c in ipairs(file.conflicts) do
    local cid = ("%s:c%d"):format(fid, ci)
    local node = { kind = "conflict", section = file.section, file = file, hunk_header = true }
    add(
      { { "  " }, { ("Conflict at line %d"):format(c.lnum), "KilnHunkHeader" } },
      vim.tbl_extend("force", node, { id = cid, lnum = c.lnum })
    )
    for i, l in ipairs(c.lines) do
      add({ { "  " }, { l, parse.is_marker(l) and "KilnHunkHeader" or "KilnDiffContext" } }, {
        kind = "conflict",
        id = cid .. ":" .. i,
        section = file.section,
        file = file,
        lnum = c.lnum + i - 1,
      })
    end
  end
end

---@return kiln.Line[]
function Status:build_lines()
  local lines = {} ---@type kiln.Line[]
  local function add(chunks, node)
    table.insert(lines, { chunks = chunks, node = node })
  end
  local state = self.state
  if not state then
    add({ { "Loading", "KilnInfo" } })
    return lines
  end
  local st = state.status
  local head
  local hc = state.head_commit
  if st.head then
    head = { { st.head, "KilnRefLocal" } }
    if not st.oid then
      table.insert(head, { " (no commits)", "KilnInfo" })
    end
  else
    head = { { "(detached)", "KilnInfo" } }
  end
  if hc then
    vim.list_extend(head, { { " " }, { hc.short, "KilnHash" }, { " " .. hc.subject } })
  end
  -- The commit keys act on the HEAD commit from this line.
  add(
    vim.list_extend({ { "Head: ", "KilnHeaderLabel" } }, head),
    { kind = "head", id = "head", commit = hc }
  )
  local op = state.operation
  if op then
    local chunks = { { "In progress: ", "KilnHeaderLabel" }, { op.name, "KilnOperation" } }
    if op.step then
      table.insert(chunks, { " " .. op.step })
    end
    if op.commit then
      local how = op.name == "rebase" and ", at " or " of "
      vim.list_extend(chunks, {
        { how },
        { op.commit.short, "KilnHash" },
        { " " .. op.commit.subject },
      })
    elseif op.message then
      table.insert(chunks, { ": " .. op.message })
    end
    table.insert(chunks, { require("kiln.ops").step_hint(op.name, op.commit ~= nil), "KilnInfo" })
    -- The commit keys act on the commit being applied.
    add(chunks, { kind = "head", id = "operation", commit = op.commit })
  end
  if st.upstream then
    local ab = st.ahead and (" (ahead %d, behind %d)"):format(st.ahead, st.behind) or ""
    add(
      { { "Upstream: ", "KilnHeaderLabel" }, { st.upstream, "KilnRefLocal" }, { ab, "KilnInfo" } },
      {
        kind = "head",
        id = "upstream",
        range = { revs = { st.upstream } },
      }
    )
  end

  ---Lines of one file, and of its diff, conflicts or children when expanded.
  ---@param file kiln.StatusFile
  ---@param indent string
  local function add_file(file, indent)
    local key = file.section
    local fid = file_id(key, file.path)
    -- Quoted as git quotes it: a newline cannot be put in a buffer line.
    local label = parse.quote(file.path)
    if file.letter == "R" or file.letter == "C" then
      label = ("%s (from %s)"):format(label, parse.quote(file.entry.orig_path))
    end
    local chunks = { { indent }, { file.letter, "KilnFileStatus" }, { " " }, { label, "KilnFile" } }
    -- Both modified is the usual conflict; the others say what each side did.
    local conflict = key == "unmerged" and CONFLICT_KINDS[file.entry.xy]
    if conflict and file.entry.xy ~= "UU" then
      table.insert(chunks, { (" (%s)"):format(conflict), "KilnInfo" })
    end
    add(chunks, { kind = "file", id = fid, section = key, file = file })
    if not self.expanded[fid] then
      return
    end
    local inner = indent .. "  "
    if key == "unmerged" then
      add_conflicts(add, fid, file)
      return
    elseif file.children then
      local max = config.options.status.max_files
      for ci, child in ipairs(file.children) do
        if ci > max then
          add(
            { { inner }, { ("(%d more)"):format(#file.children - max), "KilnInfo" } },
            { kind = "more", id = fid .. ":more", section = key }
          )
          break
        end
        add_file(child, inner)
      end
      return
    end
    local info = diff_info(file)
    if info then
      add(
        { { inner }, { info, "KilnInfo" } },
        { kind = "info", id = fid .. ":info", section = key, file = file }
      )
      return
    end
    for _, hunk in ipairs(file.diff.hunks) do
      local hid = ("h:%s:%s:%d"):format(key, file.path, (stable_range(key, hunk)))
      add({ { inner }, { hunk.header, "KilnHunkHeader" } }, {
        kind = "hunk",
        id = hid,
        section = key,
        file = file,
        hunk = hunk,
      })
      for i in ipairs(hunk.lines) do
        local chunks, marks, line_hl = diffhl.line(file.path, hunk, i, inner)
        table.insert(lines, {
          chunks = chunks,
          marks = marks,
          line_hl = line_hl,
          node = {
            kind = "line",
            id = hid .. ":" .. i,
            section = key,
            file = file,
            hunk = hunk,
            index = i,
          },
        })
      end
    end
  end

  local changes = 0
  for _, section in ipairs(state.sections) do
    changes = changes + #section.files
  end
  if changes == 0 then
    add({})
    add(
      { { "Nothing to commit, working tree clean", "KilnInfo" } },
      { kind = "info", id = "clean" }
    )
  end

  for _, section in ipairs(state.sections) do
    local count = section.commits and #section.commits or #section.files
    if count > 0 then
      add({})
      local snode = {
        kind = "section",
        id = "s:" .. section.key,
        section = section.key,
        files = section.files,
        foldable = section.commits ~= nil,
        range = section.range,
      }
      local label = ("%s (%d%s)"):format(section.title, count, section.overflow and "+" or "")
      add({ { label, "KilnSection" } }, snode)
      for _, c in ipairs(not self.folded[section.key] and section.commits or {}) do
        commits.add_lines(self, lines, c, { section = section.key }, section.format)
      end
      local max = config.options.status.max_files
      for fi, file in ipairs(section.files) do
        if fi > max then
          add(
            { { ("(%d more)"):format(#section.files - max), "KilnInfo" } },
            { kind = "more", id = "more:" .. section.key, section = section.key }
          )
          break
        end
        add_file(file, "")
      end
    end
  end
  return lines
end

---Collect the targets in a line range.
---In normal mode any line inside a hunk stands for the whole hunk; picking
---individual lines needs a visual selection, in which a hunk header picks
---nothing. A selection that holds lines of a diff picks those lines only:
---the file lines and section headings it crosses on the way pick nothing,
---where they would take every change of the file or section.
---@param l1 integer
---@param l2 integer
---@param mode? "n"|"v"
---@return table[]
function Status:items(l1, l2, mode)
  local items = {}
  local lines_items = {} ---@type table<kiln.Hunk, table>
  local seen_commits = {}
  local lines_only = false
  if mode == "v" then
    for lnum = l1, l2 do
      local n = self.nodes[lnum]
      if n and n.kind == "line" and not commits.item(n) then
        lines_only = true
        break
      end
    end
  end
  for lnum = l1, l2 do
    local n = self.nodes[lnum]
    local citem = n and commits.item(n)
    if citem then
      local key = citem.hash .. ":" .. (citem.path or "")
      if not seen_commits[key] then
        seen_commits[key] = true
        table.insert(items, citem)
      end
    elseif n then
      if lines_only and n.kind ~= "line" then
        -- A file line, heading or hunk header crossed by a selection of lines.
      elseif n.kind == "section" then
        table.insert(
          items,
          { kind = "section", section = n.section, files = n.files, foldable = n.foldable }
        )
      elseif
        n.file
        and (
          n.kind == "file"
          or n.kind == "info"
          or n.kind == "conflict"
          or n.section == "untracked"
        )
      then
        table.insert(
          items,
          { kind = "file", section = n.section, file = n.file, path = n.file.path }
        )
      elseif n.kind == "hunk" and mode == "v" then
        -- In a selection the header stands for none of the lines below it:
        -- only the selected lines are picked.
      elseif n.kind == "hunk" or n.kind == "line" and mode ~= "v" then
        table.insert(
          items,
          { kind = "hunk", section = n.section, file = n.file, path = n.file.path, hunk = n.hunk }
        )
      elseif n.kind == "line" then
        local item = lines_items[n.hunk]
        if not item then
          item = {
            kind = "lines",
            section = n.section,
            file = n.file,
            path = n.file.path,
            hunk = n.hunk,
            selected = {},
          }
          lines_items[n.hunk] = item
          table.insert(items, item)
        end
        item.selected[n.index] = true
      end
    end
  end
  return items
end

---Re-fetch and redraw. Runs on the repository queue; when several refreshes
---pile up only the most recent one does any work.
---@param cursor? fun(view: kiln.View): integer?
function Status:refresh(cursor)
  self.generation = self.generation + 1
  local gen = self.generation
  self.repo:enqueue(function()
    if gen ~= self.generation or not self:valid() then
      return
    end
    self:reload(cursor, gen)
  end)
end

---Fetch and render now. Must run inside a coroutine (normally a queued task).
---@param cursor? fun(view: kiln.View): integer?
---@param gen? integer skip rendering if a newer refresh was requested meanwhile
function Status:reload(cursor, gen)
  commits.load_carried(self)
  local ok, state = pcall(self.fetch, self)
  if not ok then
    ui.notify(tostring(state), vim.log.levels.ERROR)
    return
  end
  if gen and gen ~= self.generation then
    return
  end
  self.state = state
  self:render(self:build_lines(), cursor)
end

---@class kiln.StatusFocus
---@field path string relative to the root
---@field section? "unstaged"|"staged" with `lnum`, where the change of that line is
---@field lnum? integer line in the worktree, or in the index for a staged change

-- Where a file listed in several sections is looked for first: where there
-- is something left to do with it.
local FOCUS_ORDER = { "unmerged", "unstaged", "untracked", "staged" }

---Put the cursor on the file of `focus` once the view is drawn, or on a line
---of its diff. Without a line, it stays when it is on that file already, such
---as on the hunk the file was opened from, and when the file has no changes.
---@param focus kiln.StatusFocus
function Status:focus(focus)
  local path, lnum = focus.path, focus.lnum
  if lnum then
    self.expanded[file_id(focus.section, path)] = true
  end
  self.next_cursor = function(view, old)
    if lnum then
      return view:diff_line(function(n)
        return n.section == focus.section and n.file ~= nil and n.file.path == path
      end, lnum),
        true
    end
    if old and not old.commit and old.file and old.file.path == path then
      local same = view:find_line(function(n)
        return n.id == old.id
      end)
      if same then
        return same
      end
    end
    for _, section in ipairs(FOCUS_ORDER) do
      local file, dir
      view:find_line(function(n, lnum)
        if n.kind == "file" and n.section == section then
          if n.file.path == path then
            file = lnum
          elseif vim.endswith(n.file.path, "/") and vim.startswith(path, n.file.path) then
            -- The untracked directory it is in, or a directory below that.
            dir = lnum
          end
        end
        return file ~= nil
      end)
      if file or dir then
        return file or dir
      end
    end
  end
end

---Commit items and the rest, apart.
---@param items table[]
---@return kiln.CommitItem[] commit_items, table[] others
local function split_items(items)
  local citems, others = {}, {}
  for _, item in ipairs(items) do
    table.insert(item.commit and citems or others, item)
  end
  return citems, others
end

---@param ctx kiln.Ctx
function Status:expand(ctx)
  local citems, others = split_items(ctx._items)
  if #citems > 0 then
    commits.expand(self, citems)
  end
  local changed = false
  for _, item in ipairs(others) do
    if item.foldable and self.folded[item.section] then
      self.folded[item.section] = nil
      changed = true
    end
    local files = item.kind == "section"
        and vim.list_slice(item.files, 1, config.options.status.max_files)
      or { item.file }
    for _, f in ipairs(files) do
      self.expanded[file_id(f.section, f.path)] = true
      changed = true
    end
  end
  if changed then
    self:refresh()
  end
end

---Whether toggling `item` expands it (kiln.actions.toggle): a closed file.
---On a section heading every file of the section is expanded, or collapsed
---when all of them already are.
---@param item table
---@return boolean
function Status:opens(item)
  if item.commit then
    return commits.opens(self, item)
  elseif item.foldable then
    return self.folded[item.section] == true
  elseif item.kind == "section" then
    -- Only the files listed: the counted rest never expands.
    for _, f in ipairs(vim.list_slice(item.files, 1, config.options.status.max_files)) do
      if not self.expanded[file_id(f.section, f.path)] then
        return true
      end
    end
    return false
  elseif item.kind == "file" then
    return not self.expanded[file_id(item.section, item.path)]
  end
  return false -- inside a diff: close its file
end

---@param ctx kiln.Ctx
function Status:collapse(ctx)
  local citems, others = split_items(ctx._items)
  if #others == 0 then
    if #citems > 0 then
      commits.collapse(self, citems)
    end
    return
  end
  local target
  for _, item in ipairs(others) do
    local files = item.kind == "section" and item.files or { item.file }
    if item.kind == "section" then
      target = target or ("s:" .. item.section)
    end
    if item.foldable then
      self.folded[item.section] = true
    end
    for _, f in ipairs(files) do
      local id = file_id(f.section, f.path)
      self.expanded[id] = nil
      target = target or id
    end
  end
  self:render(self:build_lines(), function(view)
    return target and view:find_line(function(n)
      return n.id == target
    end)
  end)
end

---Group the items into whole-file targets and partial (hunk / line) targets.
---@param items table[]
---@param sections table<string, boolean> sections the operation applies to
local function plan(items, sections)
  local whole, whole_set = {}, {}
  local partial, partial_order = {}, {}
  local function add_file(f)
    if sections[f.section] and not whole_set[f] then
      whole_set[f] = true
      table.insert(whole, f)
    end
  end
  for _, item in ipairs(items) do
    if item.kind == "section" then
      for _, f in ipairs(item.files) do
        add_file(f)
      end
    elseif item.kind == "file" then
      add_file(item.file)
    elseif (item.kind == "hunk" or item.kind == "lines") and sections[item.section] then
      local p = partial[item.file]
      if not p then
        p = { file = item.file, hunks = {} }
        partial[item.file] = p
        table.insert(partial_order, p)
      end
      local sel = p.hunks[item.hunk]
      if item.kind == "hunk" or sel == false then
        p.hunks[item.hunk] = false -- false: the whole hunk
      else
        sel = sel or {}
        for i in pairs(item.selected) do
          sel[i] = true
        end
        p.hunks[item.hunk] = sel
      end
    end
  end
  local partials = {}
  for _, p in ipairs(partial_order) do
    if not whole_set[p.file] then
      table.insert(partials, p)
    end
  end
  return whole, partials
end

local SECTIONS = {
  stage = { unstaged = true, untracked = true, unmerged = true },
  unstage = { staged = true },
  discard = { unstaged = true, untracked = true, staged = true },
}

---Line number on the side of the diff that `op` leaves untouched, for a hunk
---header or a hunk line. Removed lines (added lines on the old side) share the
---number of the line that follows them.
---@param n kiln.Node
---@param side "old"|"new"
---@return integer
local function node_pos(n, side)
  local hunk = assert(n.hunk)
  local lnum = side == "old" and hunk.old_start or hunk.new_start
  local other = side == "old" and "+" or "-"
  for i = 1, (n.kind == "line" and n.index or 1) - 1 do
    local c = hunk.lines[i]:sub(1, 1)
    if c ~= other and c ~= "\\" then
      lnum = lnum + 1
    end
  end
  return lnum
end

---The diff side `op` does not change in `section`: staging leaves the worktree
---alone, while unstage and discard leave the index (unstaged) or HEAD (staged).
---@param op string
---@param section string
---@return "old"|"new"
local function stable_side(op, section)
  return (section == "unstaged" and op ~= "discard") and "new" or "old"
end

---@param n kiln.Node
local function in_diff(n)
  return n.kind == "hunk" or n.kind == "line"
end

---Lines that disappear from the section they are in when `op` applies to `items`.
---@param self kiln.StatusView
---@param items table[]
---@param sections table<string, boolean>
---@return table<integer, true>
local function vanishing(self, items, sections)
  local gone = {}
  local function mark(pred)
    for lnum, n in pairs(self.nodes) do
      if pred(n) then
        gone[lnum] = true
      end
    end
  end
  for _, item in ipairs(items) do
    if sections[item.section] then
      if item.kind == "section" then
        mark(function(n)
          return n.section == item.section
        end)
      elseif item.kind == "file" then
        mark(function(n)
          return n.file == item.file
        end)
      elseif item.kind == "hunk" then
        mark(function(n)
          return n.hunk == item.hunk
        end)
      else
        -- Selected context lines stay.
        mark(function(n)
          return n.kind == "line"
            and n.hunk == item.hunk
            and item.selected[n.index]
            and n.hunk.lines[n.index]:find("^[-+]") ~= nil
        end)
      end
    end
  end
  return gone
end

---Find the diff line `lnum` of the old drawing in the redrawn view, by its
---position in the file, since the hunks around it may be reshaped. When the
---line itself is gone this is the first line after it in the same file.
---@param view kiln.View
---@param old table<integer, kiln.Node>
---@param lnum integer
---@param gone table<integer, true>
---@param op string
---@return integer?
local function locate(view, old, lnum, gone, op)
  local n = old[lnum]
  local function same_file(m)
    return in_diff(m) and m.section == n.section and m.file.path == n.file.path
  end
  local side = stable_side(op, n.section)
  local pos = node_pos(n, side)
  -- Lines sharing the position (removed lines, a hunk header) that stay before it.
  local rank = 0
  for l = lnum - 1, 1, -1 do
    local m = old[l]
    if not m or not same_file(m) or node_pos(m, side) ~= pos then
      break
    end
    if not gone[l] then
      rank = rank + 1
    end
  end
  return view:find_line(function(m)
    if not same_file(m) then
      return false
    end
    local p = node_pos(m, side)
    if p < pos then
      return false
    elseif p > pos or rank == 0 then
      return true
    end
    rank = rank - 1
    return false
  end)
end

---Section keys in display order.
local ORDER = { "unmerged", "untracked", "unstaged", "staged", "unpushed", "unpulled", "stashes" }

---Last line of the view whose node matches `pred`.
---@param view kiln.View
---@param pred fun(node: kiln.Node): boolean
---@return integer?
local function find_last(view, pred)
  local last
  view:find_line(function(m, l)
    if pred(m) then
      last = l
    end
    return false
  end)
  return last
end

---Where the cursor should go after a stage / unstage / discard, as fugitive
---does: the same line when it is still there, otherwise the next line of the
---same file, the file that took the place of the one that left, or the end of
---the section. Only when the whole section is gone does it move to another.
---@param self kiln.StatusView
---@param ctx kiln.Ctx
---@param op string
---@return (fun(view: kiln.View): integer?)?
local function cursor_after_apply(self, ctx, op)
  local lnum = ctx.range[1]
  local n = self.nodes[lnum]
  if not n or not n.section then
    return nil
  end
  local gone = vanishing(self, ctx._items, SECTIONS[op])
  local old = self.nodes
  local section = n.section
  local path = n.file and n.file.path
  local index
  for _, s in ipairs(self.state.sections) do
    if s.key == section then
      for i, f in ipairs(s.files) do
        if f.path == path then
          index = i
        end
      end
    end
  end
  return function(view)
    local function heading(key)
      return view:find_line(function(m)
        return m.kind == "section" and m.section == key
      end)
    end
    local function file_line(p)
      return view:find_line(function(m)
        return m.kind == "file" and m.section == section and m.file.path == p
      end)
    end
    local head = heading(section)
    if not head then
      -- The section is gone: the heading of the next section below, which
      -- takes its place, otherwise the nearest one above.
      local at = #ORDER + 1
      for i, key in ipairs(ORDER) do
        if key == section then
          at = i
        end
      end
      for i = at + 1, #ORDER do
        local l = heading(ORDER[i])
        if l then
          return l
        end
      end
      for i = at - 1, 1, -1 do
        -- As fugitive does: the heading, or its first file when the cursor
        -- was on a file.
        local l = heading(ORDER[i])
        if l then
          return path and l + 1 or l
        end
      end
      return nil
    end
    if not path then
      return head
    end
    local fl = file_line(path)
    if fl then
      if in_diff(n) then
        return locate(view, old, lnum, gone, op)
          or find_last(view, function(m)
            return in_diff(m) and m.section == section and m.file.path == path
          end)
          or fl
      end
      return fl
    end
    -- The file left the section: take the one now in its place.
    for _, s in
      ipairs((view --[[@as kiln.StatusView]]).state.sections)
    do
      if s.key == section and s.files[index] then
        return file_line(s.files[index].path)
      end
    end
    -- A file shown under an expanded directory is not one of the files of
    -- the section: the next file below it, in the order git lists them.
    if not index then
      local next_line = view:find_line(function(m)
        return m.kind == "file" and m.section == section and m.file.path > path
      end)
      if next_line then
        return next_line
      end
    end
    return find_last(view, function(m)
      return m.section == section
    end)
  end
end

---Whether hunks or lines `p` take the whole file: every line of a deleted
---file, of a new file being unstaged, or of a file added with git add -N
---being discarded. Applied as lines, they would leave an empty file behind
---instead of the deletion, or instead of no file.
---@param op "stage"|"unstage"|"discard"
---@param p { file: kiln.StatusFile, hunks: table<kiln.Hunk, false|table<integer, boolean>> }
---@return boolean
local function whole_file(op, p)
  local d = p.file.diff
  -- Staged hunks and lines are not discarded, even every line of a file:
  -- partial_refusal says so instead.
  if op == "discard" and p.file.section ~= "unstaged" then
    return false
  end
  return d ~= nil
    and (d.deleted or (d.new_file and (op == "unstage" or op == "discard")))
    and not patch.whole_only(d)
    and require("kiln.picks").every_line(d, p)
end

---Whole-file operation for one section. Runs inside the queue.
---@param op "stage"|"unstage"|"discard"
---@param section string
---@param files kiln.StatusFile[]
---@param unborn boolean
---@return string? err
function Status:apply_whole(op, section, files, unborn)
  local refused = {}
  local paths = {}
  for _, f in ipairs(files) do
    table.insert(paths, f.path)
    -- Staging a rename in the worktree (of a file added with git add -N)
    -- stages its deletion too. A rename already staged has no old path left
    -- to stage, and git refuses a path that names nothing.
    -- In the other section of a file renamed in the index (RM), the old path
    -- is not part of the change and is no longer in the index either.
    local worktree_rename = section == "unstaged" and f.entry.xy:sub(2, 2) == "R"
    local index_rename = section == "staged" and f.entry.xy:sub(1, 1) == "R"
    if f.entry.orig_path and (worktree_rename or (op ~= "stage" and index_rename)) then
      table.insert(paths, f.entry.orig_path)
    end
  end
  local args
  if op == "stage" then
    args = { "add", "-A", "--" }
  elseif op == "unstage" then
    args = unborn and { "rm", "--cached", "-r", "-f", "-q", "--" }
      or { "restore", "--staged", "--" }
  elseif section == "untracked" then
    -- git clean, not a recursive delete: a directory line stands for the
    -- untracked files under it, not for the ignored files and nested
    -- repositories next to them, which one -f and no -x keep.
    local res = self.repo:git(vim.list_extend({ "clean", "-f", "-d", "-q", "--" }, paths))
    if res.code ~= 0 then
      return git.summary(res)
    end
    return nil
  elseif section == "unstaged" then
    -- A file added with git add -N has nothing in the index to restore: it
    -- goes, as an untracked file does, instead of being emptied. So does
    -- one that git sees as a rename in the worktree (.R), whose old path
    -- is restored with the rest.
    local ita, is_ita, rest = {}, {}, {}
    for _, f in ipairs(files) do
      if f.entry.xy == ".A" or f.entry.xy == ".R" then
        table.insert(ita, f.path)
        is_ita[f.path] = true
      end
    end
    for _, p in ipairs(paths) do
      if not is_ita[p] then
        table.insert(rest, p)
      end
    end
    if #ita > 0 then
      local res = self.repo:git(vim.list_extend({ "rm", "-f", "-q", "--" }, ita))
      if res.code ~= 0 then
        table.insert(refused, git.summary(res))
      end
    end
    if #rest == 0 then
      return #refused > 0 and table.concat(refused, "\n") or nil
    end
    paths = rest
    args = { "restore", "--worktree", "--" }
  else
    args = { "restore", "--source=HEAD", "--staged", "--worktree", "--" }
  end
  local res = self.repo:git(vim.list_extend(args, paths))
  if res.code ~= 0 then
    table.insert(refused, git.summary(res))
  end
  if #refused > 0 then
    return table.concat(refused, "\n")
  end
end

---Drop stale expand state so that changes arriving in a section start collapsed,
---while files already shown there keep their state.
---@param op "stage"|"unstage"|"discard"
---@param whole kiln.StatusFile[]
---@param partials table[]
function Status:forget_expanded(op, whole, partials)
  local listed = {}
  for _, s in ipairs(self.state.sections) do
    for _, f in ipairs(s.files) do
      listed[file_id(s.key, f.path)] = true
    end
  end
  local dest = op == "stage" and "staged" or op == "unstage" and "unstaged" or nil
  local function arrive(path)
    local id = dest and file_id(dest, path)
    if id and not listed[id] then
      self.expanded[id] = nil
    end
  end
  for _, f in ipairs(whole) do
    for _, path in ipairs({ f.path, f.entry.orig_path }) do
      -- The file leaves its section (both of them for a discard).
      self.expanded[file_id(f.section, path)] = nil
      if op == "discard" then
        self.expanded[file_id("unstaged", path)] = nil
      end
      arrive(path)
    end
  end
  for _, p in ipairs(partials) do
    arrive(p.file.path)
  end
end

---@param op "stage"|"unstage"|"discard"
---@param ctx kiln.Ctx
function Status:apply(op, ctx)
  local repo = self.repo
  if not require("kiln.gitcmd").idle(repo) then
    return
  end
  if ctx.mode == "v" and op ~= "unstage" then
    for lnum = ctx.range[1], ctx.range[2] do
      local n = self.nodes[lnum]
      if n and n.section == "untracked" and (in_diff(n) or n.kind == "info") then
        ui.notify(
          ("untracked files are only %s as a whole; select their file lines instead"):format(
            op == "stage" and "staged" or "deleted"
          ),
          vim.log.levels.WARN
        )
        return
      end
    end
  end
  local whole, partials = plan(ctx._items, SECTIONS[op])
  partials = vim.tbl_filter(function(p)
    if whole_file(op, p) then
      table.insert(whole, p.file)
      return false
    end
    return true
  end, partials)
  if #whole == 0 and #partials == 0 then
    ui.notify("nothing to " .. op)
    return
  end
  -- Refused before asking, so that the question is about what will happen.
  local refused, keep_whole, keep_partials = {}, {}, {}
  local no_head = not (self.state and self.state.status.oid)
  for _, f in ipairs(whole) do
    local err = checks.refuse_whole(repo.root, op, f, no_head)
    if err then
      table.insert(refused, err)
    else
      table.insert(keep_whole, f)
    end
  end
  for _, p in ipairs(partials) do
    local err = checks.refuse_partial(op, p)
    if err then
      table.insert(refused, p.file.path .. ": " .. err)
    else
      table.insert(keep_partials, p)
    end
  end
  whole, partials = keep_whole, keep_partials
  if #refused > 0 then
    ui.notify(table.concat(refused, "\n"), vim.log.levels.WARN)
    if #whole == 0 and #partials == 0 then
      return
    end
  end
  if op == "discard" and not checks.confirm_discard(whole, partials) then
    return
  end
  local cursor = cursor_after_apply(self, ctx, op)
  self:forget_expanded(op, whole, partials)
  self.generation = self.generation + 1
  -- What the view shows is about to change: a key pressed again on the same
  -- line waits for the redraw instead of acting on the old diff, which the
  -- index no longer matches (kiln.mappings).
  self.stale = true

  local unmerged = {}
  for _, f in ipairs(whole) do
    if f.section == "unmerged" then
      table.insert(unmerged, f.path)
    end
  end

  repo:enqueue(function()
    -- Staging an unmerged file marks it resolved: ask when markers are left.
    if #unmerged > 0 then
      if not checks.confirm_resolved(repo, unmerged) then
        if self:valid() then
          self:reload()
        end
        return
      end
    end
    -- Asked now, not taken from the view: a first commit made meanwhile,
    -- in a terminal say, would make unstaging stage a deletion.
    local unborn = repo:git({ "rev-parse", "-q", "--verify", "HEAD" }, { read = true }).code ~= 0
    local errors = {}
    local by_section, order = {}, {}
    for _, f in ipairs(whole) do
      if not by_section[f.section] then
        by_section[f.section] = {}
        table.insert(order, f.section)
      end
      table.insert(by_section[f.section], f)
    end
    for _, section in ipairs(order) do
      local err = self:apply_whole(op, section, by_section[section], unborn)
      if err then
        table.insert(errors, err)
      end
    end

    for _, p in ipairs(partials) do
      local err = self:apply_partial(op, p)
      if err then
        table.insert(errors, p.file.path .. ": " .. err)
      end
    end

    if #errors > 0 then
      ui.notify(table.concat(errors, "\n"), vim.log.levels.WARN)
    end
    if self:valid() then
      self:reload(cursor)
    end
  end)
end

---Apply hunks / lines of one file. Runs inside the queue.
---@param op "stage"|"unstage"|"discard"
---@param p { file: kiln.StatusFile, hunks: table<kiln.Hunk, false|table<integer, boolean>> }
---@return string? err
function Status:apply_partial(op, p)
  local d = assert(p.file.diff)
  local list = {}
  for _, h in ipairs(d.hunks) do
    local sel = p.hunks[h]
    if sel ~= nil then
      table.insert(list, { hunk = h, selected = sel or nil })
    end
  end
  -- Unstage and discard both undo changes, keeping the side they are applied to intact.
  local reverse = op ~= "stage"
  local text, err = patch.build(d.path, list, reverse)
  if not text then
    -- The whole hunk can always be expressed.
    return ("%s; %s the whole hunk instead"):format(err, op)
  end
  local args = { "apply", "--whitespace=nowarn" }
  if op ~= "discard" then
    table.insert(args, "--cached")
  end
  if reverse then
    table.insert(args, "--reverse")
  end
  table.insert(args, "-")
  local ap = self.repo:git(args, { stdin = text })
  if ap.code ~= 0 then
    return git.summary(ap)
  end
end

return M
