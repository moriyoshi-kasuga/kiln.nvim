-- Rewriting the history of HEAD from the commits shown in a view: folding
-- staged changes into a commit, dropping, rewording, editing and moving
-- commits, and taking changes out of a commit. Commits after the rewritten
-- one are rebased, with uncommitted changes set aside by --autostash. A
-- rebase that stops (on a conflict, for example) is left for the user to
-- continue or abort from the status view.
local async = require("kiln.async")
local git = require("kiln.git")
local gitcmd = require("kiln.gitcmd")
local ops = require("kiln.ops")
local picks_mod = require("kiln.picks")
local ui = require("kiln.ui")

local idle = gitcmd.idle

local M = {}

---@param msg string
local function warn(msg)
  ui.notify(msg, vim.log.levels.WARN)
end

---@param repo kiln.Repo
---@param args string[]
---@param opts? kiln.GitOpts
---@return kiln.GitResult
local function read(repo, args, opts)
  return repo:git(args, vim.tbl_extend("force", { read = true }, opts or {}))
end

---Run a git command the user asked for and wait for it. Inside kiln.async.run.
---@param repo kiln.Repo
---@param args string[]
---@param opts? kiln.GitCmdOpts
---@return kiln.GitResult
local function run(repo, args, opts)
  return async.await(function(cb)
    gitcmd.run(repo, args, vim.tbl_extend("force", opts or {}, { on_exit = cb }))
  end)
end

---Whether no rewrite runs in `repo`; says so when one does. A rewrite
---pressed meanwhile is refused rather than waiting: pressed again once the
---first has finished, it acts on the new history.
---@param repo kiln.Repo
---@return boolean
local function free(repo)
  if repo.busy > 0 then
    warn("kiln is rewriting the history; wait for it to finish")
    return false
  end
  return true
end

---Run `fn` in a coroutine with the repository busy, unless a rewrite runs:
---keys pressed again meanwhile wait for the views to show the new history
---(see kiln.mappings). Rewrites that wait for a message to be edited (rw)
---run through `unheld` instead, since they wait for the user.
---@param repo kiln.Repo
---@param fn fun()
local function held(repo, fn)
  if not free(repo) then
    return
  end
  repo.busy = repo.busy + 1
  async.run(fn, function()
    repo.busy = repo.busy - 1
  end)
end

---Run `fn` in a coroutine, unless a rewrite runs.
---@param repo kiln.Repo
---@param fn fun()
local function unheld(repo, fn)
  if free(repo) then
    async.run(fn)
  end
end

---@param repo kiln.Repo
---@param rev string
---@return string? hash
local function resolve(repo, rev)
  local res = read(repo, { "rev-parse", "--verify", "-q", rev .. "^{commit}" })
  return res.code == 0 and vim.trim(res.stdout) or nil
end

---@param repo kiln.Repo
---@param c kiln.Commit
---@return boolean
local function is_merge(repo, c)
  local res = read(repo, { "rev-list", "--parents", "-n", "1", c.hash })
  return #vim.split(vim.trim(res.stdout), " ", { plain = true }) > 2
end

---@param repo kiln.Repo
---@return boolean
local function has_staged(repo)
  return read(repo, { "diff", "--cached", "--quiet" }).code ~= 0
end

---@param repo kiln.Repo
---@return string
local function head_short(repo)
  return vim.trim(read(repo, { "rev-parse", "--short", "HEAD" }).stdout)
end

---What `c` became after a rewrite of it and the commits after it, which
---leaves its parent alone: the child of that parent on the way to HEAD.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param c kiln.Commit
---@return kiln.Commit?
local function rewritten(repo, c)
  local parent = resolve(repo, c.hash .. "^")
  local args = parent and { "rev-list", "--reverse", "--ancestry-path", parent .. "..HEAD" }
    or { "rev-list", "--reverse", "HEAD" }
  local hash = read(repo, args).stdout:match("^%x+")
  if not hash then
    return nil
  end
  return {
    hash = hash,
    short = vim.trim(read(repo, { "rev-parse", "--short", hash }).stdout),
    subject = vim.trim(read(repo, { "log", "-1", "--format=%s", hash }).stdout),
  }
end

---@param repo kiln.Repo
---@param commits kiln.Commit[]
---@return kiln.Commit oldest the one with the fewest ancestors
local function oldest(repo, commits)
  local best, best_n
  for _, c in ipairs(commits) do
    local n = tonumber(vim.trim(read(repo, { "rev-list", "--count", c.hash }).stdout)) or 0
    if not best_n or n < best_n then
      best, best_n = c, n
    end
  end
  return best
end

---The argument that makes a rebase start right before `c`.
---@param repo kiln.Repo
---@param c kiln.Commit
---@return string
local function base_of(repo, c)
  return resolve(repo, c.hash .. "^") and (c.hash .. "^") or "--root"
end

---Whether an operation such as a merge stands in the way of a rewrite; says
---so when one does. A rebase that stopped leaves HEAD to amend or reset, as
---when it stops on an edit line to split a commit, but not a second rebase.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param head_only boolean the rewrite amends or resets HEAD without a rebase
---@return boolean
local function blocked(repo, head_only)
  local op = ops.operation(repo.root, function(args)
    return read(repo, args)
  end)
  if not op or (op == "rebase" and head_only) then
    return false
  end
  local how = op == "bisect" and "end it with :Kiln git bisect reset" or ops.go_on(op)
  warn(("%s %s is in progress; finish it first: %s"):format(op == "am" and "an" or "a", op, how))
  return true
end

---Checks before rewriting `commits`: all of them in the history of HEAD, and
---no merge commit unless `merges`.
---Unless the todo list is `shown`, a rebase that would redo a merge commit is
---refused too: it merges the parents again, which loses what only the merge
---commit holds, such as a conflict resolved by hand. A rebase whose todo list
---is shown is left to git, as `git rebase -i` in a terminal.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
---@param what string verb for the messages, such as "drop"
---@param merges? boolean merge commits are fine
---@param shown? boolean the todo list of the rebase is shown
---@return kiln.Commit? oldest
local function check(repo, commits, what, merges, shown)
  if not idle(repo) then
    return nil
  end
  for _, c in ipairs(commits) do
    if read(repo, { "merge-base", "--is-ancestor", c.hash, "HEAD" }).code ~= 0 then
      warn(c.short .. " is not in the history of HEAD")
      return nil
    end
    if not merges and is_merge(repo, c) then
      warn(("cannot %s a merge commit"):format(what))
      return nil
    end
  end
  local first = oldest(repo, commits)
  local head_only = not shown and first.hash == resolve(repo, "HEAD")
  local running = gitcmd.active(repo)
  if running then
    warn(("%s is running; wait for it to finish"):format(running))
    return nil
  end
  -- Of the rewrites, amending and taking changes out of HEAD go without a
  -- rebase; the others rebase even when they act on HEAD alone.
  if blocked(repo, head_only and (what == "amend" or what == "uncommit" or what == "discard")) then
    return nil
  end
  -- HEAD alone is amended or reset, without a rebase.
  if not shown and not head_only then
    local range = resolve(repo, first.hash .. "^") and (first.hash .. "^..HEAD") or "HEAD"
    local merge = vim.trim(read(repo, { "rev-list", "--merges", "-n", "1", range }).stdout)
    if merge ~= "" then
      warn(
        ("cannot %s %s: the rebase would redo the merge commit %s and lose what only it holds; rebase it by hand"):format(
          what,
          first.short,
          merge:sub(1, 7)
        )
      )
      return nil
    end
  end
  return first
end

---Index of the todo line that picks `c`.
---@param lines string[]
---@param c { hash: string }
---@return integer?
local function todo_line(lines, c)
  for i, l in ipairs(lines) do
    local hash = l:match("^pick (%x+)") or l:match("^p (%x+)")
    if hash and vim.startswith(c.hash, hash) then
      return i
    end
  end
end

---Say that the rebase of an operation stopped, or that it did not start.
---@param repo kiln.Repo
---@param res kiln.GitResult
---@param before string HEAD before the operation started
local function stopped(repo, res, before)
  ops.say_stopped(repo, res, before, "the rebase")
end

---The last line of the todo list of a rebase of kiln: it copies the list of
---the commits the rebase replaced, which git removes when the rebase ends,
---to Repo:rewrites_file(), for the views to keep them expanded. It runs
---when the rebase finishes, also after a stop and `git rebase --continue`.
---It cannot fail the rebase: a list that is missing, or a file that cannot
---be written, such as after Neovim has exited, is skipped. The copy is
---renamed into place, so that the file is never read half written.
---@param repo kiln.Repo
---@return string
local function copy_rewrites(repo)
  local function quote(s)
    return "'" .. s:gsub("'", [['\'']]) .. "'"
  end
  local dest = repo:rewrites_file()
  local part = quote(dest .. ".part")
  return ([[exec { cp "$(git rev-parse --git-path rebase-merge/rewritten-list)" %s && mv %s %s; } 2>/dev/null || :]]):format(
    part,
    part,
    quote(dest)
  )
end

---What is staged, to put back with `restore_index` when a rebase ends
---without changing HEAD; nil when nothing is staged. --autostash puts the
---changes back unstaged, which is what git does after a rebase that ran,
---but a rebase that was refused or given up should leave them as they were.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@return { head: string, tree: string }?
local function staged_index(repo)
  if not has_staged(repo) then
    return nil
  end
  local head = resolve(repo, "HEAD")
  local res = repo:git({ "write-tree" })
  if not head or res.code ~= 0 then
    return nil
  end
  return { head = head, tree = vim.trim(res.stdout) }
end

---Put back the index that `staged_index` saved, when no rebase is in
---progress and HEAD has not moved: the rebase was refused or aborted, and
---git has put the changes back in the worktree.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param saved? { head: string, tree: string }
local function restore_index(repo, saved)
  if not saved or ops.rebasing(repo) or resolve(repo, "HEAD") ~= saved.head then
    return
  end
  if repo:git({ "read-tree", saved.tree }).code == 0 then
    repo:git({ "update-index", "-q", "--refresh" })
  end
end

---Rebase the commits from `first` on, editing the todo list with `todo`.
---A rebase that does not start, because `todo` refuses it, leaves staged
---changes staged. The second result is for `restore_index` after an abort.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param first kiln.Commit
---@param todo fun(lines: string[]): string[]?
---@param opts? kiln.GitCmdOpts
---@return kiln.GitResult
---@return { head: string, tree: string }? saved
local function rebase(repo, first, todo, opts)
  local saved = staged_index(repo)
  local edit = todo
  todo = function(lines)
    local out = edit(lines)
    if out then
      table.insert(out, copy_rewrites(repo))
    end
    return out
  end
  local res = run(
    repo,
    -- The todo list is not shown, so it does only what was asked: no fixup
    -- commits squashed by rebase.autoSquash. A later commit that the change
    -- leaves empty, such as one that removed lines taken out of an older
    -- commit, is dropped instead of stopping the rebase, as a rebase without
    -- a todo list does. Commits that were empty before are kept.
    {
      "rebase",
      "--interactive",
      "--autostash",
      "--rebase-merges",
      "--no-autosquash",
      "--empty=drop",
      base_of(repo, first),
    },
    vim.tbl_extend("force", opts or {}, { todo = todo })
  )
  if res.code ~= 0 then
    restore_index(repo, saved)
  end
  return res, saved
end

---Set the todo line of each of `commits` to `action`.
---@param commits kiln.Commit[]
---@param action string
---@return fun(lines: string[]): string[]?
local function set_action(commits, action)
  return function(lines)
    for _, c in ipairs(commits) do
      local i = todo_line(lines, c)
      if not i then
        return nil
      end
      lines[i] = lines[i]:gsub("^%a+", action, 1)
    end
    return lines
  end
end

-- The commits that fixup() makes, as `git commit` makes them: the arguments
-- before the hash, and the word for the messages.
local MARKED = {
  fixup = { args = { "--fixup=" }, word = "fixup" },
  squash = { args = { "--no-edit", "--squash=" }, word = "squash" },
}

---Create a "fixup!" commit for `commit` from the staged changes, or with
---`kind` "squash" a "squash!" commit.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param kind? "fixup"|"squash"
function M.fixup(repo, commit, kind)
  local marked = MARKED[kind or "fixup"]
  unheld(repo, function()
    if not idle(repo) then
      return
    end
    local args = { "commit" }
    for i, a in ipairs(marked.args) do
      table.insert(args, i == #marked.args and (a .. commit.hash) or a)
    end
    local res = run(repo, args)
    if res.code == 0 then
      ui.notify(("created %s for %s %s"):format(marked.word, commit.short, commit.subject))
    else
      ui.notify(marked.word .. " failed: " .. git.summary(res), vim.log.levels.ERROR)
    end
  end)
end

---Whether `text`, a patch applied to `commit` (backwards with `reverse`),
---leaves nothing of it: the result is the tree of `from`. Worked out in a
---temporary index.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param from string the parent, or the empty tree
---@param text string
---@param reverse? boolean
---@return boolean
local function empties(repo, commit, from, text, reverse)
  local index = vim.fn.tempname()
  local env = { GIT_INDEX_FILE = index }
  local args = { "apply", "--cached", "--whitespace=nowarn", "-" }
  if reverse then
    table.insert(args, 3, "-R")
  end
  local ok = read(repo, { "read-tree", commit.hash }, { env = env }).code == 0
    and read(repo, args, { env = env, stdin = text }).code == 0
  local tree = ok and vim.trim(read(repo, { "write-tree" }, { env = env }).stdout)
  os.remove(index)
  return ok and tree == vim.trim(read(repo, { "rev-parse", from .. "^{tree}" }).stdout)
end

---Fold the index into `commit`: HEAD is amended, an older commit gets a
---fixup commit, which a rebase moves and squashes right after it. Other
---fixup commits stay (no --autosquash). With `squash`, the commit is a
---squash commit, HEAD included, and the rebase opens the joined messages.
---Inside kiln.async.run.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param before string HEAD before the operation started
---@param squash? boolean
---@param opts? kiln.GitCmdOpts for the rebase
---@return boolean ok
---@return kiln.GitResult? res of a rebase that failed
local function fold(repo, commit, before, squash, opts)
  if not squash and commit.hash == resolve(repo, "HEAD") then
    local res = run(repo, { "commit", "--amend", "--no-edit" })
    if res.code ~= 0 then
      ui.notify("amend failed: " .. git.summary(res), vim.log.levels.ERROR)
      return false
    end
    local new = resolve(repo, "HEAD")
    if new then
      repo:carry({ [commit.hash] = new })
    end
    return true
  end
  local word = squash and "squash" or "fixup"
  local res = run(
    repo,
    squash and { "commit", "--no-edit", "--squash=" .. commit.hash }
      or { "commit", "--fixup=" .. commit.hash }
  )
  if res.code ~= 0 then
    ui.notify(word .. " failed: " .. git.summary(res), vim.log.levels.ERROR)
    return false
  end
  local fixup = { hash = resolve(repo, "HEAD") or "" }
  res = rebase(repo, commit, function(lines)
    local from, to = todo_line(lines, fixup), todo_line(lines, commit)
    if not from or not to then
      return nil
    end
    -- Where --autosquash puts it: before the update-ref line of a branch at
    -- `commit`, so that the branch follows.
    table.remove(lines, from)
    table.insert(lines, to + 1, word .. " " .. fixup.hash)
    return lines
  end, opts)
  if res.code ~= 0 then
    return false, res
  end
  return true
end

---Fold the staged changes into `commit` and rewrite the history after it.
---`on_done` gets the new hash of the commit.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param on_done? fun(hash: string)
function M.amend(repo, commit, on_done)
  held(repo, function()
    if not check(repo, { commit }, "amend", true) then
      return
    end
    if not has_staged(repo) then
      ui.notify("nothing staged")
      return
    end
    local before = head_short(repo)
    local ok, res = fold(repo, commit, before)
    if ok then
      local new = rewritten(repo, commit) or commit
      ui.notify(
        ("amended %s %s (was %s); HEAD was %s"):format(new.short, new.subject, commit.short, before)
      )
      if on_done then
        on_done(new.hash)
      end
    elseif res then
      stopped(repo, res, before)
    end
  end)
end

---Fold the staged changes into `commit` as a squash commit, with the joined
---messages open for editing. Closing them without writing gives up the
---rebase and leaves the squash commit at HEAD. `on_done` gets the new hash
---of the commit.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param on_done? fun(hash: string)
function M.squash(repo, commit, on_done)
  unheld(repo, function()
    if not check(repo, { commit }, "squash into") then
      return
    end
    if not has_staged(repo) then
      ui.notify("nothing staged")
      return
    end
    local before = head_short(repo)
    local opened, written = false, false
    local ok, res = fold(repo, commit, before, true, {
      on_edit = function(buf)
        opened = true
        vim.api.nvim_create_autocmd("BufWriteCmd", {
          buffer = buf,
          callback = function()
            written = true
          end,
        })
      end,
    })
    if ok then
      local new = rewritten(repo, commit) or commit
      ui.notify(
        ("squashed into %s %s (was %s); HEAD was %s"):format(
          new.short,
          new.subject,
          commit.short,
          before
        )
      )
      if on_done then
        on_done(new.hash)
      end
    elseif res and opened and not written and ops.rebasing(repo) then
      local ab = repo:git({ "rebase", "--abort" }, { user = true })
      if ab.code == 0 then
        ui.notify(
          "squash given up: the message buffer was closed without writing;"
            .. " the squash! commit stays at HEAD"
        )
      else
        stopped(repo, res, before)
      end
    elseif res then
      stopped(repo, res, before)
    end
    repo:refresh_views()
  end)
end

---Start an interactive rebase onto `base`, with the todo list open for
---editing; `:w` starts it. `what` names it in the messages, such as
---"from 1234567 subject". Inside kiln.async.run.
---@param repo kiln.Repo
---@param base string
---@param what string
local function interactive(repo, base, what)
  local before = head_short(repo)
  -- --autosquash: the todo list is shown, so the fixup commits it moves
  -- next to their commits are seen and can be put back. That is where ci
  -- leaves its fixup commit when its own rebase does not start.
  local args = { "rebase", "--interactive", "--autostash", "--autosquash", base }
  gitcmd.run(repo, args, {
    on_exit = function(res)
      local rebasing = ops.rebasing(repo)
      if rebasing and res.code == 0 then
        -- Stopped where the todo list said: edit or break.
        ui.notify(("the rebase stopped; %s; HEAD was %s"):format(ops.go_on("rebase"), before))
      elseif rebasing then
        stopped(repo, res, before)
      elseif res.code == 0 then
        ui.notify(("rebased %s; HEAD was %s"):format(what, before))
      elseif res.stderr:find("problem with the editor", 1, true) then
        -- The todo list was closed without writing, which cancels.
        ui.notify("rebase cancelled: the todo list was closed without writing")
      else
        ui.notify(
          ("git %s failed: %s"):format(table.concat(args, " "), git.summary(res)),
          vim.log.levels.ERROR
        )
      end
    end,
  })
end

---Start an interactive rebase of the commits from `commit` on, with the todo
---list open for editing; `:w` starts it.
---@param repo kiln.Repo
---@param commit kiln.Commit
function M.interactive(repo, commit)
  unheld(repo, function()
    if check(repo, { commit }, "rebase", true, true) then
      interactive(repo, base_of(repo, commit), ("from %s %s"):format(commit.short, commit.subject))
    end
  end)
end

---Start an interactive rebase onto `rev`, such as `@{upstream}`, with the
---todo list open for editing.
---@param repo kiln.Repo
---@param rev string
function M.interactive_onto(repo, rev)
  unheld(repo, function()
    if not idle(repo) then
      return
    end
    local running = gitcmd.active(repo)
    if running then
      warn(("%s is running; wait for it to finish"):format(running))
      return
    end
    if blocked(repo, false) then
      return
    end
    if not resolve(repo, rev) then
      warn(("the current branch has no %s"):format(rev))
      return
    end
    interactive(repo, rev, "onto " .. rev)
  end)
end

---Drop `commits` from the history, after asking unless `confirm_discard` is
---off.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
function M.drop(repo, commits)
  held(repo, function()
    local first = check(repo, commits, "drop")
    if not first then
      return
    end
    -- Dropped by a rebase, every commit would leave an empty one behind.
    if
      not resolve(repo, first.hash .. "^")
      and tonumber(vim.trim(read(repo, { "rev-list", "--count", "HEAD" }).stdout)) == #commits
    then
      warn("cannot drop every commit of the branch")
      return
    end
    local what = #commits == 1 and ("%s %s"):format(commits[1].short, commits[1].subject)
      or ("%d commits"):format(#commits)
    if not ui.confirm_discard(("Drop %s?"):format(what)) then
      return
    end
    local before = head_short(repo)
    local res = rebase(repo, first, set_action(commits, "drop"))
    if res.code == 0 then
      ui.notify(("dropped %s; HEAD was %s"):format(what, before))
    else
      stopped(repo, res, before)
    end
  end)
end

---Reword `commit`: its message opens for editing. `on_done` gets the new
---hash of the commit.
---@param repo kiln.Repo
---@param commit kiln.Commit
---@param on_done? fun(hash: string)
function M.reword(repo, commit, on_done)
  unheld(repo, function()
    if not check(repo, { commit }, "reword") then
      return
    end
    -- Closing the message buffer without writing gives up the whole reword,
    -- as closing the commit buffer gives up a commit.
    local before = head_short(repo)
    local opened, written = false, false
    local res, saved = rebase(repo, commit, set_action({ commit }, "reword"), {
      on_edit = function(buf)
        opened = true
        vim.api.nvim_create_autocmd("BufWriteCmd", {
          buffer = buf,
          callback = function()
            written = true
          end,
        })
      end,
    })
    local new = res.code == 0 and rewritten(repo, commit)
    if res.code == 0 then
      new = new or commit
      ui.notify(
        ("reworded %s %s (was %s); HEAD was %s"):format(
          new.short,
          new.subject,
          commit.short,
          before
        )
      )
    elseif opened and not written then
      local ab = repo:git({ "rebase", "--abort" }, { user = true })
      if ab.code == 0 then
        restore_index(repo, saved)
        ui.notify("reword aborted: the message buffer was closed without writing")
      else
        stopped(repo, res, before)
      end
    else
      stopped(repo, res, before)
    end
    if new and on_done then
      on_done(new.hash)
    else
      repo:refresh_views()
    end
  end)
end

---Rebase up to `commit` and stop there for editing it.
---@param repo kiln.Repo
---@param commit kiln.Commit
function M.edit(repo, commit)
  held(repo, function()
    if not check(repo, { commit }, "edit") then
      return
    end
    local before = head_short(repo)
    local res = rebase(repo, commit, set_action({ commit }, "edit"))
    if res.code == 0 then
      ui.notify(
        ("stopped at %s %s; amend it, then %s; HEAD was %s"):format(
          commit.short,
          commit.subject,
          ops.go_on("rebase"),
          before
        )
      )
    else
      stopped(repo, res, before)
    end
  end)
end

---The command of a todo line, with abbreviations spelled out; nil for blank
---lines and comments.
---@param line string
---@return string?
local function todo_command(line)
  local cmd = line:match("^%s*([^%s#]%S*)")
  local full = { p = "pick", l = "label", t = "reset", m = "merge", u = "update-ref" }
  return cmd and (full[cmd] or cmd)
end

---Reorder a todo list so that `commits` trade places with `other`, their
---parent (`dir` 1) or child (`dir` -1). The branches that update-ref lines
---name stay where they are relative to `other`, so only the moved commits
---change the branch they are on. Returns nil and the reason when the move
---cannot be expressed. Exported for the tests.
---@param lines string[]
---@param commits { hash: string }[]
---@param other { hash: string }
---@param dir 1|-1
---@return string[]? lines
---@return string? reason
function M.move_todo(lines, commits, other, dir)
  local sel = {}
  for _, c in ipairs(commits) do
    local i = todo_line(lines, c)
    if not i then
      return nil, "only commits of the current branch without merges in between can be moved"
    end
    table.insert(sel, i)
  end
  table.sort(sel)
  local o = todo_line(lines, other)
  if not o then
    return nil, "cannot move across a merge"
  end
  local first, last = sel[1], sel[#sel]
  local inside = {}
  for _, i in ipairs(sel) do
    inside[i] = true
  end
  for i = first, last do
    local cmd = todo_command(lines[i])
    if not inside[i] and cmd then
      if cmd == "pick" then
        return nil, "only consecutive commits can be moved"
      elseif cmd == "update-ref" then
        local ref = lines[i]:match("^%S+%s+refs/heads/(%S+)") or lines[i]:match("^%S+%s+(%S+)")
        return nil,
          ("the branch %s ends inside the selection; use %s to move across it"):format(
            ref,
            ui.key("rebase_interactive")
          )
      else
        return nil, "cannot move across a merge"
      end
    end
  end
  -- Between the selection and the other commit only update-ref lines may be.
  local from, to = dir == 1 and o + 1 or last + 1, dir == 1 and first - 1 or o - 1
  if (dir == 1 and o > first) or (dir == -1 and o < last) then
    return nil, "cannot move across a merge"
  end
  local refs = {}
  for i = from, to do
    local cmd = todo_command(lines[i])
    if cmd and cmd ~= "update-ref" then
      return nil, "cannot move across a merge"
    end
    table.insert(refs, lines[i])
  end
  local block = vim.list_slice(lines, first, last)
  local moved = {}
  if dir == 1 then
    -- other, refs, block become block, other, refs
    vim.list_extend(moved, block)
    table.insert(moved, lines[o])
    vim.list_extend(moved, refs)
  else
    -- block, refs, other become refs, other, block
    vim.list_extend(moved, refs)
    table.insert(moved, lines[o])
    vim.list_extend(moved, block)
  end
  local start = math.min(o, first)
  for k, l in ipairs(moved) do
    lines[start + k - 1] = l
  end
  return lines
end

---Move `commits` (consecutive, newest first as in a view) one step down
---(`dir` 1, older) or up (`dir` -1, newer) in the history. `on_done` gets the
---new hash of `follow` when the move succeeded.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
---@param dir 1|-1
---@param follow kiln.Commit
---@param on_done fun(hash: string)
function M.move(repo, commits, dir, follow, on_done)
  held(repo, function()
    -- check() below refuses these too, but the commits are looked up first.
    for _, c in ipairs(commits) do
      if read(repo, { "merge-base", "--is-ancestor", c.hash, "HEAD" }).code ~= 0 then
        warn(c.short .. " is not in the history of HEAD")
        return
      end
    end
    local first = oldest(repo, commits)
    local newest = commits[1]
    for _, c in ipairs(commits) do
      if
        c ~= first
        and read(repo, { "merge-base", "--is-ancestor", newest.hash, c.hash }).code == 0
      then
        newest = c
      end
    end
    -- The commit the selection trades places with.
    local other
    if dir == 1 then
      local parent = resolve(repo, first.hash .. "^")
      if not parent then
        warn("already the first commit")
        return
      end
      other = { hash = parent }
    else
      local head = resolve(repo, "HEAD")
      if newest.hash == head then
        warn("already the latest commit")
        return
      end
      local child = vim
        .trim(read(repo, { "rev-list", "--reverse", "--ancestry-path", newest.hash .. "..HEAD" }).stdout)
        :match("^%x+")
      other = { hash = child }
    end
    local other_c = {
      hash = other.hash,
      short = other.hash:sub(1, 7),
      subject = vim.trim(read(repo, { "log", "-1", "--format=%s", other.hash }).stdout),
    }
    local all = vim.list_extend({ other_c }, commits)
    local start = check(repo, all, "move")
    if not start then
      return
    end
    local depth =
      tonumber(vim.trim(read(repo, { "rev-list", "--count", follow.hash .. "..HEAD" }).stdout))
    local before = head_short(repo)
    local n = #commits
    local reason
    local res = rebase(repo, start, function(lines)
      local out
      out, reason = M.move_todo(lines, commits, other_c, dir)
      return out
    end)
    if reason then
      warn(reason)
      return
    elseif res.code ~= 0 then
      stopped(repo, res, before)
      return
    end
    local what = n == 1 and ("%s %s"):format(commits[1].short, commits[1].subject)
      or ("%d commits"):format(n)
    ui.notify(("moved %s %s; HEAD was %s"):format(what, dir == 1 and "down" or "up", before))
    local hash = depth and resolve(repo, ("HEAD~%d"):format(depth + dir))
    if hash then
      on_done(hash)
    end
  end)
end

---Reorder a todo list to fold `commits` into `target`, the commit right
---before them: their pick lines become `action` (fixup or
---squash). The commits must follow `target` without others in between. The
---branches that end on the way, by update-ref lines, move after the fold,
---so that they end on the folded commit, as --autosquash does. Returns nil
---and the reason when the fold cannot be expressed. Exported for the tests.
---@param lines string[]
---@param commits { hash: string }[]
---@param target { hash: string }
---@param action "fixup"|"squash"
---@return string[]? lines
---@return string? reason
function M.fold_todo(lines, commits, target, action)
  local t = todo_line(lines, target)
  if not t then
    return nil, "only commits of the current branch without merges in between can be folded"
  end
  local selected, last = {}, t
  for _, c in ipairs(commits) do
    local i = todo_line(lines, c)
    if not i then
      return nil, "only commits of the current branch without merges in between can be folded"
    end
    selected[i] = true
    last = math.max(last, i)
  end
  local out, refs = {}, {}
  for i, l in ipairs(lines) do
    local cmd = todo_command(l)
    if i <= t or i > last then
      table.insert(out, l)
    elseif selected[i] then
      table.insert(out, (l:gsub("^%a+", action, 1)))
    elseif cmd == "update-ref" then
      table.insert(refs, l)
    elseif cmd then
      return nil, "only commits that follow each other can be folded"
    end
    if i == last then
      vim.list_extend(out, refs)
    end
  end
  return out
end

-- The marks git puts before the subject of a commit to fold later.
local MARKS = { "fixup", "squash", "amend" }

---The first mark of `subject` and what follows all its marks, as git reads
---`fixup! squash! subject`; nil when it has none.
---@param subject string
---@return string? mark
---@return string rest
local function marks(subject)
  local first
  repeat
    local found = false
    for _, m in ipairs(MARKS) do
      if vim.startswith(subject, m .. "! ") then
        first = first or m
        subject = subject:sub(#m + 3)
        found = true
      end
    end
  until not found
  return first, subject
end

---The commits of `list` that a rebase with --autosquash from its first commit
---folds into it with `action`, oldest first. `list` is that commit and the
---commits after it up to HEAD, oldest first. A commit is folded into the
---first when its first mark is `action` and what follows the marks names the
---first commit as git matches it: the oldest commit with that subject, else
---the commit whose hash starts with it, else the oldest commit whose subject
---starts with it. Exported for the tests.
---@generic T: { hash: string, subject: string }
---@param list T[]
---@param action "fixup"|"squash"
---@return T[]
function M.marked_for(list, action)
  local out = {}
  for i = 2, #list do
    local mark, rest = marks(list[i].subject)
    if mark == action then
      local function find(pred)
        for j = 1, i - 1 do
          if pred(list[j]) then
            return j
          end
        end
      end
      local to = find(function(c)
        return c.subject == rest
      end)
      if not to and rest:match("^%x+$") and #rest >= 4 then
        to = find(function(c)
          return vim.startswith(c.hash, rest)
        end)
      end
      to = to or find(function(c)
        return vim.startswith(c.subject, rest)
      end)
      if to == 1 then
        table.insert(out, list[i])
      end
    end
  end
  return out
end

---Reorder a todo list to fold `commits`, wherever they are after `target`,
---right after it: their pick lines move there and become `action`, in their
---order, as --autosquash moves them. Exported for the tests.
---@param lines string[]
---@param commits { hash: string }[]
---@param target { hash: string }
---@param action "fixup"|"squash"
---@return string[]? lines
---@return string? reason
function M.gather_todo(lines, commits, target, action)
  local t = todo_line(lines, target)
  local moved, folded = {}, {}
  for _, c in ipairs(commits) do
    local i = todo_line(lines, c)
    if not (t and i) then
      return nil, "only commits of the current branch without merges in between can be folded"
    end
    moved[i] = true
    table.insert(folded, (lines[i]:gsub("^%a+", action, 1)))
  end
  local out = {}
  for i, l in ipairs(lines) do
    if not moved[i] then
      table.insert(out, l)
    end
    if i == t then
      vim.list_extend(out, folded)
    end
  end
  return out
end

---The commits after `target` up to HEAD that are marked to fold into it with
---`action`, oldest first (see M.marked_for). Inside kiln.async.run.
---@param repo kiln.Repo
---@param target kiln.Commit
---@param action "fixup"|"squash"
---@return kiln.Commit[]
local function marked_commits(repo, target, action)
  local list = {}
  local format = "--format=%H%x09%h%x09%s"
  for _, args in ipairs({
    { "log", "-1", format, target.hash },
    { "log", "--reverse", "--ancestry-path", format, target.hash .. "..HEAD" },
  }) do
    for line in read(repo, args).stdout:gmatch("[^\n]+") do
      local hash, short, subject = line:match("^(%x+)\t(%x+)\t(.*)$")
      if hash then
        table.insert(list, { hash = hash, short = short, subject = subject })
      end
    end
  end
  return M.marked_for(list, action)
end

---Fold commits into a commit, rebasing the history after it. Of `commits`,
---the oldest is the one folded into. With others, those are folded into it,
---and they must follow it without others in between. Alone, it takes the
---commits after it that are marked for it: `fixup!` commits, or `squash!`
---commits with `squash`. With `squash` false (rf) the messages of the folded
---commits are dropped and the commit keeps its own; with `squash` true (rq)
---the messages are joined and open for editing, and closing them without
---writing gives it up.
---`on_done` gets the new hash of the commit folded into.
---@param repo kiln.Repo
---@param commits kiln.Commit[]
---@param squash boolean
---@param on_done? fun(hash: string)
function M.fold_into(repo, commits, squash, on_done)
  local verb = squash and "squash" or "fix up"
  local action = squash and "squash" or "fixup"
  local body = function()
    local target = check(repo, commits, verb)
    if not target then
      return
    end
    local folded = vim.tbl_filter(function(c)
      return c.hash ~= target.hash
    end, commits)
    local todo_fn = M.fold_todo
    if #folded == 0 then
      folded = marked_commits(repo, target, action)
      if #folded == 0 then
        warn(
          ("no %s! commit for %s %s after it; select commits to fold them into the oldest"):format(
            action,
            target.short,
            target.subject
          )
        )
        return
      end
      todo_fn = M.gather_todo
    end
    local before = head_short(repo)
    local what = #folded == 1 and ("%s %s"):format(folded[1].short, folded[1].subject)
      or ("%d commits"):format(#folded)
    local reason
    local function todo(lines)
      local out
      out, reason = todo_fn(lines, folded, target, action)
      return out
    end
    local function done()
      local new = rewritten(repo, target)
      if new and on_done then
        on_done(new.hash)
      end
    end
    if not squash then
      local res = rebase(repo, target, todo)
      if reason then
        warn(reason)
      elseif res.code == 0 then
        ui.notify(
          ("folded %s into %s %s; HEAD was %s"):format(what, target.short, target.subject, before)
        )
        done()
      else
        stopped(repo, res, before)
      end
      return
    end
    -- As rw: the message opens, and closing it without writing aborts.
    local opened, written = false, false
    local res, saved = rebase(repo, target, todo, {
      on_edit = function(buf)
        opened = true
        vim.api.nvim_create_autocmd("BufWriteCmd", {
          buffer = buf,
          callback = function()
            written = true
          end,
        })
      end,
    })
    if reason then
      warn(reason)
    elseif res.code == 0 then
      ui.notify(
        ("squashed %s into %s %s; HEAD was %s"):format(what, target.short, target.subject, before)
      )
      done()
    elseif opened and not written then
      local ab = repo:git({ "rebase", "--abort" }, { user = true })
      if ab.code == 0 then
        restore_index(repo, saved)
        ui.notify("squash aborted: the message buffer was closed without writing")
      else
        stopped(repo, res, before)
      end
    else
      stopped(repo, res, before)
    end
    repo:refresh_views()
  end
  if squash then
    unheld(repo, body)
  else
    held(repo, body)
  end
end

---Take changes out of `commit`: back to the worktree as unstaged changes
---(`mode` "worktree"), or thrown away after asking unless `confirm_discard`
---is off (`mode` "discard").
---`picks` limits it to files, hunks or lines; nil takes the whole commit,
---which uncommits or drops it. Nothing is changed when the changes cannot
---come out cleanly: when later commits change the same lines, when changes
---are staged (they would be folded in too) or, when discarding, when the
---worktree has changes in the way.
---@param repo kiln.Repo
---@param commit kiln.Commit
---`on_done` gets the new hash of the commit when part of it is taken out.
---@param picks? kiln.Pick[]
---@param mode "worktree"|"discard"
---@param on_done? fun(hash: string)
function M.take_out(repo, commit, picks, mode, on_done)
  held(repo, function()
    local verb = mode == "worktree" and "uncommit" or "discard"
    if not check(repo, { commit }, verb) then
      return
    end
    if has_staged(repo) then
      warn(
        ("unstage the staged changes first with %s; they would be folded into the commit as well"):format(
          ui.key("unstage", nil, "status")
        )
      )
      return
    end
    local parent = resolve(repo, commit.hash .. "^")
    local is_head = commit.hash == resolve(repo, "HEAD")
    local from = parent
      or vim.trim(read(repo, { "hash-object", "-t", "tree", "--stdin" }, { stdin = "" }).stdout)
    local text, err = picks_mod.patch(repo, from, commit.hash, picks, true)
    if not text then
      warn(err --[[@as string]])
      return
    end
    -- An empty commit has no changes, but as a whole it can still go.
    if text == "" and picks then
      ui.notify("no changes to take out")
      return
    end
    if picks and empties(repo, commit, from, text, true) then
      -- Every change of the commit is picked: take the commit itself.
      picks = nil
      text = assert(picks_mod.patch(repo, from, commit.hash, nil, true))
    end
    local what = picks_mod.describe(picks)
    local label = ("%s %s"):format(commit.short, commit.subject)
    if mode == "discard" then
      local prompt = picks and ("Discard %s from %s?"):format(what, label)
        or ("Drop %s? Its changes are lost"):format(label)
      if not ui.confirm_discard(prompt) then
        return
      end
    end
    local function apply(args)
      return repo:git(vim.list_extend({ "apply", "--whitespace=nowarn" }, args), { stdin = text })
    end
    local before = head_short(repo)
    local done = mode == "worktree"
        and ("moved %s of %s to the worktree; HEAD was %s"):format(what, label, before)
      or ("discarded %s of %s; HEAD was %s"):format(what, label, before)

    if not picks then
      if is_head then
        local res =
          run(repo, { "reset", "-q", mode == "worktree" and "--mixed" or "--keep", "HEAD^" })
        if res.code ~= 0 then
          ui.notify(verb .. " failed: " .. git.summary(res), vim.log.levels.ERROR)
          return
        end
        ui.notify(done)
        return
      end
      local res = rebase(repo, commit, set_action({ commit }, "drop"))
      if res.code ~= 0 then
        stopped(repo, res, before)
        return
      end
      if mode == "worktree" and text ~= "" and apply({ "-" }).code ~= 0 then
        warn(
          ("the commit is gone but its changes do not apply to the worktree; HEAD was %s"):format(
            before
          )
        )
        return
      end
      ui.notify(done)
      return
    end

    -- Part of a commit: fold the reverse of the part into it. On HEAD the
    -- worktree can keep the part; an older commit is rebased, so the part
    -- leaves the worktree as well and comes back afterwards. A whole commit
    -- goes as with rd above, stopping on a conflict; a part that cannot come
    -- out cleanly is refused before anything changes.
    local check_index = apply({ "--check", "--cached", "-R", "-" })
    if check_index.code ~= 0 then
      warn(
        ("later commits change the same lines, nothing was changed: %s"):format(
          git.summary(check_index)
        )
      )
      return
    end
    local worktree_too = mode == "discard" or not is_head
    if worktree_too then
      local wt = apply({ "--check", "-R", "-" })
      if wt.code ~= 0 then
        warn(
          ("the worktree has changes in the way, nothing was changed: %s"):format(git.summary(wt))
        )
        return
      end
    end
    local res = apply({ "--cached", "-R", "-" })
    if res.code ~= 0 then
      warn(git.summary(res))
      return
    end
    if worktree_too then
      apply({ "-R", "-" })
    end
    local ok, res = fold(repo, commit, before)
    if not ok then
      if res then
        stopped(repo, res, before)
      end
      return
    end
    if mode == "worktree" and not is_head and apply({ "-" }).code ~= 0 then
      warn(
        ("the changes left the commit but do not apply to the worktree; HEAD was %s"):format(before)
      )
      return
    end
    ui.notify(done)
    local new = on_done and rewritten(repo, commit)
    if on_done and new then
      on_done(new.hash)
    end
  end)
end

return M
