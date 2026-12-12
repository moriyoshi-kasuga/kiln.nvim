local M = {}

function M.eq(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    error(
      ("%sexpected:\n%s\nactual:\n%s"):format(
        msg and (msg .. "\n") or "",
        vim.inspect(expected),
        vim.inspect(actual)
      ),
      2
    )
  end
end

---Quote `s` for the bash of M.sh. vim.fn.shellescape() quotes for 'shell'
---instead, and fish's quoting doubles backslashes that bash keeps.
---@param s string
---@return string
function M.quote(s)
  return "'" .. (s:gsub("'", [['\'']])) .. "'"
end

---Run a shell command in `dir`, failing loudly. git takes no optional locks:
---a `git status` that checks the state while kiln runs an operation would
---otherwise hold the index lock and make the operation fail.
function M.sh(dir, cmd)
  local res = vim
    .system({ "bash", "-c", cmd }, { cwd = dir, text = true, env = { GIT_OPTIONAL_LOCKS = "0" } })
    :wait()
  if res.code ~= 0 then
    error(("command failed: %s\n%s%s"):format(cmd, res.stdout, res.stderr), 2)
  end
  return res.stdout
end

---Create a fresh repository and return its path.
---@param setup? string shell commands to run inside it
function M.repo(setup)
  local dir = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(dir, "p")
  M.sh(
    dir,
    "git init -q -b main && git config user.name t && git config user.email t@example.invalid"
      .. " && git config commit.gpgsign false"
  )
  if setup then
    M.sh(dir, setup)
  end
  return dir
end

-- dev/mutate.lua shortens it: a mutant that breaks kiln often makes a case
-- wait in vain.
local WAIT_MS = tonumber(vim.env.KILN_WAIT_MS) or 5000

function M.wait(cond, msg)
  if not vim.wait(WAIT_MS, cond, 10) then
    error("timed out waiting: " .. (msg or "condition"), 2)
  end
end

function M.lines(buf)
  return vim.api.nvim_buf_get_lines(buf or 0, 0, -1, false)
end

---A repository with something in every section of the status view: commits
---ahead of an upstream, a branch, a tag, a stash, staged, unstaged and
---untracked changes, a rename, a file without a final newline and a path with
---spaces and non-ASCII characters. Dates are fixed so hashes are stable.
---@return string dir
function M.fixture()
  local remote = vim.fs.normalize(vim.fn.tempname())
  M.sh(vim.fs.dirname(remote), "git init -q --bare -b main " .. M.quote(remote))
  return M.repo(([[
n=0
c() { n=$((n + 1)); d="2024-01-0${n}T12:00:00Z"
  GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d git commit -q "$@"; }
seq 1 12 > lines.txt
printf 'no newline' > tail.txt
mkdir dir && echo old > 'dir/ファイル name.txt'
echo keep > renamed-from.txt
git add -A && c -m 'Add the files'
git tag v1
git remote add origin %s && git push -q -u origin main 2>/dev/null
echo 13 >> lines.txt && git add lines.txt && c -m 'Extend the lines'
git switch -q -c feature && echo f > feature.txt && git add feature.txt && c -m 'Add the feature'
git switch -q main
echo stashed >> renamed-from.txt
d=2024-01-09T12:00:00Z; GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d git stash push -q -m wip
git mv renamed-from.txt renamed-to.txt
printf 'no newline, changed' > tail.txt && git add tail.txt
perl -pi -e 's/^3$/three/; s/^10$/ten/' lines.txt
echo new > 'dir/ファイル name.txt'
echo u > untracked.txt
]]):format(M.quote(remote)))
end

---Answer vim.fn.confirm() with `answer` (1 is the first choice) while `fn`
---runs. Returns the questions asked.
---@param answer integer
---@param fn fun()
---@return string[]
function M.confirming(answer, fn)
  local asked = {}
  local orig = vim.fn.confirm
  vim.fn.confirm = function(msg)
    table.insert(asked, msg)
    return answer
  end
  local ok, err = pcall(fn)
  vim.fn.confirm = orig
  if not ok then
    error(err, 0)
  end
  return asked
end

---Collect the messages of vim.notify() until the returned function is called.
---@return string[] msgs, fun() restore
function M.capture_notify()
  local msgs = {}
  local orig = vim.notify
  vim.notify = function(m)
    table.insert(msgs, m)
  end
  return msgs, function()
    vim.notify = orig
  end
end

local function quiet()
  if require("kiln.pending").count() > 0 then
    return false
  end
  for _, r in ipairs(require("kiln.repo").all()) do
    if r.running or #r.queue > 0 then
      return false
    end
  end
  return true
end

---Wait until kiln has finished what it was asked to do: no git process it
---started is running, no key waits for a view and no operation is running or
---queued. What git did is
---then all there, so a test reads it without waiting. Delayed refreshes of
---the views, after the file watcher sees a change, are not waited for.
function M.settle()
  while true do
    M.wait(quiet, "kiln to finish its git commands and operations")
    -- What is already scheduled, such as a coroutine going on after git,
    -- may start more.
    local flushed = false
    vim.schedule(function()
      flushed = true
    end)
    M.wait(function()
      return flushed
    end, "scheduled callbacks")
    if quiet() then
      return
    end
  end
end

---Text dump of a buffer with its highlights, for snapshots. Each line is
---followed by its highlights, one per line: start and end column (0-based,
---end exclusive, "$" for the end of line) and the group.
---@param buf? integer
---@return string
function M.dump(buf)
  buf = buf or 0
  local lines = M.lines(buf)
  local hls = {} ---@type table<integer, string[]>
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    local row, col, d = m[2], m[3], m[4]
    local group = d.hl_group or d.line_hl_group
    if group then
      local text
      if d.line_hl_group then
        text = "line " .. d.line_hl_group
      else
        local last = d.end_row and d.end_row > row and "$" or tostring(d.end_col or col)
        text = ("%d-%s %s"):format(col, last, group)
      end
      hls[row] = hls[row] or {}
      table.insert(hls[row], text)
    end
  end
  local out = {}
  for i, l in ipairs(lines) do
    table.insert(out, "|" .. l)
    local list = hls[i - 1] or {}
    table.sort(list)
    for _, h in ipairs(list) do
      table.insert(out, "    " .. h)
    end
  end
  return table.concat(out, "\n") .. "\n"
end

local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))

---Compare `text` with the snapshot `name` in tests/snapshots/. Set
---KILN_UPDATE_SNAPSHOTS=1 to write the snapshots instead; review them like code.
---A missing snapshot is written, except in CI where it fails.
---@param name string
---@param text string
---@param opts? { compare_only?: boolean } never write the snapshot
function M.snapshot(name, text, opts)
  local path = vim.fs.joinpath(root, "tests", "snapshots", name .. ".txt")
  local exists = vim.uv.fs_stat(path) ~= nil
  local write = vim.env.KILN_UPDATE_SNAPSHOTS == "1" or (not exists and not vim.env.CI)
  if write and not (opts and opts.compare_only) then
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
    return
  end
  assert(exists, "missing snapshot " .. path .. "; run the tests locally to create it")
  local f = assert(io.open(path, "rb"))
  local expected = f:read("*a")
  f:close()
  if expected ~= text then
    local diff = vim.text.diff(expected, text, { ctxlen = 2 }) --[[@as string]]
    error(("snapshot %s differs (KILN_UPDATE_SNAPSHOTS=1 to accept):\n%s"):format(name, diff), 2)
  end
end

return M
