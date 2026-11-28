-- Single place where the git CLI is invoked.
local async = require("kiln.async")
local output = require("kiln.output")
local pending = require("kiln.pending")

local M = {}

---@class kiln.GitResult
---@field code integer
---@field stdout string
---@field stderr string

local BASE = { "git", "-c", "core.quotepath=false" }
-- Configuration that changes the shape of the diffs kiln parses.
local DIFF_CONFIG = {}
for _, setting in ipairs({
  "diff.noprefix=false",
  "diff.mnemonicPrefix=false",
  "diff.srcPrefix=a/",
  "diff.dstPrefix=b/",
  -- Keeps the space of blank context lines.
  "diff.suppressBlankEmpty=false",
  -- Keeps the "Subproject commit" lines of submodules.
  "diff.submodule=short",
}) do
  vim.list_extend(DIFF_CONFIG, { "-c", setting })
end
-- -U3 and --inter-hunk-context override diff.context and diff.interHunkContext.
M.DIFF_FLAGS = {
  "--no-color",
  "--no-ext-diff",
  "--no-textconv",
  "--full-index",
  "-U3",
  "--inter-hunk-context=0",
}

---@class kiln.GitOpts
---@field read? boolean read-only command: sets GIT_OPTIONAL_LOCKS=0
---@field diff? boolean add config that keeps the diff format stable, and keep stdout as
---  raw bytes: in text mode the CR of a line ending in CRLF would be lost, and with it
---  the lines of patches built from the diff
---@field stdin? string
---@field env? table<string, string>
---@field binary? boolean keep stdout as raw bytes
---@field user? boolean a command the user asked for (commit, :Kiln git): runs without kiln's
---  environment tweaks, which would otherwise leak into hooks
---@field user_language? boolean keep the language of the user for git's messages, for
---  commands the user typed (:Kiln git), whose output kiln only shows

-- Variables that tie git to one repository (`git rev-parse --local-env-vars`).
-- Neovim started from a hook or an alias that sets GIT_DIR would otherwise
-- point every command at that repository, whatever the root.
M.LOCAL_ENV_VARS = {
  "GIT_ALTERNATE_OBJECT_DIRECTORIES",
  "GIT_CONFIG",
  "GIT_CONFIG_PARAMETERS",
  "GIT_CONFIG_COUNT",
  "GIT_OBJECT_DIRECTORY",
  "GIT_DIR",
  "GIT_WORK_TREE",
  "GIT_IMPLICIT_WORK_TREE",
  "GIT_GRAFT_FILE",
  "GIT_INDEX_FILE",
  "GIT_NO_REPLACE_OBJECTS",
  "GIT_REPLACE_REF_BASE",
  "GIT_PREFIX",
  "GIT_SHALLOW_FILE",
  "GIT_COMMON_DIR",
}

---The environment of Neovim without the variables that tie git to one
---repository.
---@return table<string, string>
local function base_env()
  local env = vim.fn.environ()
  for _, name in ipairs(M.LOCAL_ENV_VARS) do
    env[name] = nil
  end
  return env
end

---@param root string
---@param args string[]
---@param opts? kiln.GitOpts
---@return string[] cmd, table system_opts
function M.build(root, args, opts)
  opts = opts or {}
  local cmd = vim.list_extend({}, BASE)
  if opts.diff then
    vim.list_extend(cmd, DIFF_CONFIG)
  end
  vim.list_extend(cmd, args)
  -- Paths given by kiln are always literal: no glob or ":(magic)" interpretation.
  local env = base_env()
  if not opts.user then
    env.GIT_LITERAL_PATHSPECS = "1"
  end
  -- kiln reads git's messages ("up to date", credential failures), so they
  -- have to be in English. Only the language of messages changes: LC_ALL=C
  -- would also make the character set ASCII, for git and for hooks. GNU
  -- gettext reads LANGUAGE before every LC_ variable, including LC_ALL, and
  -- LC_MESSAGES covers a gettext that does not know LANGUAGE.
  if not opts.user_language then
    env.LANGUAGE = "C"
    env.LC_MESSAGES = "C"
  end
  -- Away from the terminal of Neovim (below, detach starts a new session
  -- with none): ssh asking about a host key or a passphrase, and
  -- pinentry-curses asking for a passphrase, would draw over Neovim and wait
  -- for keys they never get. They fail instead, and kiln says how to set up
  -- credentials. GUI pinentry, ssh-agent and credential helpers are not
  -- affected.
  env.GPG_TTY = nil
  env = vim.tbl_extend("force", env, opts.env or {})
  if opts.read then
    env.GIT_OPTIONAL_LOCKS = "0"
  end
  return cmd,
    {
      cwd = root,
      text = not (opts.binary or opts.diff),
      env = env,
      clear_env = true,
      stdin = opts.stdin,
      detach = true,
    }
end

---The result of a finished git process. A process killed by a signal, as
---`<C-c>` does, reports code 0 and the signal apart; it failed, and gets the
---code a shell would give it.
---@param obj vim.SystemCompleted
---@return kiln.GitResult
local function result(obj)
  local res = { code = obj.code, stdout = obj.stdout or "", stderr = obj.stderr or "" }
  if res.code == 0 and (obj.signal or 0) ~= 0 then
    res.code = 128 + obj.signal
    res.stderr = res.stderr .. ("stopped by signal %d\n"):format(obj.signal)
  end
  return res
end

---Run git asynchronously, calling `cb` with the result.
---Commands that may change state, and the reads that fail, are recorded for
---`:Kiln output`.
---@param root string
---@param args string[]
---@param opts? kiln.GitOpts
---@param cb fun(res: kiln.GitResult)
---@return vim.SystemObj
function M.spawn(root, args, opts, cb)
  local cmd, sopts = M.build(root, args, opts)
  local release
  local proc = vim.system(cmd, sopts, function(obj)
    local res = result(obj)
    local read = opts and opts.read
    -- A read that exits 1 without a word answers no (rev-parse --verify -q,
    -- diff --quiet, merge-base --is-ancestor); it did not fail.
    local answer = read and res.code == 1 and res.stderr == ""
    if (res.code ~= 0 and not answer) or not read then
      output.record(root, args, res)
    end
    if not read then
      -- Buffers of the files it changed show the new content, as after a
      -- shell command. pcall: :checktime is not allowed everywhere, such as
      -- in the command-line window.
      vim.schedule(function()
        pcall(vim.cmd.checktime)
      end)
    end
    local ok, err = pcall(cb, res)
    -- Released after what `cb` scheduled: a coroutine waiting in
    -- kiln.async.await has gone on by then, and a process it started next
    -- is counted already.
    vim.schedule(release)
    if not ok then
      error(err, 0)
    end
  end)
  -- After vim.system, which raises when git cannot start. The callback runs
  -- on a later turn of the loop.
  release = pending.hold()
  return proc
end

---Run git from inside `kiln.async.run` and return the result.
---@param root string
---@param args string[]
---@param opts? kiln.GitOpts
---@return kiln.GitResult
function M.exec(root, args, opts)
  return async.await(function(cb)
    M.spawn(root, args, opts, cb)
  end)
end

---How long a synchronous call waits for git, in milliseconds.
M.SYNC_TIMEOUT = 2000

---Run git synchronously, giving up after `M.SYNC_TIMEOUT`. Only where
---Neovim needs an answer at once (requirements: "The editor never blocks on
---git"): finding the repository and its git directory, and the health check.
---@param cwd string
---@param args string[]
---@return kiln.GitResult
function M.exec_sync(cwd, args)
  local cmd, sopts = M.build(cwd, args, { read = true })
  sopts.timeout = M.SYNC_TIMEOUT
  local obj = vim.system(cmd, sopts):wait()
  -- vim.system reports a timeout as code 124 after stopping git. When a
  -- process git started still holds the output open, it reports nothing.
  if not obj or (obj.code == 124 and (obj.signal or 0) ~= 0) then
    return {
      code = 124,
      stdout = "",
      stderr = ("git %s did not answer within %d ms\n"):format(args[1], M.SYNC_TIMEOUT),
    }
  end
  return result(obj)
end

---Oldest git kiln supports.
M.MIN_VERSION = require("kiln.support").git

---@param out string output of `git --version`
---@return vim.Version?
function M.parse_version(out)
  return vim.version.parse(out:match("(%d+%.%d+%.?%d*)") or "")
end

---@param ver vim.Version
---@return string
function M.too_old(ver)
  return ("git %s is too old; %d.%d or newer is required"):format(
    tostring(ver),
    M.MIN_VERSION[1],
    M.MIN_VERSION[2]
  )
end

local version_ok = false

---Check that a git new enough for kiln is on PATH. Only success is cached, so
---installing a newer git takes effect without restarting Neovim.
---@return string? err
function M.check_version()
  if version_ok then
    return nil
  end
  if vim.fn.executable("git") == 0 then
    return "git was not found in PATH"
  end
  local obj = vim.system({ "git", "--version" }, { text = true, timeout = M.SYNC_TIMEOUT }):wait()
    or { code = 124 }
  local ver = M.parse_version(obj.stdout or "")
  -- An unparsable version is not refused; :checkhealth reports it.
  if ver and not vim.version.ge(ver, M.MIN_VERSION) then
    return M.too_old(ver)
  end
  -- A git that did not answer is not refused either, but asked again.
  if obj.code ~= 0 then
    return nil
  end
  version_ok = true
  return nil
end

---@param res kiln.GitResult
---@return string
function M.output(res)
  return vim.trim(table.concat({ res.stdout, res.stderr }, "\n"))
end

-- Lines that tell why a command failed, in the order they are looked for.
-- Before them git prints progress ("Rebasing (1/3)", "Auto-merging f",
-- "Created autostash: ..."), which says nothing about the failure.
-- A push rejected for a ref says why on that ref's line, before the error.
local REASONS = {
  "^CONFLICT",
  "%[remote rejected%]",
  "%[rejected%]",
  "^error:",
  "^fatal:",
  -- git commit with nothing to commit says why last, after the status.
  "^nothing to commit",
  "^nothing added to commit",
  "^no changes added to commit",
}

---A short message for notifications; the full text is in `:Kiln output`.
---The first line, or for a command that failed, the first line that says
---why: a conflict, an error. Progress git rewrites in place with a
---carriage return counts as its last state.
---@param res kiln.GitResult
---@return string
function M.summary(res)
  local text = M.output(res)
  local lines = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    table.insert(lines, vim.trim(output.last_state(line)))
  end
  local pick = lines[1] or ""
  if res.code ~= 0 then
    if text == "" then
      return ("exited with %d"):format(res.code)
    end
    for _, pat in ipairs(REASONS) do
      local found = vim.iter(lines):find(function(l)
        return l:find(pat) ~= nil
      end)
      if found then
        pick = found
        break
      end
    end
  end
  if #lines > 1 then
    pick = pick .. " (see :Kiln output)"
  end
  return pick
end

return M
