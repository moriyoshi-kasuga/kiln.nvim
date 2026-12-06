-- `:Kiln git <args>`: run any git command, with kiln as its editor.
local async = require("kiln.async")
local config = require("kiln.config")
local editor = require("kiln.editor")
local git = require("kiln.git")
local ui = require("kiln.ui")

local M = {}

---Split a command line into arguments, honoring single and double quotes and
---backslash escapes the way a POSIX shell does. Inside double quotes a
---backslash escapes only `$`, a backquote, `"`, `\` and a newline, and is kept
---before anything else, so `--grep="a\.b"` keeps its regular expression.
---@param s string
---@return string[] args
---@return boolean[] quoted whether each argument had quotes or backslashes in it
function M.split_args(s)
  local args, quoted, cur, has, q = {}, {}, {}, false, false
  local i, quote = 1, nil
  while i <= #s do
    local c = s:sub(i, i)
    if quote then
      if c == quote then
        quote = nil
      elseif c == "\\" and quote == '"' and s:sub(i + 1, i + 1):match('^[$`"\\\n]$') then
        i = i + 1
        table.insert(cur, s:sub(i, i))
      else
        table.insert(cur, c)
      end
    elseif c == "'" or c == '"' then
      quote, has, q = c, true, true
    elseif c == "\\" and i < #s then
      i = i + 1
      table.insert(cur, s:sub(i, i))
      has, q = true, true
    elseif c:match("%s") then
      if has then
        table.insert(args, table.concat(cur))
        table.insert(quoted, q)
        cur, has, q = {}, false, false
      end
    else
      table.insert(cur, c)
      has = true
    end
    i = i + 1
  end
  if has then
    table.insert(args, table.concat(cur))
    table.insert(quoted, q)
  end
  return args, quoted
end

---`file` relative to `root`, or nil when it is outside. Symbolic links in the
---directories are resolved, as they are in the root git reports.
---@param root string
---@param file string
---@return string?
local function relative(root, file)
  local abs = vim.fs.normalize(vim.fn.fnamemodify(file, ":p"))
  local dir = vim.uv.fs_realpath(vim.fs.dirname(abs))
  if dir then
    abs = vim.fs.joinpath(dir, vim.fs.basename(abs))
  end
  return vim.fs.relpath(root, abs)
end

---Expand the arguments that are `%` or `%` with modifiers, such as `%:h`, to
---the current file relative to the root, where git runs; `:p`, `:~` and `:.`
---give what they give in Vim. Only whole arguments without quotes are
---expanded, since git uses `%` in formats.
---@param args string[]
---@param quoted boolean[] as returned by split_args
---@param get_root fun(): string?, string? the root and why there is none; called only
---  when an argument is expanded
---@return string[]? args
---@return string? err
function M.expand(args, quoted, get_root)
  local out = {}
  for i, a in ipairs(args) do
    if not quoted[i] and (a == "%" or a:match("^%%:[%w~.:]+$")) then
      local mods = a:sub(2)
      local name = require("kiln.repo").current_file()
      if not name then
        return nil, "no file name for " .. a
      end
      if mods:find(":[p~.]") then
        a = vim.fn.fnamemodify(name, mods)
      else
        local root, err = get_root()
        if not root then
          return nil, err
        end
        local rel = relative(root, name)
        if not rel then
          return nil, a .. " is not inside the repository"
        end
        a = vim.fn.fnamemodify(rel, mods)
      end
    end
    table.insert(out, a)
  end
  return out
end

-- Options of git itself that take the next argument as their value.
local GLOBAL_WITH_VALUE = {
  ["-c"] = true,
  ["-C"] = true,
  ["--git-dir"] = true,
  ["--work-tree"] = true,
  ["--namespace"] = true,
  ["--config-env"] = true,
}

---Where the subcommand is in `args`, after the options of git itself, and
---whether `-p` or `-P` among them chose paging (the last one counts).
---@param args string[]
---@return integer index of the subcommand, past the end when there is none
---@return boolean? explicit
function M.subcommand(args)
  local i, explicit = 1, nil
  while i <= #args and args[i]:sub(1, 1) == "-" do
    local a = args[i]
    if a == "-p" or a == "--paginate" then
      explicit = true
    elseif a == "-P" or a == "--no-pager" then
      explicit = false
    elseif GLOBAL_WITH_VALUE[a] then
      i = i + 1
    end
    i = i + 1
  end
  return i, explicit
end

---Whether `args` holds one of `opts`, alone or, for a long option, with `=`.
---@param args string[]
---@param opts string[]
---@return boolean
local function has(args, opts)
  for _, a in ipairs(args) do
    for _, o in ipairs(opts) do
      if a == o or (o:sub(1, 2) == "--" and vim.startswith(a, o .. "=")) then
        return true
      end
    end
  end
  return false
end

---Whether `git {cmd} {rest}` changes something rather than lists: git pages
---branch, tag and config only when they list.
---@param cmd string
---@param rest string[]
---@return boolean
local function writes(cmd, rest)
  if cmd == "config" then
    return has(rest, { "-e", "--edit" })
      or not (
        rest[1] == "list"
        or has(rest, { "-l", "--list", "--get-all", "--get-regexp", "--get-urlmatch" })
      )
  elseif cmd == "branch" or cmd == "tag" then
    local changes = {
      "-m",
      "-M",
      "--move",
      "-c",
      "-C",
      "--copy",
      "-d",
      "-D",
      "--delete",
      "--edit-description",
      "--unset-upstream",
    }
    if has(rest, changes) then
      return true
    end
    local names = vim.iter(rest):any(function(a)
      return a:sub(1, 1) ~= "-" or vim.startswith(a, "--set-upstream-to=")
    end)
    local lists = {
      "-l",
      "--list",
      "--contains",
      "--no-contains",
      "--merged",
      "--no-merged",
      "--points-at",
    }
    return names and not has(rest, lists)
  end
  return false
end

-- Commands git sends through a pager when nothing says otherwise.
local PAGED = {}
for _, cmd in ipairs({
  "annotate",
  "blame",
  "branch",
  "config",
  "diff",
  "grep",
  "log",
  "range-diff",
  "shortlog",
  "show",
  "tag",
  "whatchanged",
}) do
  PAGED[cmd] = true
end

---Whether `git {args}` goes through a pager, as git decides in a terminal:
---`-p` or `-P`, else `pager.<cmd>` (`value`, nil when unset), else whether
---git pages the command by default.
---@param args string[]
---@param value? string the value of `pager.<cmd>`
---@return boolean
function M.paginates(args, value)
  local i, explicit = M.subcommand(args)
  if explicit ~= nil then
    return explicit
  end
  local cmd = args[i]
  if not cmd then
    return false
  end
  local rest = vim.list_slice(args, i + 1)
  if writes(cmd, rest) then
    return false
  end
  if value then
    -- Anything other than a boolean is a pager command, which pages.
    return not vim.list_contains({ "false", "no", "off", "0", "" }, value:lower())
  end
  if PAGED[cmd] then
    return true
  elseif cmd == "stash" then
    return rest[1] == "show"
  elseif cmd == "reflog" then
    return not vim.list_contains({ "expire", "delete", "exists" }, rest[1])
  elseif cmd == "am" then
    return has(rest, { "--show-current-patch" })
  end
  return false
end

-- Colors would put escape sequences in the buffer.
local NO_COLOR = {}
for _, what in ipairs({
  "ui",
  "advice",
  "branch",
  "diff",
  "grep",
  "interactive",
  "pager",
  "push",
  "remote",
  "showBranch",
  "status",
  "transport",
}) do
  vim.list_extend(NO_COLOR, { "-c", ("color.%s=false"):format(what) })
end

local shown = 0

---Show `text`, what `git {args}` printed, in a buffer of its own.
---@param root string
---@param text string
local function show(root, text)
  local lines = vim.split(text, "\n", { plain = true })
  if lines[#lines] == "" then
    table.remove(lines)
  end
  shown = shown + 1
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, ("kiln://git/%d"):format(shown))
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  require("kiln.repo").mark(buf, root)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "git"
  ui.open_buf(buf, config.kind_for("output"))
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

---@class kiln.GitCmdOpts
---@field pager? boolean show what a command git would page prints in a buffer
---@field env? table<string, string>
---@field on_exit? fun(res: kiln.GitResult, closed?: boolean) replaces the default notification;
---  `closed` when the buffer of the editor was closed without writing
---@field kind? kiln.Kind window kind for files git asks to edit
---@field on_edit? fun(buf: integer, path: string) called when a file git asks to edit has opened
---@field todo? fun(lines: string[]): string[]? edits the rebase todo list without showing it;
---  returning nil aborts the rebase
---@field user_language? boolean keep the language of the user for git's messages, for
---  commands the user typed: kiln reads the messages of the others
---@field after? fun(res: kiln.GitResult) called after the notification, inside kiln.async.run
---@field plain_fixups? boolean the message of a commit that only fixup commits were folded
---  into, which git asks for after a rebase stopped on one, is taken as it is

---Whether `path`, a message git asks to edit, is that of a commit that only
---fixup commits were folded into in a rebase: the commits git lists in
---rebase-merge/current-fixups are all plain fixups, which keep the message.
---@param path string
---@return boolean
local function only_fixups(path)
  if vim.fs.basename(path) ~= "COMMIT_EDITMSG" then
    return false
  end
  local file = vim.fs.joinpath(vim.fs.dirname(path), "rebase-merge", "current-fixups")
  local ok, lines = pcall(vim.fn.readfile, file)
  if not ok or #lines == 0 then
    return false
  end
  for _, l in ipairs(lines) do
    if not l:match("^fixup %x+$") then
      return false
    end
  end
  return true
end

---@class kiln.Running
---@field root string
---@field name string such as "git fetch --all"
---@field proc vim.SystemObj
---@field abort? fun() gives up a buffer of the command waiting to be written

---Commands kiln runs for the user, by editor session.
---@type table<string, kiln.Running>
local running = {}

-- A command still running after this long says how to stop it.
M.SLOW_MS = 10000

---Whether session `id` waits for the user to write or close a buffer.
---@param id string
---@return boolean
local function editing(id)
  return editor.waiting[id] ~= nil
end

---What to do about the conflicts a command that failed left in the
---worktree, or nil when it left none. Inside kiln.async.run.
---@param repo kiln.Repo
---@return string?
function M.conflict_hint(repo)
  local function read(args)
    return git.exec(repo.root, args, { read = true })
  end
  local files = vim.split(
    read({ "diff", "--name-only", "--diff-filter=U", "-z" }).stdout,
    "\0",
    { trimempty = true }
  )
  if #files == 0 then
    return nil
  end
  local what = #files == 1 and files[1] or ("%d files"):format(#files)
  local hint = ("%s with conflicts: resolve them, then stage them with %s"):format(
    what,
    ui.key("stage", ":Kiln git add", "status")
  )
  local ops = require("kiln.ops")
  local op = ops.operation(repo.root, read)
  if op and op ~= "bisect" then
    hint = hint .. "; " .. ops.go_on(op)
  end
  return hint
end

---Whether an operation can start in `repo`, saying why not: no git command
---kiln runs there waits for a buffer to be written or closed, such as the
---message of a commit or of `rw`. Such a command is in the
---middle of what it does (a rebase stopped at the commit to reword), and an
---operation started meanwhile would act on that half-done state.
---@param repo kiln.Repo
---@return boolean
function M.idle(repo)
  for id, r in pairs(running) do
    if r.root == repo.root and editing(id) then
      ui.notify(
        ("%s waits for a buffer; write or close it first"):format(r.name),
        vim.log.levels.WARN
      )
      return false
    end
  end
  return true
end

---Keep `proc`, a command of `repo` under session `id`, for stop and for
---quitting; once it runs for SLOW_MS without waiting for a buffer, say how
---to stop it. The returned function forgets it when it exits.
---@param repo kiln.Repo
---@param id string
---@param proc vim.SystemObj
---@param args string[]
---@param abort? fun() gives up its buffer, for stop
---@return fun() done
function M.track(repo, id, proc, args, abort)
  local name = "git " .. table.concat(vim.list_slice(args, 1, 3), " ")
  running[id] = { root = repo.root, name = name, proc = proc, abort = abort }
  local timer = assert(vim.uv.new_timer())
  timer:start(M.SLOW_MS, 0, function()
    vim.schedule(function()
      if running[id] and not editing(id) then
        ui.notify(("%s is still running; %s in a view stops it"):format(name, ui.key("stop")))
      end
    end)
  end)
  return function()
    running[id] = nil
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
  end
end

---Stop the git commands kiln runs in `repo`: buffers waiting to be written
---are given up, and the processes, with what they started (hooks, ssh), get
---SIGTERM, on which git removes its lock files.
---@param repo kiln.Repo
function M.stop(repo)
  local names = {}
  for id, r in pairs(running) do
    if r.root == repo.root then
      table.insert(names, r.name)
      local abort = editor.waiting[id] or r.abort
      if abort then
        abort()
      end
      -- git runs in a process group of its own (git.build detaches it).
      vim.uv.kill(-r.proc.pid, "sigterm")
    end
  end
  if #names == 0 then
    ui.notify("no git command is running")
  else
    table.sort(names)
    ui.notify("stopped " .. table.concat(names, ", "))
  end
end

---The name of a git command kiln runs in `repo` for the user, if any.
---@param repo kiln.Repo
---@return string?
function M.active(repo)
  for _, r in pairs(running) do
    if r.root == repo.root then
      return r.name
    end
  end
end

---Whether a command is running that is not waiting for a buffer the user
---has yet to write or close: one that would be cut off if Neovim quit now.
---@return boolean
function M.busy()
  for id in pairs(running) do
    if not editing(id) then
      return true
    end
  end
  return false
end

---Before Neovim quits, wait a few seconds for the git commands that do not
---wait for a buffer: :wqa writes a commit buffer, and Neovim would quit
---while git commits.
function M.wait_before_quitting()
  vim.wait(5000, function()
    return not M.busy()
  end, 20)
end

---Run git in `repo`. Files git asks to edit (rebase todo, commit messages)
---open in a buffer; credential prompts fail instead of waiting forever.
---Views of the repository are refreshed when git exits.
---@param repo kiln.Repo
---@param args string[]
---@param opts? kiln.GitCmdOpts
function M.run(repo, args, opts)
  opts = opts or {}
  local id
  ---Run `fn`; when it fails, say so and make git give up, which would
  ---otherwise wait for the editor forever.
  ---@param fn fun()
  local function guarded(fn)
    local ok, err = pcall(fn)
    if not ok then
      ui.notify(
        ("cannot edit the file git asked for, so git gives up: %s"):format(err),
        vim.log.levels.ERROR
      )
      editor.respond(id, 1)
    end
  end
  id = editor.register(function(path)
    if opts.todo and vim.fs.basename(path) == "git-rebase-todo" then
      vim.schedule(function()
        guarded(function()
          local lines = opts.todo(vim.fn.readfile(path))
          if lines then
            vim.fn.writefile(lines, path)
          end
          editor.respond(id, lines and 0 or 1)
        end)
      end)
      return true
    end
    vim.schedule(function()
      guarded(function()
        if opts.plain_fixups and only_fixups(path) then
          editor.respond(id, 0)
          return
        end
        local buf = editor.edit(id, path, opts.kind or config.kind_for("commit"))
        require("kiln.repo").mark(buf, repo.root)
        if opts.on_edit then
          opts.on_edit(buf, path)
        end
      end)
    end)
    return true
  end)
  local env = vim.tbl_extend("force", editor.env(id), { GIT_TERMINAL_PROMPT = "0" }, opts.env or {})
  local run_opts = { user = true, user_language = opts.user_language, env = env }
  local exited = false
  async.run(function()
    local paged = false
    if opts.pager then
      local i, explicit = M.subcommand(args)
      local value
      if explicit == nil and args[i] then
        local r = git.exec(repo.root, { "config", "--get", "pager." .. args[i] }, { read = true })
        value = r.code == 0 and vim.trim(r.stdout) or nil
      end
      paged = M.paginates(args, value)
    end
    local spawn_args = args
    if paged then
      -- A read: what it printed is in the buffer, not in :Kiln output.
      spawn_args = vim.list_extend(vim.list_extend({}, NO_COLOR), args)
      run_opts.read = true
    end
    local done
    local res = async.await(function(cb)
      done = M.track(repo, id, git.spawn(repo.root, spawn_args, run_opts, cb), args)
    end)
    done()
    local closed = editor.closed(id)
    editor.unregister(id)
    repo:refresh_views()
    exited = true
    if opts.on_exit then
      opts.on_exit(res, closed)
    else
      local name = "git " .. table.concat(args, " ")
      if paged and res.code == 0 then
        if vim.trim(res.stdout) == "" then
          ui.notify(name .. ": no output")
        else
          show(repo.root, res.stdout)
        end
      elseif res.code == 0 then
        local out = git.output(res)
        ui.notify(name .. (out ~= "" and (": " .. git.summary(res)) or ": done"))
      elseif closed then
        -- What git says then names the editor command line of kiln.
        ui.notify(name .. " aborted: the buffer was closed without writing")
      else
        local hint = M.conflict_hint(repo)
        ui.notify(
          name .. " failed: " .. git.summary(res) .. (hint and ("\n" .. hint) or ""),
          vim.log.levels.ERROR
        )
      end
    end
    if opts.after then
      opts.after(res)
    end
  end, function(ok)
    -- An error on the way (git could not start, say, in a directory deleted
    -- meanwhile) still ends the editor session, and still tells a caller
    -- waiting for the command that it failed.
    if not ok then
      editor.unregister(id)
      if opts.on_exit and not exited then
        exited = true
        opts.on_exit({ code = -1, stdout = "", stderr = "kiln could not run git" })
      end
    end
  end)
end

---For a command that may move a detached HEAD away: a function that, once
---it succeeded, says so when the commit HEAD was on is left on no branch,
---tag or remote branch, with its hash, which git prints only in the middle
---of its output. nil when HEAD is on a branch. Inside kiln.async.run.
---@param repo kiln.Repo
---@return fun(res: kiln.GitResult)?
function M.leaving(repo)
  local function read(a)
    return git.exec(repo.root, a, { read = true })
  end
  if read({ "symbolic-ref", "-q", "HEAD" }).code == 0 then
    return nil
  end
  local hash = vim.trim(read({ "rev-parse", "-q", "--verify", "HEAD" }).stdout)
  if hash == "" then
    return nil
  end
  return function(res)
    if res.code ~= 0 or read({ "merge-base", "--is-ancestor", hash, "HEAD" }).code == 0 then
      return
    end
    local refs = read({
      "for-each-ref",
      "--count=1",
      "--contains",
      hash,
      "refs/heads",
      "refs/tags",
      "refs/remotes",
    })
    if refs.code ~= 0 or vim.trim(refs.stdout) ~= "" then
      return
    end
    local line = vim.trim(read({ "log", "-1", "--format=%h %s", hash }).stdout)
    ui.notify(
      ("left %s on no branch; :Kiln log %s and %s there make a branch for it"):format(
        line,
        line:match("^%S+"),
        ui.key("create_branch")
      ),
      vim.log.levels.WARN
    )
  end
end

local subcommands

---Paths of the repository at `root` that start with `arglead`, relative to
---the root, where git runs. Directories end with a slash, and names that
---start with a dot are left out unless `arglead` names them.
---@param root string
---@param arglead string
---@return string[]
local function complete_path(root, arglead)
  arglead = arglead:gsub("\\(.)", "%1")
  local dir, base = arglead:match("^(.*/)([^/]*)$")
  dir, base = dir or "", base or arglead
  local items = {}
  for name, kind in vim.fs.dir(vim.fs.joinpath(root, dir)) do
    if vim.startswith(name, base) and (base:sub(1, 1) == "." or name:sub(1, 1) ~= ".") then
      local path = vim.fs.joinpath(root, dir, name)
      local is_dir = kind == "directory" or (kind == "link" and vim.fn.isdirectory(path) == 1)
      table.insert(items, dir .. name .. (is_dir and "/" or ""))
    end
  end
  table.sort(items)
  -- Escaped as split_args reads them back.
  return vim.tbl_map(function(p)
    return (p:gsub("[%s\\'\"]", "\\%0"))
  end, items)
end

---Completion for `:Kiln git`: git subcommands first, then paths from the root.
---@param arglead string
---@param words string[] arguments after "git"
---@return string[]
function M.complete(arglead, words)
  if #words == 0 or (#words == 1 and arglead ~= "") then
    if not subcommands then
      -- Vim asks for completions synchronously: wait for git, not forever.
      local res = vim
        .system({ "git", "--list-cmds=main,others,alias,nohelpers" }, { text = true, timeout = 2000 })
        :wait()
      -- Kept only once git answered, so a timeout is tried again next time.
      if res.code == 0 then
        subcommands = vim.split(res.stdout or "", "\n", { trimempty = true })
      end
    end
    return vim.tbl_filter(function(c)
      return vim.startswith(c, arglead)
    end, subcommands or {})
  end
  local root = require("kiln.repo").detect()
  if not root or arglead:match("^[/~]") then
    return vim.fn.getcompletion(arglead, "file")
  end
  return complete_path(root, arglead)
end

return M
