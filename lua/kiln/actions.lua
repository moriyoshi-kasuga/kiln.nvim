-- Built-in actions. Each takes the same `ctx` that user functions receive,
-- so user mappings can call them, e.g. `require("kiln.actions").stage(ctx)`.
local mappings = require("kiln.mappings")
local place = require("kiln.place")
local ui = require("kiln.ui")

local M = {}

---@param ctx kiln.Ctx
---@param method string
local function call(ctx, method, ...)
  local view = ctx._view
  if type(view[method]) ~= "function" then
    ui.notify(("%q is not available in this view"):format(method), vim.log.levels.WARN)
    return
  end
  return view[method](view, ...)
end

---The branches on the lines of the range, in the branch view.
---@param ctx kiln.Ctx
---@return kiln.Branch[]
local function branches_in(ctx)
  local list = {}
  for lnum = ctx.range[1], ctx.range[2] do
    local n = ctx._view.nodes[lnum]
    if n and n.kind == "branch" then
      table.insert(list, n.branch)
    end
  end
  return list
end

---@param ctx kiln.Ctx
function M.stage(ctx)
  call(ctx, "apply", "stage", ctx)
end

---A callback for a rewrite of a commit of `view`: the cursor goes to the
---commit with the hash it gets, once the views are drawn again.
---@param view kiln.View
---@return fun(hash: string)
local function follow(view)
  return function(hash)
    view.next_cursor = function(v)
      return v:find_line(function(n)
        return n.kind == "commit" and n.commit.hash == hash
      end)
    end
    view.repo:refresh_views()
  end
end

---Take commits or parts of a commit in the range out of the history (see
---kiln.rewrite.take_out). Returns false when the range holds no commit.
---@param ctx kiln.Ctx
---@param mode "worktree"|"discard"
---@return boolean
local function take_out(ctx, mode)
  local view = ctx._view --[[@as kiln.CommitOwner]]
  if not view.diffs then
    return false
  end
  local picks = require("kiln.picks")
  local picked = picks.collect(view, ctx.range[1], ctx.range[2], ctx.mode, function(c)
    return c.stash == nil
  end)
  if #picked.entries == 0 and not picked.commit then
    return false
  end
  for _, item in ipairs(ctx._items) do
    if item.kind ~= "commit" and item.kind ~= "commit_file" then
      ui.notify("select either changes or commits", vim.log.levels.WARN)
      return true
    end
  end
  local rewrite = require("kiln.rewrite")
  if #picked.entries > 0 then
    if mode == "discard" then
      rewrite.drop(view.repo, picked.entries)
    elseif #picked.entries > 1 then
      ui.notify(("%s takes one commit at a time"):format(ui.key("unstage")), vim.log.levels.WARN)
    else
      rewrite.take_out(view.repo, picked.entries[1], nil, mode)
    end
  elseif picked.several then
    ui.notify("select parts of one commit", vim.log.levels.WARN)
  else
    local c = assert(picked.commit)
    local whole = picks.all_files(view, c, picked.picks)
    rewrite.take_out(view.repo, c, not whole and picked.picks or nil, mode, follow(view))
  end
  return true
end

---What `key` (u or x) does in a view without staging, for a line it cannot
---take.
---@param key string
---@param ctx kiln.Ctx
---@return string
local function commits_only(key, ctx)
  local msg = ("%s takes commits, or changes of a commit, out of the history here"):format(key)
  if ctx._view.name == "diff" then
    msg = msg .. ("; %s reverts changes of the range in the worktree"):format(ui.key("revert"))
  end
  return msg
end

---Unstage. On a commit, or files, hunks or lines of one, take them out of
---the commit and leave them in the worktree as unstaged changes.
---@param ctx kiln.Ctx
function M.unstage(ctx)
  if take_out(ctx, "worktree") then
    return
  elseif
    ctx
      ._view--[[@as table]]
      .apply
  then
    call(ctx, "apply", "unstage", ctx)
  else
    ui.notify(commits_only(ui.key("unstage"), ctx))
  end
end

---Throw away changes, after asking. Unstaged hunks / lines are reverted in
---the worktree, whole unstaged files are restored from the index, staged
---files are reset to HEAD in both the index and the worktree, untracked files
---are deleted. On commits they are dropped; on files, hunks or lines of a
---commit those are taken out of it. Branches are deleted as delete_branch
---deletes them.
---@param ctx kiln.Ctx
function M.discard(ctx)
  local branches = branches_in(ctx)
  if #branches > 0 then
    require("kiln.branch").delete(ctx._view.repo, branches)
  elseif take_out(ctx, "discard") then
    return
  elseif
    ctx
      ._view--[[@as table]]
      .apply
  then
    call(ctx, "apply", "discard", ctx)
  else
    ui.notify(commits_only(ui.key("discard"), ctx))
  end
end

---@param ctx kiln.Ctx
function M.expand(ctx)
  call(ctx, "expand", ctx)
end

---@param ctx kiln.Ctx
function M.collapse(ctx)
  call(ctx, "collapse", ctx)
end

---Expand what is closed and close what is open, each item of a selection on
---its own, as fugitive's = does.
---@param ctx kiln.Ctx
function M.toggle(ctx)
  local view = ctx._view --[[@as table]]
  if type(view.opens) ~= "function" then
    call(ctx, "toggle", ctx)
    return
  end
  local open, close = {}, {}
  for _, item in ipairs(ctx._items) do
    table.insert(view:opens(item) and open or close, item)
  end
  -- The same ctx with only some of the items.
  local function with(items)
    return setmetatable({ _items = items }, { __index = ctx })
  end
  if #close > 0 then
    view:collapse(with(close))
  end
  if #open > 0 then
    view:expand(with(open))
  end
end

local function is_hunk(n)
  return n.kind == "hunk" or n.hunk_header == true or n.run_start == true
end

local function is_file(n)
  return n.kind == "file" or n.kind == "commit_file" or n.kind == "range_file"
end

---Go to a hunk header and show the hunk whole. In visual mode the window
---scrolls only as far as the cursor goes, as with the motions of Vim.
---@param ctx kiln.Ctx
---@param dir 1|-1
---@param from integer
local function jump_hunk(ctx, dir, from)
  if ctx._view:jump(is_hunk, dir, from, ctx._count) and vim.fn.mode() == "n" then
    ctx._view:show_hunk()
  end
end

---Jump between hunk headers, [count] of them, from the cursor. In visual mode
---the selection extends to it (kiln.mappings).
---@param ctx kiln.Ctx
function M.next_hunk(ctx)
  jump_hunk(ctx, 1, ctx.range[2])
end

---@param ctx kiln.Ctx
function M.prev_hunk(ctx)
  jump_hunk(ctx, -1, ctx.range[1])
end

---@param ctx kiln.Ctx
function M.next_file(ctx)
  ctx._view:jump(is_file, 1, ctx.range[2], ctx._count)
end

---@param ctx kiln.Ctx
function M.prev_file(ctx)
  ctx._view:jump(is_file, -1, ctx.range[1], ctx._count)
end

local function is_section(n)
  return n.kind == "section"
end

---Jump between section headings (Unstaged, Staged and so on).
---@param ctx kiln.Ctx
function M.next_section(ctx)
  ctx._view:jump(is_section, 1, ctx.range[2], ctx._count)
end

---@param ctx kiln.Ctx
function M.prev_section(ctx)
  ctx._view:jump(is_section, -1, ctx.range[1], ctx._count)
end

---The last line of each section, in order: the last line with a node before
---the next heading.
---@param view kiln.View
---@return integer[]
local function section_ends(view)
  local ends, last = {}, vim.api.nvim_buf_line_count(view.buf)
  local current ---@type integer?
  for l = 1, last do
    local n = view.nodes[l]
    if n and is_section(n) then
      if current then
        table.insert(ends, current)
      end
      current = l
    elseif n and current then
      current = l
    end
  end
  if current then
    table.insert(ends, current)
  end
  return ends
end

---Jump to the end of the next (`dir` 1) or previous (`dir` -1) section, as
---`][` and `[]` do in fugitive.
---@param dir 1|-1
local function section_end(dir)
  return function(ctx)
    local view = ctx._view
    local win = view:win()
    if not win then
      return
    end
    local ends = section_ends(view)
    local l = dir == 1 and ctx.range[2] or ctx.range[1]
    for _ = 1, math.max(ctx._count or 0, 1) do
      local found
      for i = dir == 1 and 1 or #ends, dir == 1 and #ends or 1, dir do
        if (dir == 1 and ends[i] > l) or (dir == -1 and ends[i] < l) then
          found = ends[i]
          break
        end
      end
      if not found then
        break
      end
      l = found
    end
    vim.api.nvim_win_set_cursor(win, { l, 0 })
  end
end

M.next_section_end = section_end(1)
M.prev_section_end = section_end(-1)

---What identifies the file of a line across drawings, for a file line and
---the lines of its diff alike.
---@param n kiln.Node
---@return string?
local function file_key(n)
  if n.diff then
    return "d:" .. n.diff.path
  elseif n.commit and n.file then
    return "c:" .. n.commit.hash .. ":" .. n.file.path
  elseif n.file then
    return "s:" .. tostring(n.section) .. ":" .. n.file.path
  end
end

local function is_stop(n)
  return is_file(n) or is_hunk(n)
end

---Whether what the open file on line `l` holds is drawn below it: its hunks,
---a line such as "Binary file", or the files of a directory.
---@param view kiln.View
---@param l integer
---@return boolean
local function is_loaded(view, l)
  local n, below = view.nodes[l], view.nodes[l + 1]
  if not n or not below then
    return false
  elseif is_file(below) then
    local dir = n.file and n.file.path
    return dir ~= nil
      and vim.endswith(dir, "/")
      and below.file ~= nil
      and vim.startswith(below.file.path, dir)
  end
  return file_key(below) == file_key(n) and not vim.endswith(below.id, ":loading")
end

---Expand the file under the cursor and go to its first hunk, or go to the
---next file or hunk when it is open, as `i` does in fugitive. A directory goes
---to its first file, and a file without hunks keeps the cursor. Pressed again
---while the file still loads, it goes on from there once the file is drawn.
---@param ctx kiln.Ctx
function M.next_expand(ctx)
  local view = ctx._view
  local l = ctx.range[1]
  local n = view.nodes[l]
  if n and is_file(n) then
    local waiting = view.expanding
    if
      (view --[[@as table]]):opens(ctx._items[1])
    then
      local deadline = vim.uv.now() + 3000
      local state = { id = n.id, steps = 1 }
      function state.pick(v)
        local at = v:find_line(function(m)
          return m.id == n.id
        end)
        if at and is_loaded(v, at) then
          v.expanding = nil
          local steps = state.steps
          if not is_stop(v.nodes[at + 1]) then
            steps = steps - 1 -- no hunks: the first step is the file itself
          end
          for i = at + 1, vim.api.nvim_buf_line_count(v.buf) do
            if steps == 0 then
              break
            elseif v.nodes[i] and is_stop(v.nodes[i]) then
              at, steps = i, steps - 1
            end
          end
          return at, true
        elseif at and vim.uv.now() < deadline then
          -- Drawn again once it is loaded.
          v.next_cursor = state.pick
        else
          v.expanding = nil
        end
      end
      view.expanding = state
      view.next_cursor = state.pick
      call(ctx, "expand", ctx)
      return
    elseif
      waiting
      and waiting.id == n.id
      and waiting.pick == view.next_cursor
      and not is_loaded(view, l)
    then
      waiting.steps = waiting.steps + 1
      return
    end
  end
  if view:jump(is_stop, 1, l) then
    view:show_hunk()
  end
end

---Jump to the file or commit [count] of the first of `sections` the status
---view has, counting on through the others, or to its first one without a
---count, as the section keys of fugitive do.
---@param sections string[] keys of the sections of the status view
---@param title string for the message when there is none
local function jump_to(sections, title)
  return function(ctx)
    local view = ctx._view
    local win = view:win()
    if view.name ~= "status" or not win then
      return
    end
    local wanted = {}
    for _, s in ipairs(sections) do
      wanted[s] = true
    end
    local heading = view:find_line(function(n)
      return is_section(n) and wanted[n.section] == true
    end)
    if not heading then
      ui.notify(("no %s section"):format(title))
      return
    end
    local items = {}
    for l = heading, vim.api.nvim_buf_line_count(view.buf) do
      local n = view.nodes[l]
      if n and wanted[n.section] and (n.kind == "file" or n.kind == "commit") then
        table.insert(items, l)
      end
    end
    local target = items[math.max(ctx._count or 0, 1)] or items[#items] or heading
    vim.api.nvim_win_set_cursor(win, { target, 0 })
  end
end

M.jump_untracked =
  jump_to({ "unmerged", "untracked", "unstaged" }, "Unmerged, Untracked or Unstaged")
M.jump_unstaged = jump_to({ "unstaged" }, "Unstaged")
M.jump_staged = jump_to({ "staged" }, "Staged")
M.jump_unpushed = jump_to({ "unpushed" }, "Unpushed")
M.jump_unpulled = jump_to({ "unpulled" }, "Unpulled")

---On the + or - of a changed line, or the indent before it, search for the
---line with the other sign and the same text, as `*` and `#` do in fugitive;
---elsewhere the `*` or `#` of Vim.
---@param dir 1|-1
local function counterpart(dir)
  return function(ctx)
    local line = vim.api.nvim_get_current_line()
    local indent, sign, rest = line:match("^(%s*)([-+])(.*)$")
    local n = ctx._view.nodes[ctx.range[1]]
    local in_diff = n and n.hunk and not n.hunk_header and n.kind ~= "hunk"
    if in_diff and sign and vim.fn.col(".") <= #indent + 1 then
      local other = sign == "+" and "-" or "+"
      local pattern = "\\V\\^" .. vim.fn.escape(indent .. other .. rest, "\\") .. "\\$"
      vim.fn.setreg("/", pattern)
      vim.v.searchforward = dir == 1 and 1 or 0
      if not pcall(vim.cmd.normal, { "n", bang = true }) then
        ui.notify("no matching " .. other .. " line")
      end
      vim.v.hlsearch = 1
    else
      local count = (ctx._count or 0) > 0 and tostring(ctx._count) or ""
      vim.cmd("normal! " .. count .. (dir == 1 and "*" or "#"))
    end
  end
end

M.search_counterpart = counterpart(1)
M.search_counterpart_back = counterpart(-1)

---Open the status view of the same repository.
---@param ctx kiln.Ctx
function M.status_view(ctx)
  require("kiln").open({
    view = "status",
    root = ctx._view.repo.root,
    kind = require("kiln.config").options.view_switch.kind,
  })
end

---The branch under the cursor, in the branch view.
---@param ctx kiln.Ctx
---@return kiln.Branch?
local function branch_at(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  return n and n.branch
end

---The commits that the line under the cursor stands for together, such as a
---heading of commits. In a selection, the commits selected count instead.
---@param ctx kiln.Ctx
---@return kiln.CommitRange?
local function range_at(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  return ctx.range[1] == ctx.range[2] and n and n.range or nil
end

---Where to put the cursor in a log: on the commit of the line under the
---cursor.
---@param ctx kiln.Ctx
---@return kiln.LogFocus?
local function commit_focus(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  local c = n and n.commit
  return c and not c.stash and { hash = c.hash } or nil
end

---Open the log view of the same repository: of the file under the cursor,
---from HEAD or, when HEAD does not have the commit the file is listed at, from
---that commit; from the commit under the cursor, of the branch under the
---cursor, or of the commits of the heading under the cursor; else of HEAD.
---The cursor goes to the commit the key was pressed on. With lines of a diff
---or of the blame selected, the log of those lines.
---@param ctx kiln.Ctx
function M.log_view(ctx)
  local opts = {
    view = "log",
    root = ctx._view.repo.root,
    kind = ctx._kind or require("kiln.config").options.view_switch.kind,
  }
  local file = ctx.files[1]
  local n = ctx._view.nodes[ctx.range[1]]
  local b = branch_at(ctx)
  opts.focus = commit_focus(ctx)
  if ctx.mode == "v" then
    local lines = place.selected(ctx._view, ctx.range[1], ctx.range[2])
    if lines then
      require("kiln.views.log").open_lines(ctx._view.repo, lines, opts)
    end
    if lines ~= nil then
      return
    end
  end
  if n and n.kind == "blame" then
    -- The history of the file up to the commit of the line.
    opts.revs = n.commit and { n.commit.hash } or nil
    opts.paths = { n.path }
  elseif file then
    opts.paths = { file.path }
    -- The revision the file is listed at. The commits of a stash entry are
    -- no history of the file.
    local at = not (n and n.commit and n.commit.stash) and place.at(ctx._view, n)
    local rev = at and not place.is_worktree(at.new) and at.new.rev
    if rev then
      -- HEAD may not have the file, such as one of another branch: its log
      -- starts at the revision then.
      local win = vim.api.nvim_get_current_win()
      require("kiln.async").run(function()
        local res = ctx._view.repo:git(
          { "merge-base", "--is-ancestor", rev, "HEAD" },
          { read = true }
        )
        if res.code ~= 0 then
          opts.revs = { rev }
        end
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_set_current_win(win)
        end
        require("kiln").open(opts)
      end)
      return
    end
  elseif n and n.commit and not n.commit.stash then
    opts.revs = { n.commit.hash }
  elseif b then
    opts.revs = { b.rev }
  elseif range_at(ctx) then
    opts.revs = range_at(ctx).revs
  end
  require("kiln").open(opts)
end

---Open the log view of HEAD in the same repository, whatever is under the
---cursor, with the cursor on the same commit when HEAD has it.
---@param ctx kiln.Ctx
function M.log_view_head(ctx)
  require("kiln").open({
    view = "log",
    root = ctx._view.repo.root,
    kind = ctx._kind or require("kiln.config").options.view_switch.kind,
    focus = commit_focus(ctx),
  })
end

---Open the branch view of the same repository.
---@param ctx kiln.Ctx
function M.branch_view(ctx)
  require("kiln").open({
    view = "branch",
    root = ctx._view.repo.root,
    kind = require("kiln.config").options.view_switch.kind,
  })
end

---The file to show open in the diff view of a commit: the one under the
---cursor, or the one a log is limited to.
---@param ctx kiln.Ctx
---@param right? string hash of the commit on the right side, whose lines are those under the cursor
---@return kiln.DiffFocus?
local function diff_focus(ctx, right)
  local view = ctx._view
  local n = view.nodes[ctx.range[1]]
  local at = place.at(view, n)
  if n and at and n.commit then
    local same = n.commit.hash == right
    return {
      path = at.new.path,
      lnum = same and at.new.lnum or nil,
      removed = same and at.removed and at.old and at.old.lnum or nil,
    }
  end
  if view.name == "log" then
    local log = view --[[@as kiln.LogView]]
    -- By its name on the right side: that of HEAD without `right`.
    local path = right and log:file_in(right) or log:file()
    return path and { path = path }
  end
end

---@param ctx kiln.Ctx
---@param range string
---@param focus? kiln.DiffFocus
local function open_diff(ctx, range, focus)
  require("kiln").open({
    view = "diff",
    root = ctx._view.repo.root,
    kind = ctx._kind or require("kiln.config").options.view_switch.kind,
    range = range,
    focus = focus,
  })
end

-- Lines that stand for a commit, which a selection takes as a whole.
local COMMIT_KINDS = { commit = true, meta = true, blame = true }

---The commits on the lines of the range (in visual mode) or under the cursor,
---newest first as the views list them; nil after saying why when a stash
---entry is among them.
---@param ctx kiln.Ctx
---@param key string the key, for the message
---@return kiln.Commit[]?
local function commits_for_diff(ctx, key)
  local list = {}
  local seen = {}
  for lnum = ctx.range[1], ctx.range[2] do
    local n = ctx._view.nodes[lnum]
    local c = n and n.commit
    if
      c
      and not seen[c.hash]
      and (ctx.mode == "v" and COMMIT_KINDS[n.kind] or lnum == ctx.range[1])
    then
      seen[c.hash] = true
      table.insert(list, c)
    end
  end
  for _, c in ipairs(list) do
    if c.stash then
      ui.notify(
        ("%s does not take stash entries; %s shows what they hold"):format(key, ui.key("expand")),
        vim.log.levels.WARN
      )
      return nil
    end
  end
  if #list == 0 then
    ui.notify("no commit under the cursor")
    return nil
  end
  return list
end

---Open the diff view: of what the branch under the cursor changed since it
---left HEAD (`HEAD...<branch>`); of the commits of the heading under the
---cursor; of the commit under the cursor or the selected commits together
---(`<oldest>^..<newest>`), with the file under the cursor open.
---@param ctx kiln.Ctx
function M.diff_view(ctx)
  local b = branch_at(ctx)
  if b then
    open_diff(ctx, "HEAD..." .. b.rev)
    return
  end
  local range = range_at(ctx)
  if range and range.diff then
    open_diff(ctx, range.diff)
    return
  end
  local list = commits_for_diff(ctx, "gd")
  if not list then
    return
  end
  open_diff(ctx, list[#list].short .. "^.." .. list[1].short, diff_focus(ctx, list[1].hash))
end

---Open the diff view from the commit under the cursor, or the oldest of the
---selected commits, to HEAD, that commit included (`<commit>^..HEAD`).
---@param ctx kiln.Ctx
function M.diff_view_to_head(ctx)
  local list = commits_for_diff(ctx, "gD")
  if not list then
    return
  end
  open_diff(ctx, list[#list].short .. "^..HEAD", diff_focus(ctx))
end

-- Lines that stand for a commit as a whole, which <CR> opens as a diff.
local COMMIT_LINES = { commit = true, meta = true, head = true }

---Open what is under the cursor: a file, at the line under the cursor; a
---commit, or the commits of a heading, as the diff view of what they changed
---(as gd); a stash entry, by showing what it holds; a branch, as its log (as
---gl), and so commits without a diff to open.
---@param ctx kiln.Ctx
function M.open(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  if n and n.branch and not n.commit then
    M.log_view(ctx)
  elseif n and n.commit and COMMIT_LINES[n.kind] then
    if n.commit.stash then
      call(ctx, "expand", ctx)
    else
      M.diff_view(ctx)
    end
  elseif range_at(ctx) then
    if range_at(ctx).diff then
      M.diff_view(ctx)
    else
      M.log_view(ctx)
    end
  else
    call(ctx, "open", ctx)
  end
end

---@param kind kiln.Kind
local function open_in(kind)
  return function(ctx)
    ctx._kind = kind
    M.open(ctx)
  end
end

-- Open the file under the cursor in a window of each kind, instead of the
-- kind of `open_file`.
M.open_replace = open_in("replace")
M.open_split = open_in("split")
M.open_vsplit = open_in("vsplit")
M.open_tab = open_in("tab")
M.open_float = open_in("float")
M.open_previous = open_in("previous")

---Open the file under the cursor as it is in the worktree now, at the line
---under the cursor, whatever version of it the view lists.
---@param ctx kiln.Ctx
function M.open_worktree(ctx)
  place.open_worktree(ctx)
end

---Blame the file as it was before the change of the line under the cursor,
---in the blame view.
---@param ctx kiln.Ctx
function M.reblame(ctx)
  call(ctx, "reblame", ctx)
end

---@param ctx kiln.Ctx
function M.refresh(ctx)
  call(ctx, "refresh")
end

---@param ctx kiln.Ctx
function M.close(ctx)
  call(ctx, "close")
end

---@param ctx kiln.Ctx
function M.commit(ctx)
  require("kiln.commit").open(ctx._view.repo, { verbose = false })
end

---@param ctx kiln.Ctx
function M.commit_verbose(ctx)
  require("kiln.commit").open(ctx._view.repo, { verbose = true })
end

---Open the output of the git commands kiln ran in the repository of the view.
---@param ctx kiln.Ctx
function M.output(ctx)
  require("kiln.output").open(ctx._view.repo.root, require("kiln.config").kind_for("output"))
end

---Amend HEAD, with its message open for editing.
---@param ctx kiln.Ctx
function M.amend(ctx)
  require("kiln.commit").open(ctx._view.repo, { amend = true })
end

---Amend HEAD with the staged changes, keeping its message.
---@param ctx kiln.Ctx
function M.amend_no_edit(ctx)
  require("kiln.commit").open(ctx._view.repo, { amend = true, no_edit = true })
end

---Reword HEAD, leaving the staged changes out.
---@param ctx kiln.Ctx
function M.reword_head(ctx)
  require("kiln.commit").open(ctx._view.repo, { amend = true, only = true })
end

---Refuse stash entries among `commits` for an operation on commits.
---@param commits kiln.Commit[]
---@return boolean ok
local function no_stash(commits)
  for _, c in ipairs(commits) do
    if c.stash then
      ui.notify(
        ("%s is a stash entry; %s applies it and %s pops it"):format(
          c.stash,
          ui.key("stash_apply"),
          ui.key("stash_pop")
        ),
        vim.log.levels.WARN
      )
      return false
    end
  end
  return true
end

---The commit under the cursor for a key that folds into it, refusing a
---stash entry.
---@param ctx kiln.Ctx
---@return kiln.Commit?
local function fold_target(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  if not (n and n.commit) then
    ui.notify("no commit under the cursor")
  elseif no_stash({ n.commit }) then
    return n.commit
  end
end

---Fold the staged changes into the commit under the cursor, rebasing the
---commits after it. A rebase that stops on a conflict is left for the user.
---@param ctx kiln.Ctx
function M.instant_fixup(ctx)
  local c = fold_target(ctx)
  if c then
    require("kiln.rewrite").amend(ctx._view.repo, c, follow(ctx._view))
  end
end

---Fold the staged changes into the commit under the cursor as a squash,
---with the joined messages open for editing.
---@param ctx kiln.Ctx
function M.instant_squash(ctx)
  local c = fold_target(ctx)
  if c then
    require("kiln.rewrite").squash(ctx._view.repo, c, follow(ctx._view))
  end
end

---A commit for the commit under the cursor, of `kind` (see kiln.rewrite.fixup).
---@param kind "fixup"|"squash"
local function marked_commit(kind)
  return function(ctx)
    local c = fold_target(ctx)
    if c then
      require("kiln.rewrite").fixup(ctx._view.repo, c, kind)
    end
  end
end

---Create a fixup! commit for the commit under the cursor from the staged changes.
M.commit_fixup = marked_commit("fixup")
---Create a squash! commit for the commit under the cursor from the staged changes.
M.commit_squash = marked_commit("squash")

---Copy the full hash of the commit under the cursor (the name of the branch
---under the cursor in the branch view) into the register given to the mapping
---(`"+yc`), or the unnamed register.
---@param ctx kiln.Ctx
function M.yank_rev(ctx)
  local b = branch_at(ctx)
  if b then
    vim.fn.setreg(ctx._register or vim.v.register, b.name)
    ui.notify("copied " .. b.name)
    return
  end
  local n = ctx._view.nodes[ctx.range[1]]
  local c = n and n.commit
  if not c then
    ui.notify("no commit under the cursor")
    return
  end
  vim.fn.setreg(ctx._register or vim.v.register, c.hash)
  ui.notify("copied " .. c.short)
end

---Copy the full hash of HEAD into the register given to the mapping,
---whatever is under the cursor.
---@param ctx kiln.Ctx
function M.yank_rev_head(ctx)
  local register = ctx._register or vim.v.register
  local repo = ctx._view.repo
  require("kiln.async").run(function()
    local res = repo:git({ "rev-parse", "-q", "--verify", "HEAD" }, { read = true })
    local hash = vim.trim(res.stdout)
    if hash == "" then
      ui.notify("no commit at HEAD")
      return
    end
    vim.fn.setreg(register, hash)
    ui.notify("copied " .. hash:sub(1, 7))
  end)
end

---The commit under the cursor, in the log or a commit section of the status.
---@param ctx kiln.Ctx
---@return kiln.Commit?
local function commit_at(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  if n and n.commit then
    return n.commit
  end
  ui.notify("no commit under the cursor")
end

---The commits whose lines are in the range, or the commit under the cursor.
---@param ctx kiln.Ctx
---@return kiln.Commit[]?
local function commits_in(ctx)
  local list, seen = {}, {}
  for lnum = ctx.range[1], ctx.range[2] do
    local n = ctx._view.nodes[lnum]
    if n and n.commit and COMMIT_KINDS[n.kind] and not seen[n.commit.hash] then
      seen[n.commit.hash] = true
      table.insert(list, n.commit)
    end
  end
  if #list > 0 then
    return list
  end
  local c = commit_at(ctx)
  return c and { c } or nil
end

---The commits on the lines of the mapping's range, oldest first.
---@param ctx kiln.Ctx
---@return kiln.Commit[]
local function commits_in_range(ctx)
  local list, seen = {}, {}
  for l = ctx.range[2], ctx.range[1], -1 do
    local n = ctx._view.nodes[l]
    local c = n and n.commit
    if c and not seen[c.hash] then
      seen[c.hash] = true
      table.insert(list, c)
    end
  end
  return list
end

---Run `fn(repo, commit, ...)` from kiln.ops on the commit under the cursor.
---@param name string
local function on_commit(name)
  return function(ctx)
    -- On a branch line, the commit at its tip, named after the branch.
    local b = branch_at(ctx)
    if b then
      require("kiln.ops")[name](
        ctx._view.repo,
        { hash = b.hash, short = b.name, subject = b.subject }
      )
      return
    end
    local c = commit_at(ctx)
    if c and no_stash({ c }) then
      require("kiln.ops")[name](ctx._view.repo, c)
    end
  end
end

---Parts of one commit (files, hunks or lines) in the range, when the range
---holds no commit line. Warns and returns false for parts of several commits.
---@param ctx kiln.Ctx
---@return kiln.Picked|false|nil
local function commit_parts(ctx)
  local view = ctx._view --[[@as kiln.CommitOwner]]
  if not view.diffs then
    return nil
  end
  local picked = require("kiln.picks").collect(view, ctx.range[1], ctx.range[2], ctx.mode)
  if #picked.entries > 0 or not picked.commit then
    return nil
  end
  if picked.several then
    ui.notify("select parts of one commit", vim.log.levels.WARN)
    return false
  end
  return picked
end

---In the diff view, apply the files, hunks or lines of the range under the
---cursor or selected to the worktree, or their reverse.
---@param ctx kiln.Ctx
---@param revert boolean
---@return boolean handled
local function range_parts(ctx, revert)
  local view = ctx._view
  if view.name ~= "diff" then
    return false
  end
  local parts = view--[[@as kiln.DiffView]]:parts(ctx)
  if not parts then
    return false
  end
  require("kiln.ops").apply_range_parts(
    view.repo,
    parts.from,
    parts.to,
    parts.label,
    parts.picks,
    revert
  )
  return true
end

---Revert the commits under the cursor or selected, newest first: with
---`no_commit` into the index and the worktree, otherwise as commits whose
---messages open for editing.
---@param ctx kiln.Ctx
---@param no_commit boolean
local function revert_commits(ctx, no_commit)
  local list = commits_in_range(ctx)
  if #list == 0 then
    ui.notify("no commit under the cursor")
  elseif no_stash(list) then
    require("kiln.ops").revert(ctx._view.repo, list, no_commit)
  end
end

---Revert the commits under the cursor or selected, newest first, or with
---`no_commit` into the index and the worktree only. On files, hunks or
---lines of a commit or of the diff view, revert only those in the worktree.
---@param no_commit boolean
local function revert(no_commit)
  return function(ctx)
    if range_parts(ctx, true) then
      return
    end
    local parts = commit_parts(ctx)
    if parts then
      require("kiln.ops").apply_parts(ctx._view.repo, assert(parts.commit), parts.picks, true)
    elseif parts == nil then
      revert_commits(ctx, no_commit)
    end
  end
end

---Revert the commit under the cursor, or the selected commits newest first
---(each message opens for editing).
M.revert = revert(false)
---The same without committing (`git revert --no-commit`).
M.revert_no_commit = revert(true)

---Check out the commit under the cursor (detached HEAD).
M.checkout_commit = on_commit("checkout")
---Reset the current branch to the commit under the cursor, asking for the mode.
M.reset = on_commit("reset")
---Run `fn(repo, commit)` from kiln.rewrite on the commit under the cursor.
---@param name string
local function rewrite_commit(name)
  return function(ctx)
    local c = commit_at(ctx)
    if c then
      require("kiln.rewrite")[name](ctx._view.repo, c)
    end
  end
end

---Interactive rebase from the commit under the cursor, with the todo list open.
M.rebase_interactive = rewrite_commit("interactive")
---Reword the commit under the cursor: its message opens for editing.
---@param ctx kiln.Ctx
function M.rebase_reword(ctx)
  local c = commit_at(ctx)
  if c then
    require("kiln.rewrite").reword(ctx._view.repo, c, follow(ctx._view))
  end
end
---Rebase up to the commit under the cursor and stop there for editing it.
M.rebase_edit = rewrite_commit("edit")

---Interactive rebase onto the upstream of the current branch.
---@param ctx kiln.Ctx
function M.rebase_upstream(ctx)
  require("kiln.rewrite").interactive_onto(ctx._view.repo, "@{upstream}")
end

---Interactive rebase onto where the current branch is pushed.
---@param ctx kiln.Ctx
function M.rebase_push(ctx)
  require("kiln.rewrite").interactive_onto(ctx._view.repo, "@{push}")
end

---Edit the todo list of the rebase in progress.
---@param ctx kiln.Ctx
function M.rebase_edit_todo(ctx)
  local repo = ctx._view.repo
  if require("kiln.gitcmd").idle(repo) then
    require("kiln.gitcmd").run(repo, { "rebase", "--edit-todo" })
  end
end

---Drop the commit under the cursor, or the selected commits, after asking.
---@param ctx kiln.Ctx
function M.rebase_drop(ctx)
  local list = commits_in(ctx)
  if list then
    require("kiln.rewrite").drop(ctx._view.repo, list)
  end
end

---Fold commits into the commit under the cursor, or the oldest selected: the
---other selected commits, or with none the fixup! (squash! with `squash`)
---commits for it. `squash` joins their messages in a buffer, otherwise the
---commit keeps its own.
---@param squash boolean
local function fold_into(squash)
  return function(ctx)
    local list = commits_in(ctx)
    if list then
      require("kiln.rewrite").fold_into(ctx._view.repo, list, squash, follow(ctx._view))
    end
  end
end

M.rebase_fixup = fold_into(false)
M.rebase_squash = fold_into(true)

---Move the commit under the cursor, or the selected commits, one step down
---(older) or up (newer); the cursor follows.
---@param dir 1|-1
local function move(dir)
  return function(ctx)
    local list = commits_in(ctx)
    if not list then
      return
    end
    local view = ctx._view
    require("kiln.rewrite").move(view.repo, list, dir, list[1], follow(view))
  end
end

M.rebase_move_down = move(1)
M.rebase_move_up = move(-1)

---Stash the tracked changes.
---@param ctx kiln.Ctx
function M.stash(ctx)
  require("kiln.ops").stash_push(ctx._view.repo, "all")
end

---Stash the tracked changes and the untracked files.
---@param ctx kiln.Ctx
function M.stash_include_untracked(ctx)
  require("kiln.ops").stash_push(ctx._view.repo, "untracked")
end

---Stash the worktree changes, keeping the index.
---@param ctx kiln.Ctx
function M.stash_keep_index(ctx)
  require("kiln.ops").stash_push(ctx._view.repo, "worktree")
end

---Stash the staged changes only.
---@param ctx kiln.Ctx
function M.stash_staged(ctx)
  require("kiln.ops").stash_push(ctx._view.repo, "index")
end

---Run `what` on the stash entries in the range; away from a stash entry,
---nothing. Apply also takes part of one entry, picked from its expanded
---files and diffs as staging does (see kiln.picks).
---@param what "apply"|"pop"|"drop"
local function on_stash(what)
  return function(ctx)
    local view = ctx._view --[[@as kiln.CommitOwner]]
    local picked = view.diffs
        and require("kiln.picks").collect(view, ctx.range[1], ctx.range[2], ctx.mode, function(c)
          return c.stash ~= nil
        end)
      or { picks = {}, entries = {}, several = false }
    local ops = require("kiln.ops")
    if #picked.entries > 0 then
      local stashes = {}
      for _, c in ipairs(picked.entries) do
        table.insert(stashes, { stash = c.stash, hash = c.hash })
      end
      ops.stash_use(view.repo, what, stashes)
    elseif picked.several then
      ui.notify("select parts of one stash entry", vim.log.levels.WARN)
    elseif picked.commit then
      if what ~= "apply" then
        ui.notify(
          ("%s works on whole stash entries; %s also takes files, hunks and lines"):format(
            ui.key("stash_" .. what),
            ui.key("stash_apply")
          ),
          vim.log.levels.WARN
        )
      else
        ops.apply_parts(view.repo, picked.commit, picked.picks)
      end
    else
      -- Never the latest entry by default: the key says which one.
      ui.notify(
        ctx.mode == "n" and "no stash entry under the cursor" or "no stash entry in the selection",
        vim.log.levels.WARN
      )
    end
  end
end

M.stash_apply = on_stash("apply")
M.stash_pop = on_stash("pop")
M.stash_drop = on_stash("drop")

---Continue the rebase, cherry-pick, revert or merge in progress.
---@param ctx kiln.Ctx
M["continue"] = function(ctx)
  require("kiln.ops").step(ctx._view.repo, "continue")
end

---Skip the current commit of the rebase, cherry-pick or revert in progress.
---@param ctx kiln.Ctx
function M.skip(ctx)
  require("kiln.ops").step(ctx._view.repo, "skip")
end

---Abort the rebase, cherry-pick, revert or merge in progress.
---@param ctx kiln.Ctx
function M.abort(ctx)
  require("kiln.ops").step(ctx._view.repo, "abort")
end

---Cherry-pick the commit under the cursor, or the selected commits. On
---files, hunks or lines of a commit, apply only those to the worktree.
---@param ctx kiln.Ctx
function M.cherry_pick(ctx)
  if range_parts(ctx, false) then
    return
  end
  local parts = commit_parts(ctx)
  if parts then
    require("kiln.ops").apply_parts(ctx._view.repo, assert(parts.commit), parts.picks)
    return
  elseif parts == false then
    return
  end
  local list = commits_in_range(ctx)
  local b = branch_at(ctx)
  if #list == 0 and b then
    ui.notify(
      ("%s takes commits; %s lists the commits only %s has"):format(
        ui.key("cherry_pick"),
        ui.key("expand"),
        b.name
      )
    )
  elseif #list == 0 then
    ui.notify("no commit under the cursor")
  elseif no_stash(list) then
    require("kiln.ops").cherry_pick(ctx._view.repo, list)
  end
end

---Switch to the branch under the cursor; elsewhere pick the branch.
---@param ctx kiln.Ctx
function M.switch_branch(ctx)
  local b = branch_at(ctx)
  if b then
    require("kiln.branch").switch(ctx._view.repo, b)
  else
    require("kiln.branch").select_switch(ctx._view.repo)
  end
end

---Pick the branch to switch to, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.switch_branch_pick(ctx)
  require("kiln.branch").select_switch(ctx._view.repo)
end

---Create a branch at the branch or commit under the cursor (HEAD elsewhere)
---and switch to it.
---@param ctx kiln.Ctx
function M.create_branch(ctx)
  local b = branch_at(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  local c = n and n.commit
  local start
  if b then
    start = { rev = b.rev, label = b.name }
  elseif c and not c.stash then
    -- A stash entry is no place to start a branch from.
    start = { rev = c.hash, label = c.short .. " " .. c.subject }
  end
  require("kiln.branch").create(ctx._view.repo, start)
end

---Create a branch at HEAD and switch to it, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.create_branch_head(ctx)
  require("kiln.branch").create(ctx._view.repo, nil)
end

---Merge the branch under the cursor into the current one; elsewhere pick the
---branch to merge.
---@param ctx kiln.Ctx
function M.merge(ctx)
  local b = branch_at(ctx)
  if b then
    require("kiln.branch").merge(ctx._view.repo, b)
  else
    require("kiln.branch").select_merge(ctx._view.repo)
  end
end

---Pick the branch to merge into the current one, whatever is under the
---cursor.
---@param ctx kiln.Ctx
function M.merge_pick(ctx)
  require("kiln.branch").select_merge(ctx._view.repo)
end

---Rename the local branch under the cursor (the current branch elsewhere).
---@param ctx kiln.Ctx
function M.rename_branch(ctx)
  require("kiln.branch").rename(ctx._view.repo, branch_at(ctx))
end

---Rename the current branch, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.rename_branch_current(ctx)
  require("kiln.branch").rename(ctx._view.repo, nil)
end

---Delete the branches under the cursor or selected (remote ones on their
---remote), after one question (see kiln.branch.delete). Elsewhere pick the
---branch to delete.
---@param ctx kiln.Ctx
function M.delete_branch(ctx)
  local list = branches_in(ctx)
  if #list > 0 then
    require("kiln.branch").delete(ctx._view.repo, list)
  else
    require("kiln.branch").select_delete(ctx._view.repo)
  end
end

---Pick the branch to delete, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.delete_branch_pick(ctx)
  require("kiln.branch").select_delete(ctx._view.repo)
end

---Rebase the current branch onto the branch under the cursor; elsewhere pick
---the branch.
---
---Named rebase, not rebase_onto: it runs `git rebase <branch>`, and
---"onto" would suggest `git rebase --onto`, which moves a range of commits
---onto another base and is a different command. The other rebase_* actions
---act on the commit under the cursor instead.
---@param ctx kiln.Ctx
function M.rebase(ctx)
  local b = branch_at(ctx)
  if b then
    require("kiln.branch").rebase(ctx._view.repo, b)
  else
    require("kiln.branch").select_rebase(ctx._view.repo)
  end
end

---Pick the branch to rebase the current one onto, whatever is under the
---cursor.
---@param ctx kiln.Ctx
function M.rebase_pick(ctx)
  require("kiln.branch").select_rebase(ctx._view.repo)
end

---Fast-forward the local branch under the cursor (the current branch
---elsewhere) to its upstream.
---@param ctx kiln.Ctx
function M.fast_forward(ctx)
  require("kiln.branch").fast_forward(ctx._view.repo, branch_at(ctx))
end

---Fast-forward the current branch to its upstream, whatever is under the
---cursor.
---@param ctx kiln.Ctx
function M.fast_forward_current(ctx)
  require("kiln.branch").fast_forward(ctx._view.repo, nil)
end

---Pick the upstream of the local branch under the cursor (the current branch
---elsewhere).
---@param ctx kiln.Ctx
function M.set_upstream(ctx)
  require("kiln.branch").set_upstream(ctx._view.repo, branch_at(ctx))
end

---Pick the upstream of the current branch, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.set_upstream_current(ctx)
  require("kiln.branch").set_upstream(ctx._view.repo, nil)
end

---Copy the path of the file under the cursor, relative to the root of the
---repository, into the register given to the mapping.
---@param ctx kiln.Ctx
function M.yank_path(ctx)
  local n = ctx._view.nodes[ctx.range[1]]
  local path = n and (n.diff and n.diff.path or n.file and n.file.path or n.path)
  if not path then
    ui.notify("no file under the cursor")
    return
  end
  vim.fn.setreg(ctx._register or vim.v.register, path)
  ui.notify("copied " .. path)
end

---Open the exclude file of the repository with the untracked files under the
---cursor or selected added to it, not written yet; with a count, the
---.gitignore at the root.
---@param ctx kiln.Ctx
function M.ignore(ctx)
  require("kiln.ignore").add(ctx)
end

---Open the exclude file of the repository, or with a count the .gitignore at
---the root, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.ignore_edit(ctx)
  require("kiln.ignore").edit(ctx)
end

---`arg` quoted for `:Kiln git` when it holds anything but the characters of
---ordinary paths and revisions.
---@param arg string
---@return string
local function cmdline_quote(arg)
  if arg:match("^[%w%-%._/@{}^~:+,=]+$") then
    return arg
  end
  return "'" .. arg:gsub("'", [['\'']]) .. "'"
end

---Start `:Kiln git` on the command line with what is under the cursor or
---selected: the files, else the commits, else the branches. The cursor waits
---after `git ` for the command.
---@param ctx kiln.Ctx
function M.git_cmdline(ctx)
  local args, seen = {}, {}
  local function add(arg)
    if not seen[arg] then
      seen[arg] = true
      table.insert(args, cmdline_quote(arg))
    end
  end
  for _, f in ipairs(ctx.files) do
    add(f.path)
  end
  if #args == 0 then
    -- Oldest first, as ctx.commits; a stash entry by its selector.
    for lnum = ctx.range[2], ctx.range[1], -1 do
      local n = ctx._view.nodes[lnum]
      local c = n and n.commit
      if c then
        add(c.stash or c.short)
      end
    end
  end
  if #args == 0 then
    for lnum = ctx.range[1], ctx.range[2] do
      local n = ctx._view.nodes[lnum]
      local b = n and n.kind == "branch" and n.branch
      if b then
        add(b.rev)
      end
    end
  end
  local keys = ":\21Kiln git "
  if #args > 0 then
    local move = vim.keycode("<Home>" .. ("<Right>"):rep(#"Kiln git "))
    keys = keys .. " " .. table.concat(args, " ") .. move
  end
  vim.api.nvim_feedkeys(keys, "n", false)
end

---Show the sides of the file under the cursor side by side in Neovim's diff
---mode, in a new tab: index and worktree for an unstaged file, HEAD and index
---for a staged one, ours, worktree and theirs for an unmerged one, the parent
---and the commit for a file of a commit, and the two sides of the range in the
---diff view (the worktree for HEAD).
---@param ctx kiln.Ctx
function M.diff_split(ctx)
  local view = ctx._view
  local n = view.nodes[ctx.range[1]]
  local at = place.at(view, n)
  if n and n.kind == "blame" and not n.commit then
    (view --[[@as kiln.BlameView]]):diff_split(n)
    return
  end
  if not n or not at then
    ui.notify("no file under the cursor")
    return
  end
  local section = not n.commit and n.section
  if section == "unmerged" then
    -- On a line of a conflict, the worktree opens at that line, as <CR>
    -- opens it.
    require("kiln.diffsplit").open_conflict(view.repo, at.new.path, at.new.lnum)
    return
  end
  if not at.old then
    ui.notify(
      ("%s shows unstaged, staged and unmerged files; %s has no other side here"):format(
        ui.key("diff_split"),
        at.new.path
      )
    )
    return
  end
  local function side(p)
    -- The index is a side of its own, which can be edited.
    if p.rev == nil or (n.diff and p == at.new and place.is_worktree(p)) then
      return { worktree = true, path = p.path }
    end
    return { rev = p.rev, label = p.label, path = p.path }
  end
  local right = side(at.new)
  -- On a diff line, the right side opens at that line, as <CR> opens it.
  local lnum = n.hunk and at.new.lnum ---@type integer|fun(): integer?|nil
  if lnum and right.worktree then
    lnum = function()
      return place.worktree_lnum(view.repo, at.new)
    end
  end
  require("kiln.diffsplit").open(view.repo, side(at.old), right, lnum or nil)
end

---Open the file under the cursor with its blame beside it, in a window of
---`view_switch.kind`, or in place of the blame whose right side the view is
---in: the file of a commit at that commit, the file of the diff view on its
---right side, the file of the status in the worktree. A removed line is
---blamed on the side it was removed from: the parent of the commit, the left
---side of the range, or HEAD.
---@param ctx kiln.Ctx
---@param flags? string[] options of git blame; those of the blame it opens in by default
function M.blame(ctx, flags)
  local view = ctx._view
  local repo = view.repo
  local blame = require("kiln.views.blame")
  local n = view.nodes[ctx.range[1]]
  local at = place.at(view, n)
  if not n or not at or (n.file and n.file.children) then
    ui.notify("no file under the cursor")
    return
  end
  local side = (at.removed or at.deleted) and at.old or at.new
  local target = { rev = side.rev, path = side.path, flags = flags } ---@type kiln.BlameTarget
  local lnum = side.lnum ---@type integer|fun(): integer?|nil
  if side == at.new and place.is_worktree(side) then
    -- As <CR> opens it: the file in the worktree, at where the line is now.
    target.rev = nil
    lnum = function()
      return place.worktree_lnum(repo, side)
    end
  elseif side.rev == "" then
    -- The line was removed from the index, where staged changes may have
    -- moved it from where it is in HEAD.
    target.rev, target.path = "HEAD", n.file.entry.orig_path or side.path
    lnum = side.lnum
      and function()
        local args = { "--cached", "--", target.path, side.path }
        return blame.before_change(repo, args, side.lnum --[[@as integer]])
      end
  end
  local kind = ctx._kind or require("kiln.config").options.view_switch.kind
  if kind == false then
    kind = require("kiln.config").options.kind
  end
  blame.open_file(repo, target, lnum, kind)
end

---Stop the git commands kiln runs in the repository of the view.
---@param ctx kiln.Ctx
function M.stop(ctx)
  require("kiln.gitcmd").stop(ctx._view.repo)
end

---Fetch every remote (with --prune).
---@param ctx kiln.Ctx
function M.fetch(ctx)
  require("kiln.ops").fetch(ctx._view.repo)
end

---Pull into the current branch.
---@param ctx kiln.Ctx
function M.pull(ctx)
  require("kiln.ops").pull(ctx._view.repo)
end

---In the log view, list only the commits whose message matches what is
---typed; nothing lists every commit again.
---@param ctx kiln.Ctx
function M.log_search(ctx)
  local log = ctx._view --[[@as kiln.LogView]]
  vim.ui.input({ prompt = "Search commit messages: ", default = log.search }, function(text)
    if text == nil then
      return
    end
    log:set_search(vim.trim(text) ~= "" and text or nil)
  end)
end

---Push the current branch, or the local branch under the cursor in the
---branch view.
---@param ctx kiln.Ctx
function M.push(ctx)
  require("kiln.ops").push(ctx._view.repo, false, branch_at(ctx))
end

---Push the current branch, or the branch under the cursor, with
---force-with-lease.
---@param ctx kiln.Ctx
function M.push_force(ctx)
  require("kiln.ops").push(ctx._view.repo, true, branch_at(ctx))
end

---Push the current branch, whatever is under the cursor.
---@param ctx kiln.Ctx
function M.push_current(ctx)
  require("kiln.ops").push(ctx._view.repo, false, nil)
end

---Push the current branch with force-with-lease, whatever is under the
---cursor.
---@param ctx kiln.Ctx
function M.push_force_current(ctx)
  require("kiln.ops").push(ctx._view.repo, true, nil)
end

---Show the mappings that are actually active in the current view, grouped
---the way the keys are laid out.
---@param _ kiln.Ctx
function M.help(_)
  local view = vim.b.kiln_view
  local groups = mappings.groups(view)
  local width = 0
  for _, g in ipairs(groups) do
    for _, m in ipairs(g.mappings) do
      width = math.max(width, #m.lhs)
    end
  end
  local lines, hls = {}, {}
  for _, g in ipairs(groups) do
    if #lines > 0 then
      table.insert(lines, "")
    end
    table.insert(lines, " " .. g.title)
    table.insert(hls, { #lines - 1, 1, 1 + #g.title, "KilnSection" })
    -- Most commands act on the line under the cursor; tell the ones that also
    -- take a visual selection. Moving and opening work in both anyway.
    local plain = g.title == "Move" or g.title == "Open" or g.title == "Views"
    for _, m in ipairs(g.mappings) do
      local mode = ""
      if m.modes == "x" then
        mode = "  (visual only)"
      elseif m.modes == "nx" and not plain then
        mode = "  (also visual)"
      end
      table.insert(lines, ("   %-" .. width .. "s  %s%s"):format(m.lhs, m.desc, mode))
      table.insert(hls, { #lines - 1, 3, 3 + #m.lhs, "KilnHelpKey" })
    end
  end
  if #lines == 0 then
    lines = { " (no mappings)" }
  end
  ui.show_float("kiln " .. view .. " mappings", lines, hls)
end

return M
