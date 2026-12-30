-- The `:Kiln` command: its arguments and their completion. Internal; the Lua
-- interface is `require("kiln").open()` and `require("kiln").git()`.
local config = require("kiln.config")

local M = {}

local SUBCOMMANDS = { "status", "log", "branch", "diff", "diffsplit", "blame", "commit", "output" }

local NO_RANGE = "kiln: only :Kiln log takes a range of lines"

---The kind of a `kind={kind}` argument, if `a` is one.
---@param a string
---@return string?
local function kind_arg(a)
  return a:match("^kind=(.*)$")
end

---Run `:Kiln [status|log|branch|diff|diffsplit|blame|commit|output] [-v] [kind={kind}]`
---or `:Kiln git <args>`.
---@param args string[]
---@param raw? string the unsplit arguments, used for `git` so quotes are honored
---@param lines? { [1]: integer, [2]: integer } the range given to the command
function M.run(args, raw, lines)
  local kiln = require("kiln")
  if args[1] == "git" then
    if lines then
      vim.notify(NO_RANGE, vim.log.levels.ERROR)
      return
    end
    local gitcmd = require("kiln.gitcmd")
    local rest = raw and raw:gsub("^%s*git", "", 1) or table.concat(args, " ", 2)
    local split, quoted = gitcmd.split_args(rest)
    if #split == 0 then
      vim.notify("kiln: usage: :Kiln git {args}", vim.log.levels.ERROR)
      return
    end
    local git_args, err = gitcmd.expand(split, quoted, require("kiln.repo").detect)
    if not git_args then
      vim.notify("kiln: " .. err, vim.log.levels.ERROR)
      return
    end
    kiln.git(git_args)
    return
  end
  local opts = { view = "status" } ---@type kiln.OpenOpts
  local log_args = nil ---@type { revs: string[], paths: string[], after_dashdash?: boolean }?
  for _, a in ipairs(args) do
    if log_args and log_args.after_dashdash then
      table.insert(log_args.paths, a)
    elseif kind_arg(a) then
      local kind = kind_arg(a)
      if not vim.list_contains(config.KINDS, kind) then
        vim.notify(
          ("kiln: unknown kind %q; one of %s"):format(kind, table.concat(config.KINDS, ", ")),
          vim.log.levels.ERROR
        )
        return
      end
      opts.kind = kind --[[@as kiln.Kind]]
    elseif log_args and a == "--" then
      log_args.after_dashdash = true
    elseif log_args and (a == "%" or a:match("^%%:") or a:match("^#")) then
      table.insert(log_args.paths, a)
    elseif log_args then
      table.insert(log_args.revs, a)
    elseif opts.view == "diff" and not opts.range then
      opts.range = a
    elseif opts.view == "diffsplit" and not opts.rev then
      opts.rev = a
    elseif opts.view == "blame" and vim.startswith(a, "-") then
      opts.flags = opts.flags or {}
      table.insert(opts.flags, a)
    elseif opts.view == "blame" and not opts.rev then
      opts.rev = a
    elseif a == "log" then
      opts.view = a
      log_args = { revs = {}, paths = {} }
    elseif vim.list_contains(SUBCOMMANDS, a) then
      opts.view = a
    elseif a == "-v" then
      opts.verbose = true
    else
      vim.notify("kiln: unknown argument " .. a, vim.log.levels.ERROR)
      return
    end
  end
  if lines and not log_args then
    vim.notify(NO_RANGE, vim.log.levels.ERROR)
    return
  end
  if opts.verbose and opts.view ~= "commit" then
    vim.notify("kiln: -v is only valid for commit", vim.log.levels.ERROR)
    return
  end
  if log_args then
    local paths = {}
    for _, p in ipairs(log_args.paths) do
      -- "%" and "#" name the current and alternate file, as in other commands.
      local abs
      if p:match("^%%") then
        local file = require("kiln.repo").current_file()
        abs = file and vim.fn.fnamemodify(file, p:sub(2) .. ":p") or ""
      elseif p:match("^#") then
        abs = vim.fn.expand(p .. ":p")
      else
        abs = vim.fn.fnamemodify(p, ":p")
      end
      if abs == "" then
        vim.notify("kiln: no file name for " .. p, vim.log.levels.ERROR)
        return
      end
      table.insert(paths, abs)
    end
    opts.revs, opts.paths, opts.lines = log_args.revs, paths, lines
  end
  kiln.open(opts)
end

---@return string[]
local function kinds()
  return vim.tbl_map(function(k)
    return "kind=" .. k
  end, config.KINDS)
end

---@param list string[]
---@param arglead string
---@return string[]
local function matching(list, arglead)
  return vim.tbl_filter(function(c)
    return vim.startswith(c, arglead)
  end, list)
end

---Completion of `:Kiln`.
---@param arglead string
---@param cmdline string
---@return string[]
function M.complete(arglead, cmdline)
  local words = vim.split(cmdline, "%s+", { trimempty = true })
  if words[2] == "git" and (#words > 2 or arglead == "") then
    return require("kiln.gitcmd").complete(arglead, vim.list_slice(words, 3))
  end
  -- Elsewhere `kind=` may come anywhere, before the subcommand too.
  words = vim.tbl_filter(function(w)
    return not kind_arg(w) or w == arglead
  end, words)
  if vim.startswith(arglead, "kind=") and words[2] ~= "diffsplit" and words[2] ~= "blame" then
    return matching(kinds(), arglead)
  end
  local rev_args = words[2] == "log"
    or words[2] == "diff"
    or words[2] == "diffsplit"
    or words[2] == "blame"
  if rev_args and (#words > 2 or arglead == "") then
    local before = vim.list_slice(words, 3, arglead == "" and #words or #words - 1)
    if vim.list_contains(before, "--") then
      return vim.fn.getcompletion(arglead, "file")
    end
    local root = require("kiln.repo").detect() or vim.fn.getcwd()
    local res = vim
      .system({
        "git",
        "for-each-ref",
        "--format=%(refname:short)",
        "refs/heads",
        "refs/remotes",
        "refs/tags",
      }, { cwd = root, text = true, timeout = 2000 })
      :wait()
    local refs = vim.split(res.stdout or "", "\n", { trimempty = true })
    table.insert(refs, "HEAD")
    if words[2] == "diffsplit" then
      -- One revision, and no kind: it opens a tab page.
      if #words > 3 or (#words == 3 and arglead == "") then
        return {}
      end
      return matching(refs, arglead)
    end
    if words[2] == "blame" then
      -- Options of git blame, and one revision; no kind.
      for _, w in ipairs(before) do
        if not vim.startswith(w, "-") then
          return {}
        end
      end
      return matching(refs, arglead)
    end
    -- The right side of a range such as main...HEAD.
    local left, right = arglead:match("^(.-%.%.%.?)(.*)$")
    if left then
      return vim.tbl_map(function(r)
        return left .. r
      end, matching(refs, right))
    end
    -- The diff view takes a range, not paths.
    vim.list_extend(refs, words[2] == "log" and { "--", "kind=" } or { "kind=" })
    return matching(refs, arglead)
  end
  local candidates = {}
  if #words <= 1 or (#words == 2 and arglead ~= "") then
    vim.list_extend(candidates, SUBCOMMANDS)
    table.insert(candidates, "git")
  end
  if vim.list_contains(words, "commit") then
    table.insert(candidates, "-v")
  end
  table.insert(candidates, "kind=")
  return matching(candidates, arglead)
end

return M
