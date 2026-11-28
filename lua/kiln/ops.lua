-- Operations on a commit picked in a view (the log, or a commit section of the
-- status): revert, checkout, reset and interactive rebases. The keys follow
-- fugitive. Each runs through kiln.gitcmd, so files git asks to edit (commit
-- messages, the rebase todo list) open in a buffer.
local async = require("kiln.async")
local git = require("kiln.git")
local gitcmd = require("kiln.gitcmd")
local ui = require("kiln.ui")

local idle = gitcmd.idle

local M = {}

---Revert `commits` (oldest first), the newest first so that later changes
---come off before the ones they build on. git opens each message, or with
---`no_commit` leaves the changes in the index and the worktree.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
---@param no_commit? boolean
function M.revert(repo, commits, no_commit)
  if not idle(repo) then
    return
  end
  async.run(function()
    -- git edits the message by default only from a terminal.
    local args = { "revert", no_commit and "--no-commit" or "--edit" }
    for i = #commits, 1, -1 do
      table.insert(args, commits[i].hash)
    end
    gitcmd.run(repo, args)
  end)
end

---Check out `commit` on a detached HEAD.
---@param repo kiln.Repo
---@param commit kiln.Commit
function M.checkout(repo, commit)
  if idle(repo) then
    async.run(function()
      gitcmd.run(repo, { "checkout", commit.hash, "--" }, { after = gitcmd.leaving(repo) })
    end)
  end
end

local RESET_MODES = { "soft", "mixed", "hard" }

---Ask for the mode, then reset the current branch to `commit`.
---@param repo kiln.Repo
---@param commit kiln.Commit
function M.reset(repo, commit)
  if not idle(repo) then
    return
  end
  local choice = vim.fn.confirm(
    ("Reset HEAD to %s %s?"):format(commit.short, commit.subject),
    "&soft\n&mixed\n&hard\n&cancel",
    4
  )
  local mode = RESET_MODES[choice]
  if not mode then
    return
  end
  async.run(function()
    if mode == "hard" then
      local dirty = repo:git({ "status", "--porcelain", "--untracked-files=no" }, { read = true })
      if
        vim.trim(dirty.stdout) ~= ""
        and not ui.confirm_discard("Throw away the uncommitted changes?")
      then
        return
      end
    end
    local before = vim.trim(repo:git({ "rev-parse", "--short", "HEAD" }, { read = true }).stdout)
    gitcmd.run(repo, { "reset", "--" .. mode, commit.hash, "--" }, {
      on_exit = function(res)
        if res.code == 0 then
          ui.notify(
            ("reset (%s) to %s; HEAD was %s (ORIG_HEAD)"):format(mode, commit.short, before)
          )
        else
          ui.notify("reset failed: " .. git.summary(res), vim.log.levels.ERROR)
        end
      end,
    })
  end)
end

local STASH_PUSH = {
  all = {},
  untracked = { "--include-untracked" },
  worktree = { "--keep-index" },
  index = { "--staged" },
}

---Stash the tracked changes (with the untracked files for "untracked"), only
---the worktree ones (the index is kept as is) or only the staged ones. With
---`stash.ask_message`, a message is asked first.
---@param repo kiln.Repo
---@param what "all"|"untracked"|"worktree"|"index"
function M.stash_push(repo, what)
  if not idle(repo) then
    return
  end
  local args = vim.list_extend({ "stash", "push" }, STASH_PUSH[what])
  if not require("kiln.config").options.stash.ask_message then
    gitcmd.run(repo, args)
    return
  end
  vim.ui.input({ prompt = "Stash message: " }, function(msg)
    if msg == nil then
      return
    end
    if vim.trim(msg) ~= "" then
      vim.list_extend(args, { "--message", msg })
    end
    gitcmd.run(repo, args)
  end)
end

---@param stash string selector such as "stash@{2}"
---@return integer
local function stash_index(stash)
  return tonumber(stash:match("^stash@{(%d+)}$")) or 0
end

---Apply, pop or drop stash entries. Several entries go oldest first, so the
---selectors of the others stay valid, and the first failure leaves the rest
---alone. Dropping asks first unless `confirm_discard` is off. A dropped
---entry's hash is in the notification, so `git stash apply <hash>` can still
---bring it back.
---@param repo kiln.Repo
---@param what "apply"|"pop"|"drop"
---@param stashes { stash: string, hash: string }[] as the view drew them
function M.stash_use(repo, what, stashes)
  if not idle(repo) then
    return
  end
  local list = vim.list_extend({}, stashes)
  table.sort(list, function(a, b)
    return stash_index(a.stash) > stash_index(b.stash)
  end)
  if
    what == "drop"
    and not ui.confirm_discard(
      #list == 1 and ("Drop %s?"):format(list[1].stash) or ("Drop %d stash entries?"):format(#list)
    )
  then
    return
  end
  repo:enqueue(function()
    for i, entry in ipairs(list) do
      local left = #list - i
      local more = left > 0 and ("; %d more left alone"):format(left) or ""
      -- With --index, what was staged when the entry was made is staged again.
      local args = what == "drop" and { "stash", what, entry.stash }
        or { "stash", what, "--index", entry.stash }
      local res = repo:git(args, { user = true })
      local name = "git " .. table.concat(args, " ")
      if res.code ~= 0 then
        local hint = gitcmd.conflict_hint(repo)
        ui.notify(
          ("%s failed: %s%s%s"):format(name, git.summary(res), more, hint and ("\n" .. hint) or ""),
          vim.log.levels.ERROR
        )
        break
      end
      if what == "pop" then
        -- The way back to the entry, as for a drop, which git prints last.
        ui.notify(("%s: applied and dropped %s (%s)"):format(name, entry.stash, entry.hash))
      else
        local out = git.output(res)
        ui.notify(name .. (out ~= "" and (": " .. git.summary(res)) or ": done"))
      end
    end
    repo:refresh_views()
  end)
end

---@class kiln.PartsSource
---@field from fun(): string the left side; runs on the repository queue
---@field to string the right side
---@field label string names the source in messages, such as "abc1234 subject"
---@field hint string what to do instead when the parts do not apply

---Apply parts of the change from `src.from` to `src.to` to the worktree, or
---their reverse. Nothing is changed when they do not apply cleanly.
---@param repo kiln.Repo
---@param src kiln.PartsSource
---@param picks kiln.Pick[]
---@param revert? boolean
local function apply_source(repo, src, picks, revert)
  if not idle(repo) then
    return
  end
  local picks_mod = require("kiln.picks")
  local what = picks_mod.describe(picks)
  repo:enqueue(function()
    local text, err = picks_mod.patch(repo, src.from(), src.to, picks, revert)
    if not text then
      ui.notify(err or "", vim.log.levels.WARN)
      return
    end
    if text == "" then
      ui.notify(("%s of %s holds no changes"):format(what, src.label))
      return
    end
    local args = { "apply", "--whitespace=nowarn" }
    if revert then
      table.insert(args, "-R")
    end
    table.insert(args, "-")
    local ap = repo:git(args, { stdin = text })
    if ap.code ~= 0 then
      ui.notify(
        ("%s of %s does not %s cleanly, nothing was changed: %s; %s"):format(
          what,
          src.label,
          revert and "revert" or "apply",
          git.summary(ap),
          src.hint
        ),
        vim.log.levels.ERROR
      )
    else
      ui.notify(
        ("%s %s of %s to the worktree"):format(revert and "reverted" or "applied", what, src.label)
      )
    end
    repo:refresh_views()
  end)
end

---Apply part of a commit or a stash entry to the worktree, or its reverse
---(`revert`): whole files, hunks or lines, leaving the index alone. Nothing
---is changed when the parts do not apply cleanly.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param picks kiln.Pick[]
---@param revert? boolean
function M.apply_parts(repo, commit, picks, revert)
  apply_source(repo, {
    from = function()
      local from = commit.hash .. "^1"
      if repo:git({ "rev-parse", "--verify", "-q", from }, { read = true }).code ~= 0 then
        from = vim.trim(
          repo:git({ "hash-object", "-t", "tree", "--stdin" }, { read = true, stdin = "" }).stdout
        )
      end
      return from
    end,
    to = commit.hash,
    label = commit.stash or ("%s %s"):format(commit.short, commit.subject),
    hint = commit.stash
        and (ui.key("stash_apply") .. " on the entry line merges it with conflicts")
      or (
        ui.key(revert and "revert" or "cherry_pick") .. " on the commit line gets conflicts instead"
      ),
  }, picks, revert)
end

---Apply parts of the difference between `from` and `to` (a range of the diff
---view) to the worktree, or their reverse.
---@param repo kiln.Repo
---@param from string
---@param to string
---@param label string
---@param picks kiln.Pick[]
---@param revert? boolean
function M.apply_range_parts(repo, from, to, label, picks, revert)
  apply_source(repo, {
    from = function()
      return from
    end,
    to = to,
    label = label,
    hint = "merge or cherry-pick to get conflicts instead",
  }, picks, revert)
end

---Messages git prints when it needed credentials it could not ask for.
local AUTH_PATTERNS = {
  "terminal prompts disabled",
  "could not read Username",
  "could not read Password",
  "Authentication failed",
  "Permission denied %(publickey",
  "Host key verification failed",
}

---@class kiln.RemoteOpts
---@field after? fun(res: kiln.GitResult): string? more to say once git exits
---@field done? string said on success instead of the output of git

---Run a command that talks to a remote, notifying when it starts (they can
---take a while) and pointing at credential setup when authentication fails.
---@param repo kiln.Repo
---@param args string[]
---@param doing string such as "pushing"
---@param opts? kiln.RemoteOpts
function M.run_remote(repo, args, doing, opts)
  opts = opts or {}
  ui.notify(doing .. "...")
  gitcmd.run(repo, args, {
    on_exit = function(res)
      local name = "git " .. table.concat(args, " ")
      local extra = opts.after and opts.after(res)
      extra = extra and ("\n" .. extra) or ""
      local text = git.output(res)
      if res.code == 0 and opts.done then
        ui.notify(opts.done .. extra)
        return
      end
      if res.code == 0 then
        -- The tip a forced push replaced, which only its output tells.
        local old, dest = text:match("%+ (%x+)%.%.%.%x+ %S+ %-> (%S+) %(forced update%)")
        if old then
          ui.notify(("%s: forced update of %s; it was %s%s"):format(name, dest, old, extra))
          return
        end
        ui.notify(name .. (text ~= "" and (": " .. git.summary(res)) or ": done") .. extra)
        return
      end
      local hint = gitcmd.conflict_hint(repo)
      local msg = name
        .. " failed: "
        .. git.summary(res)
        .. extra
        .. (hint and ("\n" .. hint) or "")
      for _, pat in ipairs(AUTH_PATTERNS) do
        if text:find(pat) then
          msg = msg
            .. "\nkiln cannot answer credential prompts; use ssh-agent or a credential helper"
          break
        end
      end
      ui.notify(msg, vim.log.levels.ERROR)
    end,
  })
end

---Fetch every remote, pruning remote branches that are gone.
---@param repo kiln.Repo
function M.fetch(repo)
  if idle(repo) then
    M.run_remote(repo, { "fetch", "--all", "--prune" }, "fetching")
  end
end

---Pull into the current branch; merge or rebase follows the git config.
---@param repo kiln.Repo
function M.pull(repo)
  if not idle(repo) then
    return
  end
  async.run(function()
    local function head()
      return vim.trim(repo:git({ "rev-parse", "--short", "HEAD" }, { read = true }).stdout)
    end
    local before = head()
    -- With pull.rebase, a pull rewrites the local commits: the way back is
    -- the HEAD from before, as for every rewrite.
    M.run_remote(repo, { "pull" }, "pulling", {
      after = function()
        if before ~= "" and head() ~= before then
          return ("HEAD was %s"):format(before)
        end
      end,
    })
  end)
end

---@param repo kiln.Repo
---@return string[]
local function remotes(repo)
  return vim.split(
    vim.trim(repo:git({ "remote" }, { read = true }).stdout),
    "\n",
    { trimempty = true }
  )
end

---The remote branch git push would update for local branch `branch` on
---`remote`, its push remote, following push.default `upstream.mode`. kiln
---decides this itself, so that it names the one branch it pushes, the
---current one included. git is not asked
---(`@{push}`), because for simple it does not follow what git push does when
---pushing to another remote than the upstream's.
---@param branch string
---@param remote string
---@param upstream {mode: string, remote: string, ref: string, name: string} the upstream's remote, its branch as `refs/heads/x`, and short name; empty strings without an upstream
---@return string? dest `refs/heads/x`
---@return string? why the reason there is none
function M.push_destination(branch, remote, upstream)
  local own = "refs/heads/" .. branch
  local mode = upstream.mode
  if mode == "current" or mode == "matching" then
    return own
  elseif mode == "upstream" or mode == "tracking" then
    if upstream.ref == "" then
      return nil,
        ("push.default is upstream and %s has none; pick one with %s"):format(
          branch,
          ui.key("set_upstream", ":Kiln git branch --set-upstream-to")
        )
    elseif upstream.remote ~= remote then
      return nil,
        ("push.default is upstream, but %s pushes to %s, not to %s"):format(
          branch,
          remote,
          upstream.name
        )
    end
    return upstream.ref
  end
  -- simple: to another remote than the upstream's as current does, else
  -- only to an upstream of the same name.
  if upstream.remote ~= remote or upstream.ref == own then
    return own
  end
  return nil,
    ("%s and its upstream %s have different names; pick another upstream with %s, or set push.default"):format(
      branch,
      upstream.name,
      ui.key("set_upstream", ":Kiln git branch --set-upstream-to")
    )
end

---Push the current branch, or the local branch `target`; when `force`, with
---the lease option, after asking: it replaces what others see, so it asks
---even when `confirm_discard` is off. Only that branch is pushed, where git push would send it
---if it were current (see push_destination), or through remote.<name>.push
---when the remote has it. A branch without an upstream nor a push remote is
---pushed to the only remote, or one picked, and the upstream is set.
---@param repo kiln.Repo
---@param force? boolean
---@param target? kiln.Branch
function M.push(repo, force, target)
  if not idle(repo) then
    return
  end
  if target and target.remote then
    ui.notify(
      ("%s is a remote branch; %s and %s push local branches"):format(
        target.name,
        ui.key("push"),
        ui.key("push_force")
      ),
      vim.log.levels.WARN
    )
    return
  end
  async.run(function()
    local function read(args)
      return repo:git(args, { read = true })
    end
    -- Not --short, which gives "heads/x" when a tag x exists too.
    local current = vim
      .trim(read({ "symbolic-ref", "-q", "HEAD" }).stdout)
      :match("^refs/heads/(.+)$") or ""
    local branch = target and target.name or current
    if branch == "" then
      ui.notify(
        ("HEAD is detached; switch to a branch with %s to push"):format(
          ui.key("switch_branch", ":Kiln git switch")
        ),
        vim.log.levels.WARN
      )
      return
    end
    if force and vim.fn.confirm(("Force push %s?"):format(branch), "&Yes\n&No", 2) ~= 1 then
      return
    end
    local args = { "push" }
    if force then
      table.insert(args, "--force-with-lease")
    end
    local f = vim.split(
      read({
        "for-each-ref",
        "--format=%(push:remotename)%00%(upstream:remotename)%00%(upstream:remoteref)%00%(upstream:short)",
        "refs/heads/" .. branch,
      }).stdout:gsub("\n$", ""),
      "\0",
      { plain = true }
    )
    local function push_to(name)
      if name then
        local ref = "refs/heads/" .. branch
        M.run_remote(repo, vim.list_extend(args, { "--set-upstream", name, ref }), "pushing")
      end
    end
    local remote = f[1] or ""
    local mode = vim.trim(read({ "config", "--get", "push.default" }).stdout)
    mode = mode ~= "" and mode or "simple"
    if mode == "nothing" then
      ui.notify(
        ("push.default is nothing; push %s with :Kiln git push"):format(branch),
        vim.log.levels.WARN
      )
      return
    end
    -- One branch is pushed, the current one included, never a bare git push:
    -- with push.default matching or remote.<name>.push, that pushes other
    -- branches too, and with the lease rewinds those behind their remote.
    if remote ~= "" and read({ "config", "--get", "remote." .. remote .. ".push" }).code == 0 then
      -- Without a destination, git maps the branch through remote.<name>.push.
      vim.list_extend(args, { remote, "refs/heads/" .. branch })
      M.run_remote(repo, args, "pushing")
      return
    end
    if remote ~= "" and f[2] == "" and mode == "simple" then
      -- Without an upstream, simple pushes like current only to another
      -- remote than the one the branch fetches from (origin unless set).
      -- To that one git push refuses and asks for an upstream: set it.
      local fetch = vim.trim(read({ "config", "--get", "branch." .. branch .. ".remote" }).stdout)
      if remote == (fetch ~= "" and fetch or "origin") then
        push_to(remote)
        return
      end
    end
    if remote ~= "" then
      local dest, why = M.push_destination(branch, remote, {
        mode = mode,
        remote = f[2] or "",
        ref = f[3] or "",
        name = f[4] or "",
      })
      if not dest then
        ui.notify(why or "", vim.log.levels.WARN)
        return
      end
      -- Named in full: git push would otherwise decide again, for HEAD.
      vim.list_extend(args, { remote, "refs/heads/" .. branch .. ":" .. dest })
      M.run_remote(repo, args, "pushing")
      return
    end
    local list = remotes(repo)
    if #list == 0 then
      ui.notify("no remote to push to; add one with :Kiln git remote add", vim.log.levels.WARN)
    elseif #list == 1 then
      push_to(list[1])
    else
      vim.ui.select(
        list,
        { prompt = ("Push %s to: "):format(branch), kind = "kiln.remote" },
        push_to
      )
    end
  end)
end

---@param path string
---@return string? first line of the file, nil when it does not exist
local function first_line(path)
  local ok, lines = pcall(vim.fn.readfile, path, "", 1)
  if ok and lines[1] then
    return vim.trim(lines[1])
  end
end

local OPERATIONS = {
  { "rebase-merge", "rebase" },
  -- git am keeps its state in rebase-apply too, and marks it as its own.
  { "rebase-apply/applying", "am" },
  { "rebase-apply", "rebase" },
  { "MERGE_HEAD", "merge" },
  { "CHERRY_PICK_HEAD", "cherry-pick" },
  { "REVERT_HEAD", "revert" },
  -- A cherry-pick or revert of several commits that is still under way after
  -- one of them was committed by hand: its *_HEAD is gone, its todo list is
  -- not. The first line of the list says which of the two it is.
  { "sequencer/todo", "sequencer" },
  { "BISECT_LOG", "bisect" },
}

---Name of the operation in progress (rebase, merge and so on), if any.
---@param root string
---@param exec fun(args: string[]): kiln.GitResult runs git, from inside kiln.async.run
---@return string?
function M.operation(root, exec)
  local args = { "rev-parse" }
  for _, op in ipairs(OPERATIONS) do
    vim.list_extend(args, { "--git-path", op[1] })
  end
  local paths = vim.split(vim.trim(exec(args).stdout), "\n", { plain = true })
  for i, op in ipairs(OPERATIONS) do
    local p = paths[i]
    if p and p ~= "" then
      if not vim.startswith(p, "/") then
        p = vim.fs.joinpath(root, p)
      end
      if vim.uv.fs_stat(p) then
        if op[2] ~= "sequencer" then
          return op[2]
        end
        local line = first_line(p)
        return line and line:match("^revert") and "revert" or "cherry-pick"
      end
    end
  end
end

---What `rr`, `rs` and `ra` can do with each operation.
local STEPS = {
  rebase = { continue = true, skip = true, abort = true },
  am = { continue = true, skip = true, abort = true },
  ["cherry-pick"] = { continue = true, skip = true, abort = true },
  revert = { continue = true, skip = true, abort = true },
  merge = { continue = true, abort = true },
}

---@class kiln.OperationProgress
---@field step? string "2/5" for a rebase
---@field commit? string hash of the commit being applied, where the operation stopped
---@field message? string first line of the merge message
---@field branch? string the branch a rebase rewrites, such as "main"; nil on a detached HEAD

---Where the operation `op` stands, read from the git directory `gitdir`.
---@param gitdir string absolute path of the git directory
---@param op string as returned by M.operation()
---@return kiln.OperationProgress
function M.progress(gitdir, op)
  local function read(name)
    return first_line(vim.fs.joinpath(gitdir, name))
  end
  if op == "rebase" then
    local head = read("rebase-merge/head-name") or read("rebase-apply/head-name")
    local branch = head and head:match("^refs/heads/(.+)$")
    local msgnum, last = read("rebase-merge/msgnum"), read("rebase-merge/end")
    if msgnum then
      local commit = read("rebase-merge/stopped-sha")
      if not commit then
        -- The last line done is the one being applied.
        local ok, done = pcall(vim.fn.readfile, vim.fs.joinpath(gitdir, "rebase-merge/done"))
        for _, l in ipairs(ok and done or {}) do
          commit = l:match("^%a+ (%x+)") or commit
        end
      end
      return { step = msgnum .. "/" .. last, commit = commit, branch = branch }
    end
    local next, total = read("rebase-apply/next"), read("rebase-apply/last")
    return {
      step = next and total and (next .. "/" .. total) or nil,
      commit = read("rebase-apply/original-commit"),
      branch = branch,
    }
  elseif op == "am" then
    local next, total = read("rebase-apply/next"), read("rebase-apply/last")
    return { step = next and total and (next .. "/" .. total) or nil }
  elseif op == "cherry-pick" then
    return { commit = read("CHERRY_PICK_HEAD") }
  elseif op == "revert" then
    return { commit = read("REVERT_HEAD") }
  elseif op == "merge" then
    return { message = read("MERGE_MSG") }
  end
  return {}
end

---The key of `what` for the operation `op`, or the command where none.
---@param op string
---@param what "continue"|"skip"|"abort"
---@param view? "status"|"log"|"branch"|"diff"
---@return string
local function step_key(op, what, view)
  return ui.key(what, (":Kiln git %s --%s"):format(op, what), view)
end

---The keys hint shown next to the operation in progress in the status view.
---@param op string
---@param stopped? boolean a cherry-pick or revert stopped on a commit; once
---  that commit is committed by hand, there is nothing left to skip
---@return string
function M.step_hint(op, stopped)
  local steps = STEPS[op]
  if not steps then
    return ("  (:Kiln git %s ...)"):format(op)
  end
  local whats = { "continue" }
  if steps.skip and (stopped or (op ~= "cherry-pick" and op ~= "revert")) then
    table.insert(whats, "skip")
  end
  table.insert(whats, "abort")
  local parts = vim.tbl_map(function(what)
    local key = step_key(op, what, "status")
    return vim.startswith(key, ":") and key or (key .. " " .. what)
  end, whats)
  return "  (" .. table.concat(parts, ", ") .. ")"
end

---How to go on with the operation `op` that stopped: "continue with rr or
---abort with ra".
---@param op string
---@return string
function M.go_on(op)
  return ("continue with %s or abort with %s"):format(
    step_key(op, "continue"),
    step_key(op, "abort")
  )
end

---Whether a rebase is in progress in `repo`. Inside kiln.async.run.
---@param repo kiln.Repo
---@return boolean
function M.rebasing(repo)
  return M.operation(repo.root, function(args)
    return repo:git(args, { read = true })
  end) == "rebase"
end

---Say that `what`, a rebase kiln ran, stopped, or that it did not start.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param res kiln.GitResult
---@param before string HEAD before the rebase started
---@param what string such as "the rebase onto main"
function M.say_stopped(repo, res, before, what)
  if not M.rebasing(repo) then
    ui.notify(("%s did not start: %s"):format(what, git.summary(res)), vim.log.levels.WARN)
    return
  end
  ui.notify(
    ("%s stopped: %s\nResolve it, then %s; HEAD was %s"):format(
      what,
      git.summary(res),
      M.go_on("rebase"),
      before
    ),
    vim.log.levels.WARN
  )
end

---Continue, skip or abort the operation in progress: a rebase, git am,
---cherry-pick, revert or merge.
---@param repo kiln.Repo
---@param what "continue"|"skip"|"abort"
function M.step(repo, what)
  if not idle(repo) then
    return
  end
  async.run(function()
    local op = M.operation(repo.root, function(args)
      return repo:git(args, { read = true })
    end)
    if not op then
      ui.notify("nothing in progress")
      return
    end
    -- A rebase that stopped on a fixup commit, as cF makes, asks for the
    -- message when it continues, which only fixup commits leave as it was.
    gitcmd.run(repo, { op, "--" .. what }, { plain_fixups = op == "rebase" })
  end)
end

---Cherry-pick `commits` (oldest first) onto HEAD.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
function M.cherry_pick(repo, commits)
  if not idle(repo) then
    return
  end
  local args = { "cherry-pick" }
  for _, c in ipairs(commits) do
    table.insert(args, c.hash)
  end
  async.run(function()
    gitcmd.run(repo, args)
  end)
end

return M
