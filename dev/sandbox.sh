#!/usr/bin/env bash
# Create a small repository with history, branches and pending changes, for
# manual testing and for the demos of `mise run demo`. It is a tiny word
# counter, so that the views look like a real project.
set -euo pipefail
dir="$1"
rm -rf "$dir"
mkdir -p "$dir"
cd "$dir"
git init -q -b main
git config user.name "Kiln Sandbox"
git config user.email "sandbox@example.invalid"
git config commit.gpgsign false

# Date the commits some days ago, so that the log shows how long ago they were
# made.
now="$(date +%s)"
at() {
  export GIT_AUTHOR_DATE="$((now - $1 * 86400)) +0000"
  export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
}

write_tally() {
  local pattern="$1" lower="$2"
  cat > tally.lua <<EOF
-- Count how often each word appears in a text.
local M = {}

--- Count the words of \`text\`.
function M.count(text)
  local counts = {}
  for word in text${lower}:gmatch("${pattern}") do
    counts[word] = (counts[word] or 0) + 1
  end
  return counts
end

--- The number of words in \`counts\`.
function M.total(counts)
  local n = 0
  for _, count in pairs(counts) do
    n = n + count
  end
  return n
end

--- The words of \`counts\`, most frequent first.
function M.sorted(counts)
  local words = {}
  for word, n in pairs(counts) do
    table.insert(words, { word = word, n = n })
  end
  table.sort(words, function(a, b)
    return a.n > b.n
  end)
  return words
end

--- Read the whole file at \`path\`.
function M.read(path)
  local file = assert(io.open(path, "r"))
  local text = file:read("a")
  file:close()
  return text
end

return M
EOF
}

write_main_top() {
  local cmp="$1"
  cat > main.lua <<EOF
-- Usage: lua main.lua [--top N] FILE
local tally = require("tally")

local top = math.huge
local path
local i = 1
while arg[i] do
  if arg[i] == "--top" then
    top = tonumber(arg[i + 1])
    i = i + 2
  else
    path = arg[i]
    i = i + 1
  end
end
assert(path, "usage: lua main.lua [--top N] FILE")

local counts = tally.count(tally.read(path))
for rank, entry in ipairs(tally.sorted(counts)) do
  if rank ${cmp} top then
    break
  end
  print(entry.n, entry.word)
end
EOF
}

# The README has two typos that both main and feature/json fix, each with
# more changes of its own, so that cherry-picking "Document the --json option"
# conflicts twice in it, and each conflict is resolved by taking one side.
# Its lines are short, so that they fit the three windows of the demo.
write_readme() {
  printf '# tally\n\n%s\n\n    lua main.lua FILE\n\n%s\n' "$1" "$2" > README.md
}

at 30
write_readme "Counts words in a fiel." "Prints wrods by count."
write_tally "%a+" ""
mv tally.lua count.lua
# A file without a trailing newline.
printf '0.1.0' > VERSION
git add -A
git commit -q -m "Count the words of a file"

at 28
git mv count.lua tally.lua
git commit -q -m "Rename count.lua to tally.lua"

at 27
cat > main.lua <<'EOF'
-- Usage: lua main.lua FILE
local tally = require("tally")

local path = assert(arg[1], "usage: lua main.lua FILE")
local counts = tally.count(tally.read(path))
for word, n in pairs(counts) do
  print(n, word)
end
EOF
git add main.lua
git commit -q -m "Add a command line entry point"

at 20
cat > main.lua <<'EOF'
-- Usage: lua main.lua FILE
local tally = require("tally")

local path = assert(arg[1], "usage: lua main.lua FILE")
local counts = tally.count(tally.read(path))
for _, entry in ipairs(tally.sorted(counts)) do
  print(entry.n, entry.word)
end
EOF
git commit -q -am "Print the most frequent words first" \
  -m "pairs() visits the words in no particular order."

at 12
write_tally "%a+" ":lower()"
git commit -q -am "Ignore case when counting words" \
  -m "\"The\" and \"the\" are the same word."
ignore_case="$(git rev-parse HEAD)"

# A branch that left main before "Ignore case" and took it with a
# cherry-pick, so that it has a commit main also has.
at 16
git switch -q -c feature/json HEAD~1
cat > json.lua <<'EOF'
-- Write the counts as a JSON object.
local M = {}

function M.encode(words)
  local parts = {}
  for _, entry in ipairs(words) do
    table.insert(parts, ("%q: %d"):format(entry.word, entry.n))
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end

return M
EOF
cat > main.lua <<'EOF'
-- Usage: lua main.lua [--json] FILE
local tally = require("tally")
local json = require("json")

local as_json = arg[1] == "--json"
local path = assert(arg[as_json and 2 or 1], "usage: lua main.lua [--json] FILE")
local words = tally.sorted(tally.count(tally.read(path)))
if as_json then
  print(json.encode(words))
else
  for _, entry in ipairs(words) do
    print(entry.n, entry.word)
  end
end
EOF
git add json.lua main.lua
git commit -q -m "Print the counts as JSON with --json"
at 11
git cherry-pick "$ignore_case" >/dev/null
at 10
write_readme "Counts words in a file,
as text or as JSON." "Prints words by count."
git commit -q -am "Document the --json option"

# A branch merged into main.
at 9
git switch -q main
git switch -q -c fix/apostrophes
write_tally "%a+'?%a*" ":lower()"
git commit -q -am "Count words with an apostrophe as one word" \
  -m "\"don't\" was counted as \"don\" and \"t\"."
at 8
git switch -q main
git merge -q --no-ff fix/apostrophes -m "Merge branch 'fix/apostrophes'"

at 5
write_main_top ">="
git commit -q -am "Limit the output with --top"

at 3
write_readme "Counts words in a file." "Prints words by count,
most frequent first;
\`--top N\` stops at N."
git commit -q -am "Document the --top option"

at 1
write_main_top ">"
git commit -q -am "fixup! Limit the output with --top"

# A stash entry, made two hours ago.
export GIT_AUTHOR_DATE="$((now - 7200)) +0000"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
sed -i.bak 's/^local top = math.huge$/local top, min = math.huge, 1/' main.lua
rm main.lua.bak
git stash push -q -m "Try a --min option"
unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE

# Unstaged changes in three hunks of tally.lua: a changed line, a changed
# block, and inserted lines that end with a debug print to leave unstaged.
awk '
  /^  for word in text/ { gsub(/%a/, "%w") }
  $0 == "    return a.n > b.n" {
    print "    if a.n ~= b.n then"
    print "      return a.n > b.n"
    print "    end"
    $0 = "    return a.word < b.word"
  }
  { print }
  $0 == "  local text = file:read(\"a\")" {
    print "  -- Read Windows line endings as Unix ones."
    print "  text = text:gsub(\"\\r\\n\", \"\\n\")"
    print "  print(\"debug\", #text)"
  }
' tally.lua > tally.lua.tmp
mv tally.lua.tmp tally.lua
printf '0.2.0' > VERSION
# Staged change.
printf '\n## License\n\nMIT\n' >> README.md
git add README.md
# Untracked file.
printf -- '- Read from stdin when no file is given\n' > TODO.md
echo "sandbox created at $dir"
