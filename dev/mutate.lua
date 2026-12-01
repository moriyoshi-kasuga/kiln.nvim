-- Mutation testing: `nvim --headless --clean -l dev/mutate.lua [pattern...]`.
--
-- Changes one operator or call at a time in lua/kiln (the files whose path
-- contains one of the patterns, or all), runs the cases that reach the
-- changed line, and records which cases fail. A change no case notices
-- points at code the tests do not check; a case that notices nothing the
-- others miss is a candidate to drop. Results go to .tmp/mutation/.
--
-- Environment: KILN_JOBS (parallel runs, default: half the CPUs),
-- KILN_MAX_KILLS (stop running the cases of a mutant after this many have
-- failed, default 3), KILN_FRESH=1 (record the coverage again).
local root =
  vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
local out_dir = root .. "/.tmp/mutation"
vim.fn.mkdir(out_dir, "p")
local nvim = vim.v.progpath
local jobs = tonumber(vim.env.KILN_JOBS) or math.max(1, math.floor(#vim.uv.cpu_info() / 2))
local max_kills = tonumber(vim.env.KILN_MAX_KILLS) or 3
local patterns = _G.arg

local function log(fmt, ...)
  io.stdout:write(fmt:format(...) .. "\n")
  io.stdout:flush()
end

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

local function write(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

---Run the cases in `dir` and call `on_done` with their results by title and
---whether the run got to its end.
---@param dir string
---@param env table<string, string>
---@param timeout? integer
---@param on_done fun(results: table<string, boolean>, finished: boolean)
local function run_cases(dir, env, timeout, on_done)
  local timer
  local proc = vim.system({ nvim, "--headless", "--clean", "-l", "tests/run.lua" }, {
    cwd = dir,
    env = env,
    text = true,
  }, function(obj)
    if timer then
      timer:close()
    end
    local results = {}
    for line in (obj.stdout or ""):gmatch("[^\n]+") do
      local status, title = line:match("^(ok  ) (.+)$")
      if not status then
        status, title = line:match("^(FAIL) (.+)$")
      end
      if status then
        results[title] = status == "ok  "
      end
    end
    local finished = (obj.stdout or ""):find("\n%d+ passed, %d+ failed\n") ~= nil
    vim.schedule(function()
      on_done(results, finished)
    end)
  end)
  if timeout then
    -- SIGKILL: Neovim handles SIGTERM on its event loop, which a mutant
    -- looping forever in Lua never gets back to.
    timer = assert(vim.uv.new_timer())
    timer:start(timeout, 0, function()
      proc:kill("sigkill")
    end)
  end
end

-- 1. Which lines each case runs.

local cov_path = out_dir .. "/coverage.json"
local function newest_source()
  local t = 0
  for _, glob in ipairs({ "lua/**/*.lua", "tests/*.lua" }) do
    for _, f in ipairs(vim.fn.glob(root .. "/" .. glob, false, true)) do
      t = math.max(t, vim.fn.getftime(f))
    end
  end
  return t
end
if vim.env.KILN_FRESH or vim.fn.getftime(cov_path) < newest_source() then
  log("recording coverage")
  local done
  run_cases(root, { KILN_COVERAGE = cov_path }, nil, function(results)
    done = results
  end)
  vim.wait(30 * 60 * 1000, function()
    return done ~= nil
  end, 200)
  for title, ok in pairs(done) do
    assert(ok, "a case fails without a mutant: " .. title)
  end
end
---@type table<string, string[]>
local covered_by = {}
local all_cases = {}
local cov = vim.json.decode(read(cov_path))
local load_lines = cov["(load)"] or {}
cov["(load)"] = nil
local file_cases = {} ---@type table<string, table<string, true>>
for title, lines in pairs(cov) do
  table.insert(all_cases, title)
  for _, key in ipairs(lines) do
    covered_by[key] = covered_by[key] or {}
    table.insert(covered_by[key], title)
    local file = key:match("^(.*):%d+$")
    file_cases[file] = file_cases[file] or {}
    file_cases[file][title] = true
  end
end
table.sort(all_cases)
-- A line that runs when its module is loaded counts for every case that
-- runs some line of the module.
for _, key in ipairs(load_lines) do
  local file = key:match("^(.*):%d+$")
  local set = {}
  for _, t in ipairs(covered_by[key] or {}) do
    set[t] = true
  end
  for t in pairs(file_cases[file] or {}) do
    set[t] = true
  end
  covered_by[key] = vim.tbl_keys(set)
  table.sort(covered_by[key])
end

-- 2. The mutants.

local SWAP = {
  ["=="] = "~=",
  ["~="] = "==",
  ["<"] = "<=",
  ["<="] = "<",
  [">"] = ">=",
  [">="] = ">",
  ["and"] = "or",
  ["or"] = "and",
  ["true"] = "false",
  ["false"] = "true",
  ["not"] = "",
}

---@class kiln.Mutant
---@field file string relative to lua/
---@field line integer
---@field pos integer byte offset of the change in the file
---@field len integer bytes replaced
---@field to string
---@field desc string
---@field cases? string[]
---@field killed_by? string[]
---@field status? "killed"|"survived"|"uncovered"|"timeout"

---@return kiln.Mutant[]
local function mutants_of(file, src)
  local list = {}
  local line = 1
  local i = 1
  local n = #src
  local line_start = { 1 }
  for nl in src:gmatch("()\n") do
    table.insert(line_start, nl + 1)
  end
  local function long_bracket(at)
    local eq = src:match("^%[(=*)%[", at)
    if not eq then
      return nil
    end
    local close = "]" .. eq .. "]"
    local e = src:find(close, at, true)
    return e and (e + #close - 1) or n
  end
  local function advance_to(e)
    for _ in src:sub(i, e):gmatch("\n") do
      line = line + 1
    end
    i = e + 1
  end
  local function add(pos, len, to, text)
    table.insert(list, {
      file = file,
      line = line,
      pos = pos,
      len = len,
      to = to,
      desc = ("%s -> %s"):format(text, to == "" and "(removed)" or to),
    })
  end
  while i <= n do
    local c = src:sub(i, i)
    if c == "\n" then
      line = line + 1
      i = i + 1
    elseif src:sub(i, i + 1) == "--" then
      local e = long_bracket(i + 2) or (src:find("\n", i, true) or n + 1) - 1
      advance_to(e)
    elseif c == "[" and long_bracket(i) then
      advance_to(long_bracket(i))
    elseif c == '"' or c == "'" then
      local j = i + 1
      while j <= n do
        local d = src:sub(j, j)
        if d == "\\" then
          j = j + 1
        elseif d == c then
          break
        end
        j = j + 1
      end
      advance_to(j)
    elseif c:match("[%a_]") then
      local word = src:match("^[%w_]+", i)
      if SWAP[word] and not src:sub(i - 1, i - 1):match("[%.:]") then
        if word == "not" then
          local ws = src:match("^not%s+", i)
          add(i, #ws, "", "not")
        else
          add(i, #word, SWAP[word], word)
        end
      end
      i = i + #word
    elseif c:match("%d") then
      i = i + #src:match("^[%w%.]+", i)
    else
      local op = src:sub(i, i + 1)
      if op == "==" or op == "~=" or op == "<=" or op == ">=" then
        add(i, 2, SWAP[op], op)
        i = i + 2
      elseif c == "<" or c == ">" then
        add(i, 1, SWAP[c], c)
        i = i + 1
      else
        i = i + 1
      end
    end
  end
  -- A call on a line of its own is dropped, unless it starts a block.
  local l = 0
  for text in (src .. "\n"):gmatch("(.-)\n") do
    l = l + 1
    local indent, call = text:match("^(%s*)([%w_][%w_%.:]*%b())%s*$")
    if call and not call:match("^function") and not call:match("^return") then
      local pos = line_start[l] + #indent
      table.insert(list, {
        file = file,
        line = l,
        pos = pos,
        len = #call,
        to = "do end",
        desc = "call removed",
      })
    end
  end
  return list
end

local files = vim.fn.glob(root .. "/lua/kiln/**/*.lua", false, true)
table.sort(files)
local mutants = {} ---@type kiln.Mutant[]
local sources = {} ---@type table<string, string>
for _, path in ipairs(files) do
  local rel = path:sub(#root + #"/lua/" + 1)
  local wanted = #patterns == 0
  for _, p in ipairs(patterns) do
    wanted = wanted or rel:find(p, 1, true) ~= nil
  end
  if wanted then
    local src = read(path)
    sources[rel] = src
    for _, m in ipairs(mutants_of(rel, src)) do
      -- Dropping a call inside an expression does not parse.
      if loadstring(src:sub(1, m.pos - 1) .. m.to .. src:sub(m.pos + m.len)) then
        table.insert(mutants, m)
      end
    end
  end
end
-- The same order every run, shuffled so that the stopping after a few
-- failures does not favour the first spec files.
math.randomseed(1)
local function shuffled(list)
  local copy = vim.list_extend({}, list)
  for k = #copy, 2, -1 do
    local j = math.random(k)
    copy[k], copy[j] = copy[j], copy[k]
  end
  return copy
end

-- 3. Run them.

local workers = {}
for w = 1, jobs do
  local dir = ("%s/w%d"):format(out_dir, w)
  vim.fn.delete(dir, "rf")
  vim.fn.mkdir(dir, "p")
  local res = vim
    .system({
      "sh",
      "-c",
      "tar -C "
        .. vim.fn.shellescape(root)
        .. " --exclude=./.git --exclude=./.tmp -cf - . | tar -xf -",
    }, { cwd = dir })
    :wait()
  assert(res.code == 0, res.stderr)
  workers[w] = dir
end

local todo = {}
for _, m in ipairs(mutants) do
  m.cases = covered_by[m.file .. ":" .. m.line] or {}
  if #m.cases == 0 then
    m.status = "uncovered"
  else
    table.insert(todo, m)
  end
end
log(
  "%d mutants in %d files, %d reached by a case, %d jobs",
  #mutants,
  vim.tbl_count(sources),
  #todo,
  jobs
)

local next_i, running, done = 1, 0, 0
local started = vim.uv.now()
local function start(w)
  local m = todo[next_i]
  if not m then
    return
  end
  next_i = next_i + 1
  running = running + 1
  local dir = workers[w]
  local src = sources[m.file]
  local target = dir .. "/lua/" .. m.file
  write(target, src:sub(1, m.pos - 1) .. m.to .. src:sub(m.pos + m.len))
  local order = shuffled(m.cases)
  write(dir .. "/cases.txt", table.concat(order, "\n") .. "\n")
  local env = {
    KILN_CASES = dir .. "/cases.txt",
    KILN_MAX_FAIL = tostring(max_kills),
    KILN_WAIT_MS = "2000",
  }
  -- Under load a case takes several times its usual 0.1 s, and one that
  -- fails waits up to KILN_WAIT_MS more.
  local timeout = 20000 + 1000 * #order
  run_cases(dir, env, timeout, function(results, finished)
    write(target, src)
    m.killed_by = {}
    for _, title in ipairs(order) do
      if results[title] == false then
        table.insert(m.killed_by, title)
      end
    end
    if #m.killed_by > 0 then
      m.status = "killed"
    elseif not finished then
      -- It hung or crashed Neovim: the first case without a result did it.
      for _, title in ipairs(order) do
        if results[title] == nil then
          table.insert(m.killed_by, title)
          break
        end
      end
      m.status = "timeout"
    else
      m.status = "survived"
    end
    running = running - 1
    done = done + 1
    if done % 50 == 0 or done == #todo then
      local secs = (vim.uv.now() - started) / 1000
      log("%d/%d done, %.0f s, about %.0f s left", done, #todo, secs, secs / done * (#todo - done))
    end
    start(w)
  end)
end
for w = 1, jobs do
  start(w)
end
vim.wait(24 * 3600 * 1000, function()
  return done == #todo
end, 200)

-- 4. Report.

for _, m in ipairs(mutants) do
  m.cases = nil
end
write(out_dir .. "/results.json", vim.json.encode({ cases = all_cases, mutants = mutants }))

local lines = {}
local function say(fmt, ...)
  table.insert(lines, fmt:format(...))
end
local by_file = {}
for _, m in ipairs(mutants) do
  local f = by_file[m.file] or { killed = 0, survived = 0, uncovered = 0, timeout = 0 }
  by_file[m.file] = f
  f[m.status] = f[m.status] + 1
end
say("# Mutation testing\n")
say("| file | killed | timeout | survived | not reached |")
say("|---|---|---|---|---|")
local names = vim.tbl_keys(by_file)
table.sort(names)
for _, f in ipairs(names) do
  local s = by_file[f]
  say("| %s | %d | %d | %d | %d |", f, s.killed, s.timeout, s.survived, s.uncovered)
end

-- Cases that kill a mutant no other case is known to kill, picked greedily
-- until every killed mutant is covered. The others are candidates to drop.
local kills = {} ---@type table<string, integer[]>
local open = {} ---@type table<integer, true>
for k, m in ipairs(mutants) do
  for _, t in ipairs(m.killed_by or {}) do
    kills[t] = kills[t] or {}
    table.insert(kills[t], k)
    open[k] = true
  end
end
local keep = {}
while next(open) do
  local best, best_n = nil, 0
  for t, ks in pairs(kills) do
    local c = 0
    for _, k in ipairs(ks) do
      if open[k] then
        c = c + 1
      end
    end
    if c > best_n or (c == best_n and best and t < best) then
      best, best_n = t, c
    end
  end
  assert(best)
  table.insert(keep, { best, best_n })
  for _, k in ipairs(kills[best]) do
    open[k] = nil
  end
  kills[best] = nil
end
local kept = {}
for _, e in ipairs(keep) do
  kept[e[1]] = true
end
say("\n## Cases a greedy cover keeps (%d of %d)\n", #keep, #all_cases)
for _, e in ipairs(keep) do
  say("- %s (%d)", e[1], e[2])
end
say("\n## Other cases\n")
for _, t in ipairs(all_cases) do
  if not kept[t] then
    say("- %s", t)
  end
end
say("\n## Survivors\n")
for _, m in ipairs(mutants) do
  if m.status == "survived" then
    local text = vim.split(sources[m.file], "\n", { plain = true })[m.line] or ""
    say("- lua/%s:%d %s: `%s`", m.file, m.line, m.desc, vim.trim(text))
  end
end
write(out_dir .. "/report.md", table.concat(lines, "\n") .. "\n")
log("wrote %s/report.md", out_dir)
