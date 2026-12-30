-- Pure parsers for git output. No Neovim state is touched here.
local M = {}

---@param s string
---@param sep string single character
---@return string[]
local function split(s, sep)
  local out = {}
  local start = 1
  while true do
    local i = s:find(sep, start, true)
    if not i then
      if start <= #s then
        table.insert(out, s:sub(start))
      end
      return out
    end
    table.insert(out, s:sub(start, i - 1))
    start = i + 1
  end
end
M.split = split

local ESCAPES = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" }

---Undo git's C-style quoting of a path ("a\tb" and octal escapes).
---@param s string
---@return string
function M.unquote(s)
  if s:sub(1, 1) ~= '"' or s:sub(-1) ~= '"' then
    return s
  end
  -- One pass from left to right, so that the "\\" of "\\123" is not read as
  -- the start of an octal escape.
  local out = {}
  local i = 2
  while i < #s do
    local c = s:sub(i, i)
    if c ~= "\\" then
      table.insert(out, c)
      i = i + 1
    else
      local oct = s:match("^[0-3][0-7][0-7]", i + 1)
      if oct then
        table.insert(out, string.char(tonumber(oct, 8)))
        i = i + 4
      else
        local e = s:sub(i + 1, i + 1)
        table.insert(out, ESCAPES[e] or e)
        i = i + 2
      end
    end
  end
  return table.concat(out)
end

local QUOTE_ESCAPES = {
  ["\a"] = "\\a",
  ["\b"] = "\\b",
  ["\t"] = "\\t",
  ["\n"] = "\\n",
  ["\v"] = "\\v",
  ["\f"] = "\\f",
  ["\r"] = "\\r",
  ['"'] = '\\"',
  ["\\"] = "\\\\",
}

---Quote a path the way git does with core.quotepath off: in double quotes
---with C-style escapes when it holds a control character, a double quote or
---a backslash, as it is otherwise. The reverse of `unquote`.
---@param s string
---@return string
function M.quote(s)
  if not s:find('[%c"\\]') then
    return s
  end
  local quoted = s:gsub('[%c"\\]', function(c)
    return QUOTE_ESCAPES[c] or ("\\%03o"):format(c:byte())
  end)
  return '"' .. quoted .. '"'
end

---@class kiln.StatusEntry
---@field type "ordinary"|"rename"|"unmerged"|"untracked"
---@field xy string two status letters ("." for unchanged)
---@field path string
---@field orig_path? string
---@field submodule boolean
---@field index_oid? string the object in the index, all zeros when there is none

---@class kiln.Status
---@field head? string branch name, nil when detached
---@field oid? string commit id, nil when unborn
---@field upstream? string
---@field ahead? integer
---@field behind? integer
---@field entries kiln.StatusEntry[]

---Parse `git status --porcelain=v2 -z --branch`.
---@param out string
---@return kiln.Status
function M.status(out)
  local status = { entries = {} } ---@type kiln.Status
  local fields = split(out, "\0")
  local i = 1
  while i <= #fields do
    local rec = fields[i]
    local kind = rec:sub(1, 1)
    if kind == "#" then
      local key, value = rec:match("^# (%S+) (.*)$")
      if key == "branch.oid" then
        status.oid = value ~= "(initial)" and value or nil
      elseif key == "branch.head" then
        status.head = value ~= "(detached)" and value or nil
      elseif key == "branch.upstream" then
        status.upstream = value
      elseif key == "branch.ab" then
        local a, b = value:match("^%+(%d+) %-(%d+)$")
        status.ahead, status.behind = tonumber(a), tonumber(b)
      end
    elseif kind == "1" then
      local xy, sub, oid, path = rec:match("^1 (..) (%S+) %S+ %S+ %S+ %S+ (%S+) (.*)$")
      table.insert(status.entries, {
        type = "ordinary",
        xy = xy,
        path = path,
        submodule = sub:sub(1, 1) == "S",
        index_oid = oid,
      })
    elseif kind == "2" then
      local xy, sub, oid, path = rec:match("^2 (..) (%S+) %S+ %S+ %S+ %S+ (%S+) %S+ (.*)$")
      i = i + 1
      table.insert(status.entries, {
        type = "rename",
        xy = xy,
        path = path,
        orig_path = fields[i],
        submodule = sub:sub(1, 1) == "S",
        index_oid = oid,
      })
    elseif kind == "u" then
      local xy, sub, path = rec:match("^u (..) (%S+) %S+ %S+ %S+ %S+ %S+ %S+ %S+ (.*)$")
      table.insert(status.entries, {
        type = "unmerged",
        xy = xy,
        path = path,
        submodule = sub:sub(1, 1) == "S",
      })
    elseif kind == "?" then
      table.insert(status.entries, {
        type = "untracked",
        xy = "??",
        path = rec:sub(3),
        submodule = false,
      })
    end
    i = i + 1
  end
  return status
end

---@class kiln.Hunk
---@field header string the full hunk header line starting with "@@"
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field lines string[] body lines including the leading " ", "+", "-" or "\"

---@class kiln.FileDiff
---@field path string path on the new side (old side for deletions)
---@field old_path string
---@field header string[] lines before the first hunk
---@field hunks kiln.Hunk[]
---@field old_blob? string
---@field new_blob? string
---@field old_mode? string
---@field new_mode? string
---@field new_file boolean
---@field deleted boolean
---@field rename boolean rename or copy
---@field typechange boolean the file changed its type, such as from a regular file to a symlink
---@field binary boolean
---@field submodule boolean
---@field info? string a one line summary shown instead of the hunks

---@param s string
---@return integer start, integer count
local function range(s)
  local start, count = s:match("^(%d+),(%d+)$")
  if start then
    return assert(tonumber(start)), assert(tonumber(count))
  end
  return assert(tonumber(s)), 1
end

---@param header string
---@return kiln.Hunk?
function M.hunk_header(header)
  local o, n = header:match("^@@ %-(%S+) %+(%S+) @@")
  if not o then
    return nil
  end
  local os, oc = range(o)
  local ns, nc = range(n)
  return {
    -- The function name git appends ends with the CR of a CRLF file; patches
    -- write their own headers, so it is only shown.
    header = (header:gsub("\r$", "")),
    old_start = os,
    old_count = oc,
    new_start = ns,
    new_count = nc,
    lines = {},
  }
end

---Extract "P" from "a/P b/P" (paths are identical when there is no rename).
---@param rest string
---@return string?
local function diff_git_path(rest)
  if rest:sub(1, 1) == '"' then
    local first = rest:match('^("[^"]*")')
    return first and M.unquote(first):sub(3)
  end
  if (#rest - 1) % 2 == 0 then
    local half = (#rest - 1) / 2
    local a, b = rest:sub(1, half), rest:sub(half + 2)
    if a:sub(3) == b:sub(3) then
      return a:sub(3)
    end
  end
  return rest:match("^a/(.-) b/")
end

---@param p string
---@return string?
local function side_path(p)
  -- git ends the line with a tab when an unquoted path contains a space.
  p = M.unquote((p:gsub("\t$", "")))
  if p == "/dev/null" then
    return nil
  end
  return (p:gsub("^[ab]/", "", 1))
end

---git shows a type change (a file that became a symlink, say) as the
---deletion of the old file followed by the creation of the new one. Join each
---such pair into one file with the hunks of both.
---@param files kiln.FileDiff[]
---@return kiln.FileDiff[]
local function join_typechanges(files)
  local out = {}
  for _, f in ipairs(files) do
    local prev = out[#out]
    if prev and prev.deleted and f.new_file and prev.path == f.path then
      prev.deleted, prev.typechange = false, true
      prev.new_mode, prev.new_blob = f.new_mode, f.new_blob
      prev.binary = prev.binary or f.binary
      prev.submodule = prev.submodule or f.submodule
      vim.list_extend(prev.header, f.header)
      vim.list_extend(prev.hunks, f.hunks)
    else
      table.insert(out, f)
    end
  end
  return out
end

---Parse a unified diff as produced by `git diff` / `git show`.
---@param out string
---@return kiln.FileDiff[]
function M.diff(out)
  local files = {} ---@type kiln.FileDiff[]
  local file ---@type kiln.FileDiff?
  local hunk ---@type kiln.Hunk?
  for _, line in ipairs(split(out, "\n")) do
    if line:sub(1, 11) == "diff --git " then
      local p = diff_git_path(line:sub(12)) or ""
      file = {
        path = p,
        old_path = p,
        header = { line },
        hunks = {},
        new_file = false,
        deleted = false,
        rename = false,
        typechange = false,
        binary = false,
        submodule = false,
      }
      hunk = nil
      table.insert(files, file)
    elseif file and line:sub(1, 2) == "@@" then
      hunk = M.hunk_header(line)
      if hunk then
        table.insert(file.hunks, hunk)
      end
    elseif file and hunk then
      local c = line:sub(1, 1)
      if c == " " or c == "+" or c == "-" or c == "\\" then
        table.insert(hunk.lines, line)
        if line:match("^[-+]Subproject commit ") then
          file.submodule = true
        end
      end
    elseif file then
      table.insert(file.header, line)
      local a, b, mode = line:match("^index (%x+)%.%.(%x+) ?(%d*)$")
      if a then
        file.old_blob, file.new_blob = a, b
        if mode ~= "" then
          file.old_mode, file.new_mode = mode, mode
        end
        if mode == "160000" then
          file.submodule = true
        end
      elseif line:match("^old mode ") then
        file.old_mode = line:sub(10)
      elseif line:match("^new mode ") then
        file.new_mode = line:sub(10)
      elseif line:match("^new file mode ") then
        file.new_file = true
        file.new_mode = line:sub(15)
      elseif line:match("^deleted file mode ") then
        file.deleted = true
        file.old_mode = line:sub(19)
      elseif line:match("^rename from ") or line:match("^copy from ") then
        file.rename = true
        file.old_path = M.unquote(line:match("^%S+ from (.*)$"))
      elseif line:match("^rename to ") or line:match("^copy to ") then
        file.path = M.unquote(line:match("^%S+ to (.*)$"))
      elseif line:match("^Binary files ") or line == "GIT binary patch" then
        file.binary = true
      elseif line:sub(1, 4) == "--- " then
        file.old_path = side_path(line:sub(5)) or file.old_path
      elseif line:sub(1, 4) == "+++ " then
        file.path = side_path(line:sub(5)) or file.old_path
      end
    end
  end
  return join_typechanges(files)
end

---Line number on the new side (worktree for unstaged, index for staged) for a hunk line.
---@param hunk kiln.Hunk
---@param index? integer
---@return integer
function M.new_side_lnum(hunk, index)
  local lnum = hunk.new_start
  for i = 1, (index or 1) - 1 do
    local c = hunk.lines[i]:sub(1, 1)
    if c == " " or c == "+" then
      lnum = lnum + 1
    end
  end
  return math.max(lnum, 1)
end

---Line number on the old side (HEAD for staged, the index for unstaged, the
---parent for a commit) for a hunk line.
---@param hunk kiln.Hunk
---@param index? integer
---@return integer
function M.old_side_lnum(hunk, index)
  local lnum = hunk.old_start
  for i = 1, (index or 1) - 1 do
    local c = hunk.lines[i]:sub(1, 1)
    if c == " " or c == "-" then
      lnum = lnum + 1
    end
  end
  return math.max(lnum, 1)
end

---Where line `lnum` of the old side of `hunks` (a diff of one file, oldest
---hunk first) is on the new side. A changed line goes to the start of what
---replaced it.
---@param hunks kiln.Hunk[]
---@param lnum integer
---@return integer
function M.map_lnum(hunks, lnum)
  local offset = 0
  for _, h in ipairs(hunks) do
    if h.old_count == 0 then
      -- Lines inserted after line old_start.
      if lnum <= h.old_start then
        break
      end
    elseif lnum < h.old_start then
      break
    elseif lnum < h.old_start + h.old_count then
      return math.max(h.new_count == 0 and h.new_start + 1 or h.new_start, 1)
    end
    offset = offset + h.new_count - h.old_count
  end
  return math.max(lnum + offset, 1)
end

---The lines of the old side that the lines `first` to `last` of the new side
---come from: the ones that stayed, and those that the changes among them
---replaced. Nil when all of them were added.
---@param hunks { old_start: integer, old_count: integer, new_start: integer, new_count: integer }[]
---@param first integer
---@param last integer
---@return integer? first, integer? last
function M.old_range(hunks, first, last)
  local from, to ---@type integer?, integer?
  local function take(a, b)
    if a <= b then
      from, to = math.min(from or a, a), math.max(to or b, b)
    end
  end
  local old, new = 1, 1 -- where the lines that stayed go on
  for _, h in ipairs(hunks) do
    -- A side without lines names the line before.
    local old_start = h.old_count == 0 and h.old_start + 1 or h.old_start
    local new_start = h.new_count == 0 and h.new_start + 1 or h.new_start
    take(math.max(first, new) - new + old, math.min(last, new_start - 1) - new + old)
    if first < new_start + h.new_count and last >= new_start then
      take(old_start, old_start + h.old_count - 1)
    end
    old, new = old_start + h.old_count, new_start + h.new_count
  end
  take(math.max(first, new) - new + old, last - new + old)
  return from, to
end

---@class kiln.Commit
---@field hash string
---@field short string
---@field subject string
---@field author_name string
---@field author_date string
---@field author_reldate string
---@field refs kiln.Ref[]
---@field stash? string selector such as "stash@{0}", for stash entries

---@class kiln.Ref
---@field name string short name, such as "main", "origin/main" or "v1"
---@field kind "head"|"branch"|"remote"|"tag" "head" is the checked out branch, or HEAD when detached

-- Needs `--decorate=full` so that the kind of each ref can be told from its prefix.
M.LOG_FORMAT = "%H%x00%h%x00%s%x00%an%x00%ad%x00%ar%x00%D%x00"
local LOG_FIELDS = 7

local REF_KINDS = {
  { "refs/heads/", "branch" },
  { "refs/remotes/", "remote" },
  { "refs/tags/", "tag" },
}

---Parse a `%D` decoration given with `--decorate=full`.
---@param s string
---@return kiln.Ref[]
function M.refs(s)
  local refs = {}
  for item in vim.gsplit(s, ", ", { plain = true, trimempty = true }) do
    local head = item:match("^HEAD %-> (.*)$")
    local name = head or item:gsub("^tag: ", "")
    local kind = "branch"
    for _, rk in ipairs(REF_KINDS) do
      if vim.startswith(name, rk[1]) then
        name, kind = name:sub(#rk[1] + 1), rk[2]
        break
      end
    end
    if head or name == "HEAD" then
      kind = "head"
    end
    table.insert(refs, { name = name, kind = kind })
  end
  return refs
end

---Parse `git log --format=<M.LOG_FORMAT>`.
---@param out string
---@return kiln.Commit[]
function M.log(out)
  local fields = split(out, "\0")
  local commits = {}
  for i = 1, #fields - LOG_FIELDS + 1, LOG_FIELDS do
    local hash = vim.trim(fields[i])
    if hash ~= "" then
      table.insert(commits, {
        hash = hash,
        short = fields[i + 1],
        subject = fields[i + 2],
        author_name = fields[i + 3],
        author_date = fields[i + 4],
        author_reldate = fields[i + 5],
        refs = M.refs(fields[i + 6]),
      })
    end
  end
  return commits
end

---Parse `git log --format=%x00%H --name-status` of one file: its path in each
---commit that changed it, by hash.
---@param out string
---@return table<string, string>
function M.log_names(out)
  local names = {}
  for _, record in ipairs(split(out, "\0")) do
    local hash = record:match("^%x+")
    -- The last column, which is the new name of a rename.
    local path = record:match("\t([^\t\n]*)\n*$")
    if hash and path then
      names[hash] = M.unquote(path)
    end
  end
  return names
end

---@class kiln.CommitDetail
---@field author string
---@field author_date string
---@field committer string
---@field commit_date string
---@field body string[]
---@field files { status: string, path: string, old_path?: string }[]

M.SHOW_FORMAT = "%an <%ae>%x00%ad%x00%cn <%ce>%x00%cd%x00%B%x00"

---Parse `git show --format=<M.SHOW_FORMAT> --name-status -z`.
---@param out string
---@return kiln.CommitDetail
function M.show(out)
  local fields = split(out, "\0")
  local detail = {
    author = fields[1] or "",
    author_date = fields[2] or "",
    committer = fields[3] or "",
    commit_date = fields[4] or "",
    body = {},
    files = {},
  }
  local body = vim.split(vim.trim(fields[5] or ""), "\n", { plain = true })
  -- The first paragraph is the subject, already shown on the commit line.
  local start = 1
  while start <= #body and body[start] ~= "" do
    start = start + 1
  end
  while start <= #body and body[start] == "" do
    start = start + 1
  end
  for i = start, #body do
    table.insert(detail.body, body[i])
  end
  local i = 6
  while i <= #fields do
    local st = vim.trim(fields[i])
    if st ~= "" then
      if st:match("^[RC]") then
        table.insert(
          detail.files,
          { status = st:sub(1, 1), old_path = fields[i + 1], path = fields[i + 2] }
        )
        i = i + 3
      else
        table.insert(detail.files, { status = st:sub(1, 1), path = fields[i + 1] })
        i = i + 2
      end
    else
      i = i + 1
    end
  end
  return detail
end

---Parse the commits a rewrite replaced, as git lists them for the
---post-rewrite hook (githooks(5)): an old and a new hash per line, maybe
---followed by more. Nil when a line is not of that form, so that a list
---git writes differently is never half read.
---@param text string
---@return table<string, string>? map old hash to new hash
function M.rewritten(text)
  local map = {}
  for line in vim.gsplit(text, "\n", { plain = true }) do
    if line ~= "" then
      local old, new, rest = line:match("^(%x+) (%x+)(.*)$")
      if
        not old
        or #old ~= #new
        or (#old ~= 40 and #old ~= 64)
        or (rest ~= "" and rest:sub(1, 1) ~= " ")
      then
        return nil
      end
      if old ~= new then
        map[old:lower()] = new:lower()
      end
    end
  end
  return map
end

---@class kiln.BlameLine
---@field hash string the commit that last changed the line, all zeros when not committed
---@field orig integer the number of the line in the file of that commit
---@field path string the path of the file in that commit
---@field previous? { hash: string, path: string } the parent and the path in it, when the
---  file was there before the commit
---@field boundary? boolean git blamed no further back than the commit: a root commit, the
---  oldest of a shallow clone, or the limit of an option such as --since

---Parse `git blame --porcelain`: one entry per line of the file, in order.
---git gives the details of a commit, `previous` included, only the first
---time it names the commit, and `filename` only when it changes.
---@param out string
---@return kiln.BlameLine[]
function M.blame(out)
  local lines = {}
  local seen = {} ---@type table<string, { path?: string, previous?: { hash: string, path: string }, boundary?: boolean }>
  local cur ---@type { hash: string, orig: integer }?
  for line in vim.gsplit(out, "\n", { plain = true }) do
    if line:sub(1, 1) == "\t" then
      if cur then
        local info = seen[cur.hash]
        table.insert(lines, {
          hash = cur.hash,
          orig = cur.orig,
          path = info.path,
          previous = info.previous,
          boundary = info.boundary,
        })
        cur = nil
      end
    elseif cur then
      local info = seen[cur.hash]
      local key, value = line:match("^(%S+) (.*)$")
      if line == "boundary" then
        info.boundary = true
      elseif key == "filename" then
        info.path = M.unquote(value)
      elseif key == "previous" then
        local hash, path = value:match("^(%x+) (.*)$")
        if hash then
          info.previous = { hash = hash, path = M.unquote(path) }
        end
      end
    else
      local hash, orig = line:match("^(%x+) (%d+) %d+")
      if hash and #hash >= 40 then
        cur = {
          hash = hash,
          orig = tonumber(orig) --[[@as integer]],
        }
        seen[hash] = seen[hash] or {}
      end
    end
  end
  return lines
end

---@class kiln.Conflict
---@field lnum integer line of the opening marker in the file
---@field lines string[] from the opening to the closing marker

local MARKER = { ["<"] = true, ["|"] = true, ["="] = true, [">"] = true }

---Whether `l` is a conflict marker: seven of `<`, `|`, `=` or `>`, then a
---space or nothing, as git diff --check finds them.
---@param l string
---@return boolean
function M.is_marker(l)
  local c = l:sub(1, 1)
  return MARKER[c] == true and l:sub(1, 7) == c:rep(7) and (#l == 7 or l:sub(8, 8) == " ")
end

---The conflicts marked in the `lines` of a file. A conflict starts at any
---marker, so that one left alone after the others were removed still counts,
---and ends at `>>>>>>>` or the end of the file.
---@param lines string[]
---@return kiln.Conflict[]
function M.conflicts(lines)
  local out, cur = {}, nil
  for i, l in ipairs(lines) do
    local marker = M.is_marker(l)
    if not cur and marker then
      cur = { lnum = i, lines = {} }
    end
    if cur then
      table.insert(cur.lines, l)
      if marker and l:sub(1, 1) == ">" then
        table.insert(out, cur)
        cur = nil
      end
    end
  end
  if cur then
    table.insert(out, cur)
  end
  return out
end

return M
