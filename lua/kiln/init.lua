local config = require("kiln.config")

local M = {}

local did_setup = false

---@param opts? kiln.Config see :help kiln-config
function M.setup(opts)
  config.setup(opts)
  require("kiln.ui").setup_highlights()
  did_setup = true
end

---Refuse to start with a git older than kiln supports.
---@return boolean ok
local function check_git()
  local err = require("kiln.git").check_version()
  if err then
    vim.notify("kiln: " .. err, vim.log.levels.ERROR)
    return false
  end
  return true
end

---@class kiln.OpenOpts
---@field view? "status"|"log"|"branch"|"diff"|"diffsplit"|"blame"|"commit"|"output"
---@field kind? kiln.Kind
---@field verbose? boolean commit only
---@field root? string repository root; detected from the current buffer when omitted
---@field range? string diff only: "A...B", "A..B" or "A" (A...HEAD)
---@field revs? string[] log only: the revisions to list (HEAD when omitted), and options
---  of git log such as --all
---@field paths? string[] log only: the paths to limit it to, relative to the root or absolute
---@field lines? { [1]: integer, [2]: integer } log only: the first and the last of the lines of
---  the file of the current buffer to list the commits of
---@field rev? string diffsplit only: the revision to compare the file with (the index when
---  omitted); blame only: the commit to blame the file at (the worktree when omitted)
---@field flags? string[] blame only: options of git blame, such as -w
---@field focus? kiln.DiffFocus|kiln.LogFocus|kiln.StatusFocus internal, diff, log and status
---  only: where to put the cursor

---The path `p`, absolute or relative to `root`, made relative to `root`: "."
---for the root itself, and still absolute when it is outside.
---@param root string
---@param p string
---@return string
local function relative(root, p)
  -- The root has symlinks resolved, so resolve them in the directories of the
  -- path too, but not in its last part: a tracked symlink is a file of its
  -- own, with a history of its own.
  p = vim.fs.normalize(p)
  if vim.startswith(p, "/") then
    local dir = vim.uv.fs_realpath(vim.fs.dirname(p))
    if vim.uv.fs_realpath(p) == root then
      p = root
    elseif dir then
      p = dir .. "/" .. vim.fs.basename(p)
    end
  end
  if vim.startswith(p, root .. "/") then
    p = p:sub(#root + 2)
  elseif p == root then
    p = "."
  end
  return (p:gsub("/$", ""))
end

---Run the action of the key `key` on the file under the cursor when the
---current buffer is a view, which is no file itself.
---@param repo kiln.Repo
---@param opts kiln.OpenOpts
---@param key string
---@param action fun(ctx: kiln.Ctx, flags?: string[])
---@return boolean in_view
local function in_view(repo, opts, key, action)
  local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
  if not view or view.repo ~= repo then
    return false
  end
  if opts.rev then
    vim.notify(
      ("kiln: in a view, %s takes no revision: it acts on the line under the cursor"):format(key),
      vim.log.levels.ERROR
    )
    return true
  end
  local lnum = vim.fn.line(".")
  action(view:ctx("n", lnum, lnum), opts.flags)
  return true
end

---Open the log of the lines `opts.lines` of the current buffer: of its file,
---or in a view, of what they stand for, as `gl` on a selection does.
---@param repo kiln.Repo
---@param opts kiln.OpenOpts
local function open_lines(repo, opts)
  local function refuse(why)
    vim.notify("kiln: " .. why, vim.log.levels.ERROR)
  end
  if #(opts.paths or {}) > 0 then
    refuse("the log of a range of lines is of the current file and takes no paths")
    return
  end
  local l1, l2 = opts.lines[1], opts.lines[2]
  local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
  if view and view.repo == repo then
    if #(opts.revs or {}) > 0 then
      refuse("in a view, the log of a range of lines takes no revisions")
      return
    end
    local ctx = view:ctx("v", l1, l2)
    ctx._kind = opts.kind
    require("kiln.actions").log_view(ctx)
    return
  end
  if vim.b.kiln_stage then
    refuse("a side of a conflict has no log of its lines; take them in the worktree")
    return
  end
  local lines ---@type kiln.Lines
  if vim.b.kiln_path then
    -- A side of the index has no revision of its own.
    lines = { path = vim.b.kiln_path, rev = vim.b.kiln_rev or "", first = l1, last = l2 }
  else
    local file = require("kiln.repo").current_file()
    local path = file and relative(repo.root, file)
    if not path or path == "." or vim.startswith(path, "/") then
      refuse("the log of a range of lines needs a file of the repository")
      return
    end
    local first, last = require("kiln.place").written(0, l1, l2)
    if not first or not last then
      vim.notify("kiln: the lines are not committed yet")
      return
    end
    lines = { path = path, first = first, last = last }
  end
  require("kiln.views.log").open_lines(repo, lines, { revs = opts.revs, kind = opts.kind })
end

---@param opts? kiln.OpenOpts
function M.open(opts)
  if not did_setup then
    M.setup()
  end
  opts = opts or {}
  local view = opts.view or "status"
  if opts.kind and not vim.list_contains(config.KINDS, opts.kind) then
    vim.notify("kiln: unknown kind " .. opts.kind, vim.log.levels.ERROR)
    return
  end
  if not check_git() then
    return
  end
  local repo_mod = require("kiln.repo")
  local root, err = repo_mod.resolve(opts.root)
  if not root then
    vim.notify("kiln: " .. err, vim.log.levels.ERROR)
    return
  end
  local repo = repo_mod.get(root)

  if view == "output" then
    require("kiln.output").open(root, opts.kind or config.kind_for("output"))
    return
  end
  if view == "commit" then
    require("kiln.commit").open(repo, { verbose = opts.verbose, kind = opts.kind })
    return
  end
  if view == "diffsplit" then
    if opts.kind then
      vim.notify("kiln: diffsplit opens a tab page and takes no kind", vim.log.levels.ERROR)
      return
    end
    -- git would read it as an option.
    if opts.rev and vim.startswith(opts.rev, "-") then
      vim.notify("kiln: a revision cannot start with -: " .. opts.rev, vim.log.levels.ERROR)
      return
    end
    if in_view(repo, opts, "diffsplit", require("kiln.actions").diff_split) then
      return
    end
    if vim.b.kiln_rev then
      -- A file kiln shows at a revision.
      local shown = { rev = vim.b.kiln_rev, path = vim.b.kiln_path, lnum = vim.fn.line(".") }
      require("kiln.diffsplit").open_shown(repo, shown, opts.rev)
      return
    end
    local file = require("kiln.repo").current_file()
    local path = file and relative(root, file)
    if not path or path == "." or vim.startswith(path, "/") then
      vim.notify("kiln: diffsplit needs a file of the repository", vim.log.levels.ERROR)
      return
    end
    require("kiln.diffsplit").open_file(repo, path, opts.rev)
    return
  end
  if view == "blame" then
    if opts.kind then
      vim.notify("kiln: blame opens beside the file and takes no kind", vim.log.levels.ERROR)
      return
    end
    if opts.rev and vim.startswith(opts.rev, "-") then
      vim.notify("kiln: a revision cannot start with -: " .. opts.rev, vim.log.levels.ERROR)
      return
    end
    local blame = require("kiln.views.blame")
    local bad = blame.unsupported(opts.flags or {})
    if bad then
      vim.notify(
        ("kiln: the blame view does not take %s, which changes what git blame prints"):format(bad),
        vim.log.levels.ERROR
      )
      return
    end
    -- Beside a blame it goes to that blame, so in the blame it stays there.
    local here = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
    if here and here.name == "blame" then
      return
    end
    if in_view(repo, opts, "blame", require("kiln.actions").blame) then
      return
    end
    -- A stage is no commit to blame the file at.
    if vim.b.kiln_stage then
      vim.notify(
        "kiln: a side of a conflict is not blamed; blame the file in the worktree",
        vim.log.levels.ERROR
      )
      return
    end
    -- A file of a commit that kiln shows is blamed at that commit.
    local rev, path = opts.rev, vim.b.kiln_path
    if path then
      rev = rev or vim.b.kiln_rev
    else
      local name = vim.api.nvim_buf_get_name(0)
      path = vim.bo.buftype == "" and name ~= "" and relative(root, name) or nil
      if path == "." or (path and vim.startswith(path, "/")) then
        path = nil
      end
    end
    if not path then
      vim.notify("kiln: blame needs a file of the repository", vim.log.levels.ERROR)
      return
    end
    blame.open(repo, { path = path, rev = rev, flags = opts.flags })
    return
  end
  if view == "diff" and not opts.range then
    vim.notify("kiln: diff needs a range, e.g. :Kiln diff main...HEAD", vim.log.levels.ERROR)
    return
  end
  -- git would read it as an option, such as --output= that writes a file.
  if view == "diff" and vim.startswith(opts.range, "-") then
    vim.notify("kiln: a range cannot start with -: " .. opts.range, vim.log.levels.ERROR)
    return
  end
  local unsupported = view == "log" and require("kiln.views.log").unsupported(opts.revs or {})
  if unsupported then
    vim.notify(
      ("kiln: the log view does not take %s, which changes what git log prints"):format(unsupported),
      vim.log.levels.ERROR
    )
    return
  end
  if view == "log" and opts.lines then
    open_lines(repo, opts)
    return
  end
  if not vim.list_contains({ "status", "log", "branch", "diff" }, view) then
    vim.notify("kiln: unknown view " .. view, vim.log.levels.ERROR)
    return
  end
  -- What the blame view opens takes the place of the file beside it, even
  -- when another window displays it.
  local here = false
  local from = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
  if from and from.name == "blame" then
    local win = (from --[[@as kiln.BlameView]]):file_win()
    if win then
      vim.api.nvim_set_current_win(win)
      opts.kind = "replace"
      here = true
    end
  end
  -- The log and the diff view have a buffer for each set of arguments, so
  -- that CTRL-O goes back to the one before. Hidden ones are not deleted,
  -- which would break the way back.
  local mod = require("kiln.views." .. view)
  local args ---@type table?
  if view == "diff" then
    args = mod.parse_range(opts.range)
  elseif view == "log" then
    -- Absolute paths are made relative to the root, where git runs.
    local paths = {}
    for _, p in ipairs(opts.paths or {}) do
      table.insert(paths, relative(root, p))
    end
    args = { revs = vim.list_extend({}, opts.revs or {}), paths = paths }
  end
  if view == "status" and not opts.focus and vim.bo.buftype == "" then
    -- From a file, the status opens at that file.
    local name = vim.api.nvim_buf_get_name(0)
    opts.focus = name ~= "" and { path = relative(root, name) } or nil
  end
  local key =
    require("kiln.view").key_of(view --[[@as kiln.ViewName]], args and mod.args_text(args))
  local v = repo.views[key]
  if not v or not v:valid() then
    v = mod.new(repo, args)
    repo.views[key] = v
  end
  if opts.focus then
    v:focus(opts.focus)
  end
  v:show(opts.kind, here)
  require("kiln.watch").ensure(repo)
  v:refresh()
end

---Run `git {args}` with kiln as its editor, as `:Kiln git` does.
---@param args string[] the arguments after `git`, unquoted
---@param opts? { root?: string, on_exit?: fun(res: kiln.GitResult) } `root` is the
---  repository, by default the one of the current buffer or of the current directory;
---  `on_exit` is called when git exits, in place of the notification
function M.git(args, opts)
  opts = opts or {}
  if not did_setup then
    M.setup()
  end
  if not check_git() then
    return
  end
  local gitcmd = require("kiln.gitcmd")
  local repo_mod = require("kiln.repo")
  local root, err = repo_mod.resolve(opts.root)
  if not root then
    vim.notify("kiln: " .. err, vim.log.levels.ERROR)
    return
  end
  local on_exit = opts.on_exit
  gitcmd.run(repo_mod.get(root), args, {
    user_language = true,
    pager = on_exit == nil,
    -- Only the result: what else gitcmd passes is internal.
    on_exit = on_exit and function(res)
      on_exit(res)
    end,
  })
end

return M
