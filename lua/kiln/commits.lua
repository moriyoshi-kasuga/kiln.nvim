-- Commit lines shared by the log view and the commit sections of the status
-- view. A commit expands into its metadata and changed files, a file into its
-- diff. The owning view keeps the state: `expanded`, plus `details` and
-- `diffs`, which are keyed by commit hash and so stay valid across refreshes.
local async = require("kiln.async")
local diffhl = require("kiln.diffhl")
local git = require("kiln.git")
local parse = require("kiln.parse")
local ui = require("kiln.ui")

---@class kiln.CommitOwner: kiln.View
---@field details table<string, kiln.CommitDetail>
---@field diffs table<string, kiln.FileDiff|false> keyed by "hash:path"

---@class kiln.CommitItem
---@field kind "commit"|"commit_file"
---@field commit kiln.Commit
---@field hash string
---@field path? string
---@field file? { status: string, path: string, old_path?: string }
---@field in_diff? boolean the item came from a diff line, not the file line
---@field lnum? integer the line of the file in the commit that a diff line stands for
---@field parent? string branch view: id of the branch line the commit is listed under

local M = {}

---@param hash string
local function commit_id(hash)
  return "c:" .. hash
end

---@param hash string
---@param path string
local function file_id(hash, path)
  return ("cf:%s:%s"):format(hash, path)
end

---The line of a commit: hash, refs and subject, with the author and when
---the commit was made at the right edge, outside the text that motions,
---searches and yanks see.
---@param c kiln.Commit
---@return kiln.TextChunk[] chunks, kiln.TextChunk[] virt
local function commit_line(c)
  local chunks = { { c.short, "KilnHash" }, { " " } }
  vim.list_extend(chunks, ui.ref_chunks(c.refs))
  table.insert(chunks, { c.subject })
  return chunks, { { c.author_name .. "  " .. c.author_reldate, "KilnInfo" } }
end

---Append the lines of commit `c`, expanded as the owner says.
---@param owner kiln.CommitOwner
---@param lines kiln.Line[]
---@param c kiln.Commit
---@param extra? table fields copied into every node (the status section, for example)
---@param format? fun(c: kiln.Commit): kiln.TextChunk[], kiln.TextChunk[]? instead of the commit
---  line: its text, and what to show at the right edge
---@param indent? string put before every line
function M.add_lines(owner, lines, c, extra, format, indent)
  indent = indent or ""
  local function add(chunks, node, virt)
    if indent ~= "" then
      chunks = vim.list_extend({ { indent } }, chunks)
    end
    table.insert(
      lines,
      { chunks = chunks, node = vim.tbl_extend("keep", node, extra or {}), virt = virt }
    )
  end
  local cid = commit_id(c.hash)
  local chunks, virt
  if format then
    chunks, virt = format(c)
  else
    chunks, virt = commit_line(c)
  end
  add(chunks, { kind = "commit", id = cid, commit = c }, virt)
  if not owner.expanded[cid] then
    return
  end
  local d = owner.details[c.hash]
  local function meta(chunks, suffix)
    add(chunks, { kind = "meta", id = cid .. ":" .. suffix, commit = c })
  end
  if not d then
    meta({ { "  Loading", "KilnInfo" } }, "loading")
    return
  end
  meta({ { "  Author:  ", "KilnMetaLabel" }, { d.author .. "  " .. d.author_date } }, "author")
  -- The committer is mostly the author at the same time: say so only when not.
  if d.committer ~= d.author or d.commit_date ~= d.author_date then
    meta(
      { { "  Commit:  ", "KilnMetaLabel" }, { d.committer .. "  " .. d.commit_date } },
      "committer"
    )
  end
  if #d.body > 0 then
    meta({}, "body-gap")
    for i, b in ipairs(d.body) do
      meta({ { "  " .. b } }, "body" .. i)
    end
  end
  meta({}, "files-gap")
  for _, f in ipairs(d.files) do
    local fid = file_id(c.hash, f.path)
    local label = parse.quote(f.path)
    if f.old_path then
      label = ("%s (from %s)"):format(label, parse.quote(f.old_path))
    end
    add(
      { { "  " }, { f.status, "KilnFileStatus" }, { " " }, { label, "KilnFile" } },
      { kind = "commit_file", id = fid, commit = c, file = f }
    )
    if owner.expanded[fid] then
      local diff = owner.diffs[c.hash .. ":" .. f.path]
      local function dline(chunks, suffix, hunk)
        add(chunks, {
          kind = "commit_diff",
          id = fid .. ":" .. suffix,
          commit = c,
          file = f,
          hunk = hunk,
          hunk_header = hunk ~= nil or nil,
        })
      end
      if diff == nil then
        dline({ { "    Loading", "KilnInfo" } }, "loading")
      elseif diff == false or #diff.hunks == 0 then
        local info = diff and diff.binary and "Binary file" or "(no content changes)"
        dline({ { "    " .. info, "KilnInfo" } }, "info")
      else
        for hi, h in ipairs(diff.hunks) do
          dline({ { "    " }, { h.header, "KilnHunkHeader" } }, "h" .. hi, h)
          for li in ipairs(h.lines) do
            local chunks, marks, line_hl = diffhl.line(f.path, h, li, indent .. "    ")
            table.insert(lines, {
              chunks = chunks,
              marks = marks,
              line_hl = line_hl,
              node = vim.tbl_extend("keep", {
                kind = "commit_diff",
                id = fid .. (":h%d:%d"):format(hi, li),
                commit = c,
                file = f,
                hunk = h,
                index = li,
              }, extra or {}),
            })
          end
        end
      end
    end
  end
end

---At most this many commits are listed by `fetch`.
M.MAX = 256

---List commits with `git log <args>`, up to M.MAX of them. Must run inside
---kiln.async.run.
---@param repo kiln.Repo
---@param args string[] revisions and options
---@return kiln.Commit[] commits, boolean overflow there were more
function M.fetch(repo, args)
  local res = repo:git(
    vim.list_extend({
      "log",
      "--no-show-signature",
      "--format=" .. parse.LOG_FORMAT,
      "--decorate=full",
      "--date=format:%Y-%m-%d %H:%M",
      "-n",
      tostring(M.MAX + 1),
    }, args),
    { read = true }
  )
  if res.code ~= 0 then
    return {}, false
  end
  local list = parse.log(res.stdout)
  local overflow = #list > M.MAX
  list[M.MAX + 1] = nil
  return list, overflow
end

---The commit item a node stands for, if it belongs to a commit.
---@param n kiln.Node
---@return kiln.CommitItem?
function M.item(n)
  if n.kind == "commit" or n.kind == "meta" then
    return { kind = "commit", commit = n.commit, hash = n.commit.hash }
  elseif n.kind == "commit_file" or n.kind == "commit_diff" then
    return {
      kind = "commit_file",
      commit = n.commit,
      hash = n.commit.hash,
      path = n.file.path,
      file = n.file,
      in_diff = n.kind == "commit_diff",
      -- The line of the file in the commit that a diff line stands for.
      lnum = n.hunk and parse.new_side_lnum(n.hunk, n.index) or nil,
    }
  end
end

---Collect commit items in a line range, one per commit or file.
---@param nodes table<integer, kiln.Node>
---@param l1 integer
---@param l2 integer
---@return kiln.CommitItem[]
function M.items(nodes, l1, l2)
  local items, seen = {}, {}
  for lnum = l1, l2 do
    local n = nodes[lnum]
    local item = n and M.item(n)
    if item then
      local key = item.hash .. ":" .. (item.path or "")
      if not seen[key] then
        seen[key] = true
        table.insert(items, item)
      end
    end
  end
  return items
end

---@param owner kiln.CommitOwner
---@param c { hash: string }
---@param quiet? boolean say nothing when it fails
---@return boolean loaded
local function load_detail(owner, c, quiet)
  local res = owner.repo:git({
    "show",
    "--no-show-signature",
    "--format=" .. parse.SHOW_FORMAT,
    "--date=format:%Y-%m-%d %H:%M",
    "--name-status",
    "-z",
    "--diff-merges=first-parent",
    c.hash,
  }, { read = true })
  if res.code ~= 0 then
    if not quiet then
      ui.notify(git.summary(res), vim.log.levels.ERROR)
    end
    return false
  end
  owner.details[c.hash] = parse.show(res.stdout)
  return true
end

---@param owner kiln.CommitOwner
---@param c { hash: string }
---@param f { path: string, old_path?: string }
local function load_diff(owner, c, f)
  local args = vim.list_extend(
    { "show", "--no-show-signature", "--format=", "--diff-merges=first-parent" },
    git.DIFF_FLAGS
  )
  vim.list_extend(args, { c.hash, "--", f.path })
  if f.old_path then
    table.insert(args, f.old_path)
  end
  local res = owner.repo:git(args, { read = true, diff = true })
  owner.diffs[c.hash .. ":" .. f.path] = parse.diff(res.stdout)[1] or false
end

---Keep what was expanded of the commits a rewrite replaced on the commits
---that replace them, `map` giving the new hash of an old one, and load what
---they show. A commit that cannot be loaded is shown closed.
---@param owner kiln.CommitOwner
---@param map table<string, string>
function M.carry(owner, map)
  local moved = {} ---@type table<string, string[]> new hash to the paths of its open files
  for key in pairs(vim.deepcopy(owner.expanded)) do
    local hash = key:match("^c:(%x+)$")
    local fhash, path = key:match("^cf:(%x+):(.*)$")
    local new = map[hash or fhash or ""]
    if new then
      owner.expanded[key] = nil
      moved[new] = moved[new] or {}
      if hash then
        owner.expanded[commit_id(new)] = true
      else
        owner.expanded[file_id(new, path)] = true
        table.insert(moved[new], path)
      end
    end
  end
  if next(moved) == nil then
    return
  end
  async.run(function()
    for new, paths in pairs(moved) do
      local d = owner.details[new]
      if not d and load_detail(owner, { hash = new }, true) then
        d = owner.details[new]
      end
      if not d then
        owner.expanded[commit_id(new)] = nil
      end
      for _, path in ipairs(paths) do
        local f = d
          and vim.iter(d.files):find(function(f)
            return f.path == path
          end)
        if not f then
          owner.expanded[file_id(new, path)] = nil
        elseif owner.diffs[new .. ":" .. path] == nil then
          load_diff(owner, { hash = new }, f)
        end
      end
    end
    if owner:valid() then
      owner:render(owner:build_lines())
    end
  end)
end

---@param owner kiln.CommitOwner
---@param items kiln.CommitItem[]
function M.expand(owner, items)
  local todo = {}
  for _, item in ipairs(items) do
    if item.kind == "commit" then
      owner.expanded[commit_id(item.hash)] = true
      if not owner.details[item.hash] then
        table.insert(todo, function()
          load_detail(owner, item.commit)
        end)
      end
    else
      owner.expanded[file_id(item.hash, item.path)] = true
      if owner.diffs[item.hash .. ":" .. item.path] == nil then
        table.insert(todo, function()
          load_diff(owner, item.commit, item.file)
        end)
      end
    end
  end
  owner:render(owner:build_lines())
  if #todo > 0 then
    async.run(function()
      for _, fn in ipairs(todo) do
        fn()
      end
      if owner:valid() then
        owner:render(owner:build_lines())
      end
    end)
  end
end

---Close the innermost open level of each item and put the cursor on it.
---@param owner kiln.CommitOwner
---@param items kiln.CommitItem[]
function M.collapse(owner, items)
  local target
  for _, item in ipairs(items) do
    local fid = item.path and file_id(item.hash, item.path)
    if fid and item.kind == "commit_file" and (item.in_diff or owner.expanded[fid]) then
      owner.expanded[fid] = nil
      target = target or fid
    else
      owner.expanded[commit_id(item.hash)] = nil
      target = target or commit_id(item.hash)
    end
  end
  owner:render(owner:build_lines(), function(view)
    return target and view:find_line(function(n)
      return n.id == target
    end)
  end)
end

---Whether toggling the item expands it: it is closed. A line of an open
---diff closes it.
---@param owner kiln.CommitOwner
---@param item kiln.CommitItem
---@return boolean
function M.opens(owner, item)
  if item.kind == "commit_file" then
    return not item.in_diff and not owner.expanded[file_id(item.hash, item.path)]
  end
  return not owner.expanded[commit_id(item.hash)]
end

---Open a file as it was in the commit of the item.
---@param owner kiln.CommitOwner
---@param item kiln.CommitItem
---@param kind? kiln.Kind
function M.open(owner, item, kind)
  if item.kind ~= "commit_file" then
    return
  end
  if item.file.status == "D" then
    ui.notify(item.path .. " was deleted in this commit")
    return
  end
  M.show_file(owner, item.hash, item.commit.short, item.path, item.lnum, kind)
end

---Open `path` as it is in revision `rev`, in a read-only buffer. A buffer
---already open for it is filled again, since a revision such as a branch
---may have moved.
---@param owner kiln.View
---@param rev string
---@param label string short name of the revision for the buffer name
---@param path string
---@param lnum? integer
---@param kind? kiln.Kind
function M.show_file(owner, rev, label, path, lnum, kind)
  local name = ui.show_name(owner.repo.root, label, path)
  local origin = owner.origin_win
  async.run(function()
    local res = owner.repo:git({ "show", rev .. ":" .. path }, { read = true })
    if res.code ~= 0 then
      ui.notify(git.summary(res), vim.log.levels.ERROR)
      return
    end
    local buf = ui.buf_named(name)
    if not buf then
      buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, name)
      require("kiln.repo").mark(buf, owner.repo.root)
      -- :Kiln blame there blames the file at that revision.
      vim.b[buf].kiln_rev = rev
      vim.b[buf].kiln_path = path
      vim.bo[buf].bufhidden = "wipe"
      local ft = vim.filetype.match({ filename = path, buf = buf })
      if ft then
        vim.bo[buf].filetype = ft
      end
    end
    local text = res.stdout:gsub("\n$", "")
    -- Not readonly while it is filled again, which would warn W10.
    vim.bo[buf].readonly = false
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    vim.bo[buf].modified = false
    vim.bo[buf].modifiable = false
    vim.bo[buf].readonly = true
    ui.open_target({ buf = buf, lnum = lnum }, origin, kind)
  end)
end

return M
