local h = require("helpers")

local function open_status(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "status", kind = "replace" })
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end

local function find(pattern)
  for i, l in ipairs(h.lines()) do
    if l:find(pattern) then
      return i
    end
  end
end

local function wait_line(pattern)
  h.wait(function()
    return find(pattern) ~= nil
  end, pattern)
  return find(pattern)
end

local function hunks()
  local n = 0
  for _, l in ipairs(h.lines()) do
    if l:find("^  @@") then
      n = n + 1
    end
  end
  return n
end

local function cached(dir)
  return h.sh(dir, "git diff --cached --no-color -U0 | grep '^[-+][^-+]' || true")
end

local SETUP = "seq 1 20 > n.txt && git add n.txt && git commit -qm init"
  .. " && perl -pi -e 's/^3$/three/; s/^15$/fifteen/' n.txt"

return {
  {
    "a stash entry shows how long ago it was made at the right edge, outside the text",
    function()
      local dir =
        h.repo("echo a > f && git add f && git commit -qm c1 && echo b > f && git stash -q")
      open_status(dir)
      local l = wait_line("^stash@{0} WIP on main: ")
      local virt
      for _, m in
        ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { l - 1, 0 }, { l - 1, -1 }, {
          details = true,
        }))
      do
        virt = m[4].virt_text or virt
      end
      -- Relative to the fixed now of the tests (tests/run.lua).
      h.eq({ { "in the future", "KilnInfo" } }, virt)
      assert(not h.lines()[l]:find("future", 1, true), h.lines()[l])
    end,
  },
  {
    "Za stages again what was staged, and fails as git does when the index refuses it",
    function()
      local dir = h.repo("seq 1 10 > f && git add f && git commit -qm c1")
      open_status(dir)
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      local ok, err = pcall(function()
        h.sh(dir, "perl -pi -e 's/^5$/X/' f && git add f")
        wait_line("^Staged %(1%)")
        vim.cmd("normal Zz")
        wait_line("^Stashes %(1%)")
        vim.api.nvim_win_set_cursor(0, { find("^stash@{0} "), 0 })
        vim.cmd("normal Za")
        h.settle()
        h.eq("M  f\n", h.sh(dir, "git status --porcelain"), "applied and staged")
        h.settle()
        -- A commit that changes the lines around makes the staged change
        -- no longer apply to the index as it is: git refuses --index.
        h.sh(dir, "git checkout -q -- . && git reset -q --hard && perl -pi -e 's/^2$/Y/' f")
        h.sh(dir, "git commit -qam c2")
        vim.cmd("normal Za")
        h.wait(function()
          for _, m in ipairs(msgs) do
            if m:find("git stash apply --index stash@{0} failed", 1, true) then
              return true
            end
          end
        end, "failure")
        h.eq("", h.sh(dir, "git status --porcelain"))
      end)
      vim.notify = orig
      assert(ok, err)
    end,
  },
  {
    "shows sections and stages a whole hunk",
    function()
      local dir = h.repo(SETUP .. " && echo x > new.txt")
      open_status(dir)
      wait_line("^Unstaged %(1%)")
      assert(find("^Untracked %(1%)"))
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      vim.cmd("normal >")
      local hunk = wait_line("^  @@ %-1,6")
      vim.api.nvim_win_set_cursor(0, { hunk, 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("-3\n+three\n", cached(dir), "first hunk staged")
      -- The cursor moves to the next hunk of the same file.
      h.wait(function()
        return find("^Staged %(1%)") ~= nil
      end)
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -12,7 +12,7 @@"))
    end,
  },
  {
    "stages and unstages single lines",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+fifteen"), 0 })
      vim.cmd("normal Vs")
      h.settle()
      h.eq("+fifteen\n", cached(dir), "added line staged")
      -- Now unstage it again from the Staged section.
      vim.api.nvim_win_set_cursor(0, { wait_line("^Staged"), 0 })
      vim.cmd("normal j>")
      local line
      h.wait(function()
        line = nil
        local in_staged = false
        for i, l in ipairs(h.lines()) do
          in_staged = in_staged or l:find("^Staged") ~= nil
          if in_staged and l == "  +fifteen" then
            line = i
          end
        end
        return line ~= nil
      end, "staged diff expanded")
      vim.api.nvim_win_set_cursor(0, { line, 0 })
      vim.cmd("normal Vu")
      h.settle()
      h.eq("", cached(dir), "line unstaged")
    end,
  },
  {
    "stages lines of a file whose name has a tab, not of the file named before the tab",
    function()
      -- Unquoted, "--- a/x<TAB>y" is the file x with a timestamp to git apply.
      local dir = h.repo(
        "seq 1 5 > x && seq 1 5 > \"$(printf 'x\\ty')\" && git add -A && git commit -qm i"
          .. " && perl -pi -e 's/^3$/three/' \"$(printf 'x\\ty')\""
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line('^M "x\\ty"$'), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+three$"), 0 })
      vim.cmd("normal Vs")
      h.settle()
      assert(h.sh(dir, "git diff --cached --name-only -z") ~= "", "line staged")
      h.eq("x\ty\0", h.sh(dir, "git diff --cached --name-only -z"))
    end,
  },
  {
    "a name with a newline is shown quoted as git quotes it, and its lines are staged",
    function()
      local dir = h.repo(
        "seq 1 5 > \"$(printf 'a\\nb')\" && git add -A && git commit -qm i"
          .. " && perl -pi -e 's/^3$/three/' \"$(printf 'a\\nb')\" && echo u > \"$(printf 'u\\nv')\""
      )
      open_status(dir)
      wait_line('^%? "u\\nv"$')
      vim.api.nvim_win_set_cursor(0, { wait_line('^M "a\\nb"$'), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+three$"), 0 })
      vim.cmd("normal Vs")
      h.settle()
      assert(h.sh(dir, "git diff --cached --name-only -z") ~= "", "line staged")
      h.eq("a\nb\0", h.sh(dir, "git diff --cached --name-only -z"))
      wait_line("^Staged %(1%)")
      vim.api.nvim_win_set_cursor(0, { wait_line('^%? "u\\nv"$'), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("a\nb\0u\nv\0", h.sh(dir, "git diff --cached --name-only -z"), "untracked file staged")
    end,
  },
  {
    "after an operation the cursor stays where it was in the file",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      -- A selected context line stays, and so does the cursor on it.
      local two = wait_line("^   2$")
      vim.api.nvim_win_set_cursor(0, { two, 0 })
      vim.cmd("normal Vjs")
      h.settle()
      assert(cached(dir) == "-3\n" and not find("^  %-3$"), "removed line staged")
      h.eq("   2", vim.api.nvim_get_current_line())
      -- A staged line is gone: the cursor takes the line that followed it.
      vim.api.nvim_win_set_cursor(0, { find("^  %+three"), 0 })
      vim.cmd("normal Vs")
      h.settle()
      assert(cached(dir) == "-3\n+three\n" and not find("^  %+three"), "added line staged")
      h.eq("  @@ -12,7 +12,7 @@", vim.api.nvim_get_current_line():sub(1, 19))
      -- Nothing follows the last hunk: the cursor stays at the end of the file.
      vim.api.nvim_win_set_cursor(0, { wait_line("^   18$"), 0 })
      vim.cmd("normal s")
      h.wait(function()
        return not find("^Unstaged")
      end, "file staged")
      -- Unstaged is gone, so the cursor goes to Staged, which took its place.
      h.eq("Staged (1)", vim.api.nvim_get_current_line())
    end,
  },
  {
    "the cursor stays in its section when the file under it leaves",
    function()
      local dir = h.repo(
        SETUP .. " && echo a > a.txt && git add a.txt && git commit -qm a && echo b >> a.txt"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal s")
      wait_line("^Staged")
      -- The last file left: the cursor stays at the end of Unstaged.
      h.eq("M a.txt", vim.api.nvim_get_current_line())
      vim.cmd("normal >")
      wait_line("^  @@")
      vim.api.nvim_win_set_cursor(0, { find("^Staged") + 1, 0 })
      vim.cmd("normal u")
      h.wait(function()
        return not find("^Staged")
      end, "unstaged")
      -- Staged is gone: the first file of Unstaged above.
      h.eq("M a.txt", vim.api.nvim_get_current_line())
      vim.api.nvim_win_set_cursor(0, { find("^M a.txt"), 0 })
      vim.cmd("normal s")
      h.wait(function()
        return find("^Unstaged %(1%)") ~= nil
      end, "a.txt staged")
      -- The file that took its place.
      h.eq("M n.txt", vim.api.nvim_get_current_line())
    end,
  },
  {
    "when its section goes the cursor moves to the neighboring files",
    function()
      local dir = h.repo(
        SETUP
          .. " && echo a > a.txt && git add a.txt && git commit -qm a && echo b >> a.txt"
          .. " && echo u > u.txt"
      )
      open_status(dir)
      -- Staging all of Unstaged lands on the Staged heading below, not on
      -- Untracked above.
      vim.api.nvim_win_set_cursor(0, { wait_line("^Unstaged"), 0 })
      vim.cmd("normal s")
      h.wait(function()
        return not find("^Unstaged")
      end, "section staged")
      h.eq("Staged (2)", vim.api.nvim_get_current_line())
      -- Unstaging all of Staged lands on the Unstaged heading above.
      vim.api.nvim_win_set_cursor(0, { find("^Staged"), 0 })
      vim.cmd("normal u")
      h.wait(function()
        return not find("^Staged")
      end, "section unstaged")
      h.eq("Unstaged (2)", vim.api.nvim_get_current_line())
    end,
  },
  {
    "with nothing below, a vanished section falls back to Untracked like fugitive",
    function()
      local dir = h.repo(SETUP .. " && echo u > u.txt && echo v > v.txt")
      open_status(dir)
      -- From a file: the first file of Untracked.
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.wait(function()
        return not find("^Unstaged")
      end, "file discarded")
      h.eq("? u.txt", vim.api.nvim_get_current_line())
      -- From the heading: the Untracked heading.
      h.sh(dir, "echo more >> n.txt")
      vim.cmd("doautocmd FocusGained")
      vim.api.nvim_win_set_cursor(0, { wait_line("^Unstaged"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.wait(function()
        return not find("^Unstaged")
      end, "section discarded")
      h.eq("Untracked (2)", vim.api.nvim_get_current_line())
    end,
  },
  {
    "staged and unstaged changes arrive collapsed",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
      vim.cmd("normal s")
      wait_line("^Staged")
      h.eq(1, hunks())
      -- Unstaging into a file already shown keeps it expanded.
      vim.api.nvim_win_set_cursor(0, { find("^Staged") + 1, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return hunks() == 2
      end, "staged diff expanded")
      vim.cmd("normal u")
      h.wait(function()
        return not find("^Staged")
      end, "unstaged")
      h.eq(2, hunks())
      -- Stage the whole file, then unstage it: it comes back collapsed.
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      vim.cmd("normal s")
      vim.api.nvim_win_set_cursor(0, { wait_line("^Staged") + 1, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return hunks() == 2
      end, "staged diff expanded")
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      vim.cmd("normal u")
      wait_line("^Unstaged")
      -- Back in Unstaged, the file does not reuse its old expand state.
      h.wait(function()
        return not find("^Staged")
      end, "unstaged")
      h.eq(nil, find("^  @@"))
    end,
  },
  {
    "a file staged hunk by hunk comes back collapsed when unstaged",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
      vim.cmd("normal s")
      vim.api.nvim_win_set_cursor(0, { wait_line("^Staged"), 0 })
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-12,7"), 0 })
      vim.cmd("normal s")
      h.wait(function()
        return not find("^Unstaged")
      end, "all hunks staged")
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      vim.cmd("normal u")
      wait_line("^Unstaged")
      h.wait(function()
        return not find("^Staged")
      end, "unstaged")
      h.eq(0, hunks())
    end,
  },
  {
    "visual selection across files stages both",
    function()
      local dir = h.repo(
        SETUP .. " && echo a > a.txt && git add a.txt && git commit -qm a && echo b >> a.txt"
      )
      open_status(dir)
      local first = wait_line("^M a.txt")
      local second = find("^M n.txt")
      vim.api.nvim_win_set_cursor(0, { first, 0 })
      vim.cmd("normal V" .. (second - first) .. "js")
      h.settle()
      h.eq("a.txt\nn.txt\n", h.sh(dir, "git diff --cached --name-only"), "both files staged")
    end,
  },
  {
    "a selection of diff lines takes no file or section it crosses",
    function()
      local setup = "printf '1\\n2\\n' > m && seq 1 10 > n && echo s > s && git add . && git commit -qm i"
        .. " && printf '1\\ntwo\\n' > m && perl -pi -e 's/^2$/x/; s/^9$/y/' n"
        .. " && echo t > s && git add s"
      -- From the last lines of m, across the file line of n, to its first
      -- change: the second hunk of n stays.
      local dir = h.repo(setup)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M m$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n$"), 0 })
      vim.cmd("normal >")
      wait_line("^  %+y$")
      local from, to = find("^  %-2$"), find("^  %+x$")
      vim.api.nvim_win_set_cursor(0, { from, 0 })
      vim.cmd("normal V" .. (to - from) .. "js")
      h.settle()
      h.eq("m\nn\ns\n", h.sh(dir, "git diff --cached --name-only"), "staged")
      h.settle()
      h.eq("-2\n+two\n-2\n+x\n-s\n+t\n", cached(dir))
      -- From the last line of n, across the Staged heading and its file line:
      -- s keeps its staged change.
      dir = h.repo(setup)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n$"), 0 })
      vim.cmd("normal >")
      from = wait_line("^  %-9$")
      to = find("^M s$")
      vim.api.nvim_win_set_cursor(0, { from, 0 })
      h.confirming(1, function()
        vim.cmd("normal V" .. (to - from) .. "jx")
        h.settle()
        assert(not h.sh(dir, "git diff -- n"):find("+y", 1, true), "discarded")
      end)
      h.settle()
      h.eq("-s\n+t\n", cached(dir))
      h.eq("t\n", h.sh(dir, "cat s"))
    end,
  },
  {
    "normal mode on any line of a hunk acts on the whole hunk",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      -- A context line inside the second hunk.
      vim.api.nvim_win_set_cursor(0, { wait_line("^   13$"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("-15\n+fifteen\n", cached(dir), "second hunk staged")
    end,
  },
  {
    "discards hunks, lines, files and untracked files",
    function()
      local dir = h.repo(SETUP .. " && echo u > untracked.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      -- Discard only the added line of the first hunk: "3" stays removed.
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+three"), 0 })
      h.confirming(1, function()
        vim.cmd("normal Vx")
      end)
      h.settle()
      h.eq("4\n", h.sh(dir, "sed -n 3p n.txt"), "added line discarded")
      h.wait(function()
        return not find("^  %+three")
      end, "added line gone from the view")
      -- Whole hunk from a context line.
      vim.api.nvim_win_set_cursor(0, { wait_line("^   13$"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.settle()
      h.eq("15\n", h.sh(dir, "sed -n 14p n.txt"), "second hunk discarded")
      h.wait(function()
        return not find("^  %+fifteen")
      end, "second hunk gone from the view")
      vim.api.nvim_win_set_cursor(0, { wait_line("^%? untracked.txt"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.settle()
      h.eq(0, vim.fn.filereadable(dir .. "/untracked.txt"), "untracked file deleted")
      h.wait(function()
        return not find("^Untracked")
      end, "untracked section gone")
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.settle()
      h.eq("", h.sh(dir, "git status --porcelain"), "file restored")
      require("kiln").setup({})
    end,
  },
  {
    "discard asks first and keeps everything when declined",
    function()
      local dir = h.repo(SETUP .. " && echo u > untracked.txt")
      open_status(dir)
      local before = h.sh(dir, "git status --porcelain && git diff")
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      local asked = h.confirming(2, function()
        vim.cmd("normal x")
      end)
      h.eq({ "Discard n.txt?" }, asked)
      vim.api.nvim_win_set_cursor(0, { wait_line("^Untracked"), 0 })
      vim.cmd("normal V4j")
      asked = h.confirming(2, function()
        vim.cmd("normal x")
      end)
      h.eq({ "Discard 2 files?" }, asked)
      h.settle()
      h.eq(before, h.sh(dir, "git status --porcelain && git diff"))
    end,
  },
  {
    "with confirm_discard off, discard does not ask",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      require("kiln").setup({ confirm_discard = false })
      local ok, err = pcall(function()
        vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
        local asked = h.confirming(2, function()
          vim.cmd("normal x")
        end)
        h.eq({}, asked)
        h.settle()
        h.eq("", h.sh(dir, "git status --porcelain"), "discarded")
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "discarding an untracked directory keeps what git clean -d keeps",
    function()
      local dir = h.repo(
        "echo '*.log' > .gitignore && git add .gitignore && git commit -qm init"
          .. " && mkdir -p d && echo a > d/a && echo l > d/b.log"
          .. " && git init -q d/inner && echo z > d/inner/z"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^%? d/"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.settle()
      h.eq(nil, vim.uv.fs_stat(dir .. "/d/a"), "d/a deleted")
      assert(vim.uv.fs_stat(dir .. "/d/b.log"), "ignored file kept")
      assert(vim.uv.fs_stat(dir .. "/d/inner/.git"), "nested repository kept")
      assert(vim.uv.fs_stat(dir .. "/d/inner/z"), "nested repository kept")
    end,
  },
  {
    "discard resets a staged file to HEAD",
    function()
      local dir = h.repo(SETUP .. " && git add n.txt && echo more >> n.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^Staged"), 0 })
      local asked = h.confirming(1, function()
        vim.cmd("normal jx")
      end)
      h.eq({ "Discard n.txt (staged and unstaged changes)?" }, asked)
      h.settle()
      h.eq("", h.sh(dir, "git status --porcelain"), "staged file reset")
      require("kiln").setup({})
    end,
  },
  {
    "discard refuses, without asking, to restore a file over untracked files",
    function()
      local INIT = "echo head > a && mkdir d && echo f > d/f && echo o > old"
        .. " && git add -A && git commit -qm init && "
      local cases = {
        -- Deleted from the index, while a file of the same name is in the worktree.
        { INIT .. "git rm -q --cached a && echo mine > a", "^Staged", "a", "a" },
        -- Renamed, while a new file took the old name.
        { INIT .. "git mv old new && echo mine > old", "^Staged", "old", "old" },
        -- Deleted in the worktree, where a directory of untracked files is now.
        { INIT .. "rm a && mkdir a && echo mine > a/x", "^Unstaged", "a", "a/x" },
        -- Deleted in the worktree, where an untracked file holds its directory's name.
        { INIT .. "rm -r d && echo mine > d", "^Unstaged", "d", "d" },
      }
      for _, c in ipairs(cases) do
        -- What is in the way, and the file in it that must be kept.
        local setup, section, way, kept = unpack(c)
        local dir = h.repo(setup)
        open_status(dir)
        local before = h.sh(dir, "git status --porcelain && git diff --cached")
        vim.api.nvim_win_set_cursor(0, { wait_line(section) + 1, 0 })
        local msgs, restore = h.capture_notify()
        local ok, err = pcall(function()
          local asked = h.confirming(1, function()
            vim.cmd("normal x")
          end)
          h.eq({}, asked, setup)
          h.wait(function()
            return #msgs > 0
          end, "refusal")
          h.settle()
        end)
        restore()
        assert(ok, err)
        assert(table.concat(msgs, "\n"):find("untracked " .. way, 1, true), msgs[1])
        h.eq("mine\n", h.sh(dir, "cat " .. kept), setup)
        h.eq(before, h.sh(dir, "git status --porcelain && git diff --cached"), setup)
      end
    end,
  },
  {
    "discard restores the files that nothing untracked is in the way of",
    function()
      local dir = h.repo(
        "echo head > a && echo b > b && git add -A && git commit -qm init"
          .. " && git rm -q --cached a && echo mine > a && git rm -q b"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^Staged"), 0 })
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        local asked = h.confirming(1, function()
          vim.cmd("normal x")
        end)
        h.eq({ "Discard b (staged and unstaged changes)?" }, asked)
        h.settle()
        assert(vim.uv.fs_stat(dir .. "/b") ~= nil, "b restored")
      end)
      restore()
      assert(ok, err)
      assert(table.concat(msgs, "\n"):find("untracked a", 1, true), msgs[1])
      h.eq("mine\n", h.sh(dir, "cat a"))
      h.eq("D  a\n?? a\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "discarding staged hunks or lines is refused without asking",
    function()
      local dir = h.repo(SETUP .. " && git add n.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      local hunk = wait_line("^  @@ %-1,6")
      local before = cached(dir)
      for _, keys in ipairs({ "x", "jVx" }) do
        vim.api.nvim_win_set_cursor(0, { hunk, 0 })
        local msgs, restore = h.capture_notify()
        local asked = h.confirming(1, function()
          vim.cmd("normal " .. keys)
        end)
        restore()
        h.eq({}, asked, keys)
        h.eq({ "kiln: n.txt: discarding hunks or lines only works on unstaged changes" }, msgs)
        h.settle()
        h.eq(before, cached(dir))
      end
    end,
  },
  {
    "a hunk header in a visual selection selects none of its lines",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      -- The header, two context lines and the removed line.
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
      vim.cmd("normal V3js")
      h.settle()
      h.eq("-3\n", cached(dir), "removed line staged")
      -- The header alone selects nothing.
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-11,7"), 0 })
      local msgs, restore = h.capture_notify()
      vim.cmd("normal Vs")
      restore()
      h.eq({ "kiln: nothing to stage" }, msgs)
      h.settle()
      h.eq("-3\n", cached(dir))
      -- The same in the diff of a stash entry.
      h.sh(dir, "git reset -q && git stash -q -m hunks")
      vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} On main: hunks$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  M n%.txt$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^    @@ %-12,7"), 0 })
      vim.cmd("normal V5jZa")
      h.settle()
      h.eq(
        "-15\n+fifteen\n",
        h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"),
        "selected lines applied"
      )
    end,
  },
  {
    "s, u and x pressed again before the view is redrawn act on the redrawn view",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        -- The cursor goes on to the second hunk, which the second s stages.
        vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
        vim.cmd("normal s")
        vim.cmd("normal s")
        h.settle()
        h.eq("-3\n+three\n-15\n+fifteen\n", cached(dir), "both hunks staged")
        vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
        vim.cmd("normal u")
        vim.cmd("normal u")
        h.settle()
        h.eq("", cached(dir), "both hunks unstaged")
        vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line("^  @@ %-1,6"), 0 })
        local asked = h.confirming(1, function()
          vim.cmd("normal x")
          vim.cmd("normal x")
          h.settle()
          h.eq("", h.sh(dir, "git status --porcelain"), "both hunks discarded")
        end)
        h.eq(2, #asked)
        h.settle()
      end)
      restore()
      assert(ok, err)
      h.eq({}, msgs)
    end,
  },
  {
    "opens in a split above the window and opens files in that window",
    function()
      local dir = h.repo(SETUP .. " && echo u > u.txt")
      vim.cmd.cd(dir)
      vim.cmd("edit n.txt")
      local work = vim.api.nvim_get_current_win()
      require("kiln").open({ view = "status" })
      wait_line("^Unstaged")
      h.eq(1, #vim.api.nvim_list_tabpages())
      local status_win = vim.api.nvim_get_current_win()
      h.eq({ "col", { { "leaf", status_win }, { "leaf", work } } }, vim.fn.winlayout())
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+fifteen"), 0 })
      vim.cmd("normal \r")
      h.eq(work, vim.api.nvim_get_current_win())
      h.eq(15, vim.fn.line("."))
      -- The next file goes to the same window.
      vim.api.nvim_set_current_win(status_win)
      vim.api.nvim_win_set_cursor(0, { find("^%? u.txt"), 0 })
      vim.cmd("normal \r")
      h.eq(work, vim.api.nvim_get_current_win())
      h.eq("u.txt", vim.fn.expand("%:t"))
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      -- gq closes the status window.
      vim.api.nvim_set_current_win(status_win)
      vim.cmd("normal gq")
      h.eq({ work }, vim.api.nvim_tabpage_list_wins(0))
    end,
  },
  {
    "files open in the window the view was opened from",
    function()
      local dir = h.repo(SETUP)
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("vsplit")
      local work = vim.api.nvim_get_current_win()
      require("kiln").open({ view = "status", kind = "split" })
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal \r")
      h.eq(work, vim.api.nvim_get_current_win())
      h.eq("n.txt", vim.fn.expand("%:t"))
      h.eq(3, #vim.api.nvim_tabpage_list_wins(0))
    end,
  },
  {
    "files open in the window under a float view",
    function()
      local dir = h.repo(SETUP)
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local work = vim.api.nvim_get_current_win()
      require("kiln").open({ view = "status", kind = "float" })
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal \r")
      h.eq({ work }, vim.api.nvim_tabpage_list_wins(0))
      h.eq("n.txt", vim.fn.expand("%:t"))
    end,
  },
  {
    "files skip the windows of other views and of help",
    function()
      local dir = h.repo(SETUP)
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local work = vim.api.nvim_get_current_win()
      vim.cmd("help help")
      require("kiln").open({ view = "log", kind = "split" })
      require("kiln").open({ view = "status", kind = "split" })
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal \r")
      h.eq(work, vim.api.nvim_get_current_win())
      h.eq("n.txt", vim.fn.expand("%:t"))
    end,
  },
  {
    "files skip sidebars such as a file tree",
    function()
      local dir = h.repo(SETUP)
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local work = vim.api.nvim_get_current_win()
      vim.cmd("topleft vnew")
      vim.bo.buftype = "nofile"
      vim.wo.winfixwidth = true
      require("kiln").open({ view = "status", kind = "split" })
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal \r")
      h.eq(work, vim.api.nvim_get_current_win())
      h.eq("n.txt", vim.fn.expand("%:t"))
    end,
  },
  {
    "navigates hunks, files and sections",
    function()
      local dir = h.repo(
        SETUP
          .. " && echo a > a.txt && git add a.txt && git commit -qm a"
          .. " && echo b >> a.txt && echo s > s.txt && git add s.txt && echo u > u.txt"
      )
      open_status(dir)
      -- Diffs start collapsed.
      wait_line("^Unstaged")
      h.eq(nil, find("^  @@"))
      vim.api.nvim_win_set_cursor(0, { find("^Staged"), 0 })
      press("=")
      wait_line("^  @@ %-0,0")
      vim.api.nvim_win_set_cursor(0, { find("^Unstaged"), 0 })
      press("=")
      wait_line("^  @@ %-1,6")
      vim.cmd("normal gg]c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -1 +1,2 @@"))
      vim.cmd("normal ]c]c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -12,7"))
      vim.cmd("normal [c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -1,6"))
      vim.cmd("normal ]m")
      h.eq("A s.txt", vim.api.nvim_get_current_line())
      vim.cmd("normal [/")
      h.eq("M n.txt", vim.api.nvim_get_current_line())
      vim.cmd("normal ]]")
      h.eq("Staged (1)", vim.api.nvim_get_current_line())
      vim.cmd("normal [[")
      h.eq("Unstaged (2)", vim.api.nvim_get_current_line())
      vim.cmd("normal [[")
      h.eq("Untracked (1)", vim.api.nvim_get_current_line())
      -- A count goes that many, or as far as there are.
      vim.cmd("normal gg3]c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -12,7"))
      vim.cmd("normal 2[c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -1 +1,2 @@"))
      vim.cmd("normal 9]c")
      assert(vim.startswith(vim.api.nvim_get_current_line(), "  @@ -0,0"))
      vim.cmd("normal gg2]m")
      h.eq("M a.txt", vim.api.nvim_get_current_line())
      vim.cmd("normal gg3]]")
      h.eq("Staged (1)", vim.api.nvim_get_current_line())
      -- In visual mode they extend the selection, as the motions of Vim do.
      local from = find("^Unstaged")
      vim.api.nvim_win_set_cursor(0, { from, 0 })
      local function selection()
        return { vim.fn.mode(), vim.fn.line("v"), vim.fn.line(".") }
      end
      vim.cmd("normal V2]c")
      h.eq({ "V", from, find("^  @@ %-1,6") }, selection())
      vim.cmd("normal o[[")
      h.eq({ "V", find("^  @@ %-1,6"), find("^Untracked") }, selection())
      vim.cmd("normal! \27")
    end,
  },
  {
    "tab toggles files and whole sections",
    function()
      local dir = h.repo(
        SETUP .. " && echo a > a.txt && git add a.txt && git commit -qm a && echo b >> a.txt"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      h.eq(nil, find("^  @@"))
      press("=")
      wait_line("^  @@ %-1,6")
      press("j=")
      h.wait(function()
        return find("^  @@") == nil
      end, "collapsed from inside the diff")
      h.eq("M n.txt", vim.api.nvim_get_current_line())
      vim.api.nvim_win_set_cursor(0, { find("^Unstaged"), 0 })
      press("=")
      wait_line("^  @@ %-1 %+1,2")
      assert(find("^  @@ %-1,6"))
      press("=")
      h.wait(function()
        return find("^  @@") == nil
      end, "section collapsed")
      -- Over a selection, each file toggles on its own: a.txt opens while
      -- n.txt, open, closes.
      vim.api.nvim_win_set_cursor(0, { find("^M n.txt"), 0 })
      press("=")
      wait_line("^  @@ %-1,6")
      vim.api.nvim_win_set_cursor(0, { find("^M a.txt"), 0 })
      vim.cmd("normal V" .. (find("^M n.txt") - find("^M a.txt")) .. "j=")
      wait_line("^  @@ %-1 %+1,2")
      h.wait(function()
        return find("^  @@ %-1,6") == nil
      end, "n.txt collapsed")
      require("kiln").setup({})
    end,
  },
  {
    "expands a staged rename",
    function()
      local dir = h.repo(SETUP .. " && git checkout -q n.txt && git mv n.txt m.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^R m.txt %(from n.txt%)"), 0 })
      vim.cmd("normal >")
      wait_line("^  %(no content changes%)")
    end,
  },
  {
    "a staged copy names its source, and x discards the copy alone",
    function()
      -- git finds copies of files changed in the same change.
      local dir = h.repo(
        SETUP
          .. " && git config diff.renames copies"
          .. " && git show HEAD:n.txt > m.txt && git add n.txt m.txt"
      )
      h.eq("C  n.txt -> m.txt\nM  n.txt\n", h.sh(dir, "git status --porcelain"))
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^C m.txt %(from n.txt%)$"), 0 })
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.wait(function()
        return not find("^C m.txt")
      end, "copy discarded")
      h.eq("M  n.txt\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "u before the first commit leaves the file untracked, and after it unstages",
    function()
      local dir = h.repo("echo a > f && git add f")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^A f$"), 0 })
      vim.cmd("normal u")
      h.settle()
      h.eq("?? f\n", h.sh(dir, "git status --porcelain"), "unstaged before the first commit")
      h.settle()
      h.sh(dir, "git add f")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^A f$"), 0 })
      -- The first commit is made outside before the view knows of it.
      h.sh(dir, "git commit -qm first && echo b >> f && git add f")
      vim.cmd("normal u")
      h.settle()
      h.eq(" M f\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "s on a rename in the worktree stages both of its paths",
    function()
      local dir = h.repo(SETUP .. " && git checkout -q n.txt && mv n.txt m.txt && git add -N m.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^R m.txt %(from n.txt%)$"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("R  n.txt -> m.txt\n", h.sh(dir, "git status --porcelain"), "rename staged")
      -- s on a staged rename with changes left in the worktree stages them.
      h.sh(dir, "echo 21 >> m.txt")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M m.txt$"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("R  n.txt -> m.txt\n", h.sh(dir, "git status --porcelain"), "changes staged")
    end,
  },
  {
    "hunks and lines of an intent-to-add file are staged and discarded",
    function()
      local setup = "echo b > b && git add b && git commit -qm i && seq 1 4 > ita && git add -N ita"
      local function index(dir)
        return h.sh(dir, "git cat-file blob :ita")
      end
      -- A line, then the whole hunk.
      for _, case in ipairs({ { "^  %+2$", "Vs", "2\n" }, { "^  @@", "s", "1\n2\n3\n4\n" } }) do
        local dir = h.repo(setup)
        open_status(dir)
        vim.api.nvim_win_set_cursor(0, { wait_line("^A ita$"), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line(case[1]), 0 })
        local msgs, restore = h.capture_notify()
        vim.cmd("normal " .. case[2])
        local ok = pcall(h.wait, function()
          return index(dir) ~= ""
        end)
        restore()
        assert(ok, table.concat(msgs, "\n"))
        h.eq(case[3], index(dir))
      end
      -- Discarding a line takes it out of the file, which stays intent-to-add.
      local dir = h.repo(setup)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^A ita$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+4$"), 0 })
      local msgs, restore = h.capture_notify()
      local ok = pcall(h.confirming, 1, function()
        vim.cmd("normal Vx")
        h.settle()
        h.eq("1\n2\n3\n", h.sh(dir, "cat ita"))
      end)
      restore()
      assert(ok, table.concat(msgs, "\n"))
      h.eq(" A ita\n", h.sh(dir, "git status --porcelain -- ita"))
      -- Discarding the file deletes it, as for an untracked file, and so
      -- does discarding every line of it.
      for _, keys in ipairs({ "x", "VGx" }) do
        dir = h.repo(setup)
        open_status(dir)
        vim.api.nvim_win_set_cursor(0, { wait_line("^A ita$"), 0 })
        if keys ~= "x" then
          vim.cmd("normal >")
          vim.api.nvim_win_set_cursor(0, { wait_line("^  %+1$"), 0 })
        end
        h.confirming(1, function()
          vim.cmd("normal " .. keys)
        end)
        h.settle()
        h.eq("", h.sh(dir, "git status --porcelain"))
        h.eq(nil, vim.uv.fs_stat(dir .. "/ita"))
      end
    end,
  },
  {
    "hunks and lines of type changes and symlinks are refused, their files go whole",
    function()
      local dir = h.repo(
        "seq 1 3 > tc && ln -s target link && git add -A && git commit -qm i"
          .. " && rm tc && ln -s base tc && ln -sfn other link"
      )
      local function index()
        return h.sh(dir, "git ls-files -s")
      end
      local before = index()
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M link$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^T tc$"), 0 })
      vim.cmd("normal >")
      -- Both sides of the type change are shown.
      wait_line("^  %-3$")
      wait_line("^  %+base$")
      local function refused(pattern, keys, msg)
        vim.api.nvim_win_set_cursor(0, { wait_line(pattern), 0 })
        local msgs, restore = h.capture_notify()
        local ok, err = pcall(h.confirming, 1, function()
          vim.cmd("normal " .. keys)
          h.wait(function()
            return #msgs > 0
          end, "refused")
        end)
        restore()
        assert(ok, err)
        h.eq({ "kiln: " .. msg }, msgs)
        h.settle()
      end
      local TC = "tc: hunks and lines of a type change cannot be %s; use its file line instead"
      local LINK = "link: hunks and lines of a symlink cannot be %s; use its file line instead"
      refused("^  %+base$", "s", TC:format("staged"))
      refused("^  %-1$", "Vx", TC:format("discarded"))
      refused("^  %+other$", "s", LINK:format("staged"))
      refused("^  %+other$", "x", LINK:format("discarded"))
      h.eq(before, index())
      h.eq("base", vim.uv.fs_readlink(dir .. "/tc"))
      h.eq("other", vim.uv.fs_readlink(dir .. "/link"))

      vim.api.nvim_win_set_cursor(0, { wait_line("^T tc$"), 0 })
      vim.cmd("normal s")
      wait_line("^Staged %(1%)")
      vim.api.nvim_win_set_cursor(0, { wait_line("^M link$"), 0 })
      vim.cmd("normal s")
      wait_line("^Staged %(2%)")
      h.settle()
      local staged = index()
      assert(staged:find("^120000 %x+ 0\ttc\n") or staged:find("\n120000 %x+ 0\ttc\n"), staged)
      vim.api.nvim_win_set_cursor(0, { wait_line("^T tc$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^M link$"), 0 })
      vim.cmd("normal >")
      refused("^  %+base$", "u", TC:format("unstaged"))
      refused("^  %+other$", "u", LINK:format("unstaged"))
      h.eq(staged, index())
      vim.api.nvim_win_set_cursor(0, { wait_line("^T tc$"), 0 })
      vim.cmd("normal u")
      h.wait(function()
        return index():find("100644 %x+ 0\ttc") ~= nil
      end, "type change unstaged")
    end,
  },
  {
    "refuses a stale index",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      local hunk = wait_line("^  @@ %-1,6")
      -- Change the index behind kiln's back.
      h.sh(dir, "git add n.txt")
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      vim.api.nvim_win_set_cursor(0, { hunk, 0 })
      vim.cmd("normal s")
      h.wait(function()
        return #msgs > 0
      end, "notification")
      vim.notify = orig
      -- git apply finds the index no longer matches the patch.
      assert(msgs[1]:find("patch failed", 1, true), msgs[1])
    end,
  },
  {
    "lists unpushed and unpulled commits",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1"
          .. " && git checkout -qb other && echo o >> f && git commit -qam o1"
          .. " && git update-ref refs/remotes/origin/main other && git checkout -q main"
          .. " && git branch -qD other && echo b > g && git add g && git commit -qm c2"
          .. " && git remote add origin /nonexistent && git branch -q -u origin/main"
      )
      open_status(dir)
      wait_line("^Unpulled from origin/main %(1%)")
      vim.api.nvim_win_set_cursor(0, { find("^Unpushed"), 0 })
      h.eq("Unpushed to origin/main (1)", vim.api.nvim_get_current_line())
      vim.cmd("normal j")
      assert(vim.api.nvim_get_current_line():find("^%x+ %(HEAD %-> main%) c2$"))
      -- Commit lines work as in the log view.
      vim.cmd("normal yc")
      h.eq(vim.trim(h.sh(dir, "git rev-parse HEAD")), vim.fn.getreg('"'))
      press("=")
      wait_line("^  A g$")
      vim.api.nvim_win_set_cursor(0, { find("^  A g$"), 0 })
      vim.cmd("normal >")
      wait_line("^    %+b$")
      press("=")
      h.wait(function()
        return find("^    %+b$") == nil
      end, "file collapsed")
      vim.api.nvim_win_set_cursor(0, { find("^Unpulled"), 0 })
      h.eq("Unpulled from origin/main (1)", vim.api.nvim_get_current_line())
      assert(find("%(origin/main%) o1$"))
      -- Without an upstream, commits on no remote are unpushed.
      h.sh(dir, "git branch -q --unset-upstream")
      vim.cmd("doautocmd FocusGained")
      wait_line("^Unpushed to %* %(1%)")
      h.eq(nil, find("^Unpulled"))
      -- During a rebase, whose detached HEAD has no upstream, as in fugitive.
      h.sh(dir, "(git rebase -q --exec false HEAD~1 >/dev/null 2>&1 || true)")
      vim.cmd("doautocmd FocusGained")
      wait_line("^In progress: rebase")
      h.eq(nil, find("^Unpushed"))
      h.sh(dir, "git rebase --abort")
      vim.cmd("doautocmd FocusGained")
      wait_line("^Unpushed to %* %(1%)")
      -- Without any remote there is nothing to compare with.
      h.sh(dir, "git remote remove origin")
      vim.cmd("doautocmd FocusGained")
      h.wait(function()
        return find("^Unpushed") == nil
      end, "no unpushed section")
    end,
  },
  {
    "Zu stashes the untracked files too, and stash.ask_message asks for a message",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm c && echo b >> a && echo u > u")
      require("kiln").setup({ stash = { ask_message = true } })
      local orig = vim.ui.input
      local answers = { "with untracked", nil }
      local asked = 0
      vim.ui.input = function(_, cb)
        asked = asked + 1
        cb(answers[asked])
      end
      local ok, err = pcall(function()
        open_status(dir)
        wait_line("^Untracked")
        vim.cmd("normal Zu")
        wait_line("^Stashes %(1%)")
        h.eq("", h.sh(dir, "git status --porcelain"))
        h.eq("On main: with untracked\n", h.sh(dir, "git stash list --format=%gs"))
        -- Cancelling the message stashes nothing.
        h.sh(dir, "echo c >> a")
        vim.cmd("doautocmd FocusGained")
        wait_line("^Unstaged")
        vim.cmd("normal Zz")
        h.eq(2, asked)
        h.eq(" M a\n", h.sh(dir, "git status --porcelain"))
      end)
      vim.ui.input = orig
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "stashes changes and applies, pops and drops entries",
    function()
      local dir = h.repo(SETUP .. " && echo s > s.txt && git add s.txt")
      open_status(dir)
      wait_line("^Staged")
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      -- Only the staged changes.
      vim.cmd("normal Zs")
      wait_line("^Stashes %(1%)")
      h.eq(" M n.txt\n", h.sh(dir, "git status --porcelain"))
      vim.api.nvim_win_set_cursor(0, { find("^Stashes") + 1, 0 })
      assert(vim.api.nvim_get_current_line():find("^stash@{0} WIP on main: "))
      vim.cmd("normal >")
      wait_line("^  A s%.txt$")
      -- Everything else, which becomes stash@{0}.
      vim.cmd("normal Zz")
      wait_line("^Stashes %(2%)")
      h.eq("", h.sh(dir, "git status --porcelain"))
      -- Pop the older entry from its line.
      vim.api.nvim_win_set_cursor(0, { find("^stash@{1} "), 0 })
      local popped = vim.trim(h.sh(dir, "git rev-parse stash@{1}"))
      vim.cmd("normal Zp")
      wait_line("^Stashes %(1%)")
      h.eq("A  s.txt\n", h.sh(dir, "git status --porcelain"))
      -- The way back to the entry, as for Zd.
      assert(
        vim.iter(msgs):any(function(m)
          return m:find("applied and dropped stash@{1} (" .. popped .. ")", 1, true) ~= nil
        end),
        table.concat(msgs, "\n")
      )
      -- Away from a stash line, the keys do nothing.
      vim.cmd("normal gg")
      for _, key in ipairs({ "Za", "Zp", "Zd" }) do
        vim.cmd("normal " .. key)
        assert(msgs[#msgs]:find("no stash entry under the cursor"), key)
      end
      h.eq("A  s.txt\n", h.sh(dir, "git status --porcelain"))
      vim.api.nvim_win_set_cursor(0, { find("^stash@{0} "), 0 })
      vim.cmd("normal Za")
      h.settle()
      h.eq(" M n.txt\nA  s.txt\n", h.sh(dir, "git status --porcelain"), "stash applied")
      -- Zd asks; declining keeps the entry.
      local asked = h.confirming(2, function()
        vim.cmd("normal Zd")
      end)
      h.eq({ "Drop stash@{0}?" }, asked)
      h.settle()
      h.eq("1\n", h.sh(dir, "git stash list | wc -l | tr -d ' '"))
      h.confirming(1, function()
        vim.cmd("normal Zd")
      end)
      -- The notification names the dropped entry's hash.
      h.wait(function()
        for _, m in ipairs(msgs) do
          if m:find("Dropped stash@{0} %(%x+%)") then
            return true
          end
        end
      end, "drop notified")
      vim.notify = orig
      h.wait(function()
        return find("^Stashes") == nil
      end, "stash section gone")
    end,
  },
  {
    "help lists the effective mappings",
    function()
      require("kiln").setup({ mappings = { status = { ["<cr>"] = false, ["X"] = function() end } } })
      local dir = h.repo(SETUP)
      open_status(dir)
      wait_line("^Unstaged")
      vim.cmd("normal g?")
      local text = table.concat(h.lines(), "\n")
      assert(text:find("X%s+<function>"), text)
      assert(not text:find("<CR>"), text)
      -- Grouped the way the keys are laid out, with what each key does.
      assert(text:find("\n Commit %(c%)\n"), text)
      assert(text:find("\n   cc%s+Commit\n"), text)
      -- The keys of the view first, Move in the order of what the keys do,
      -- and the keys that close, help or stop last.
      assert(text:find("^ This view\n.*\n   s%s+Stage the section, file, hunk or lines"), text)
      assert(text:find("\n Move\n   >%s+Expand\n   <%s+Collapse\n"), text)
      assert(text:find("\n General\n.*<C%-c>.*\n   g%?.*\n   gq%s+Close the view"), text)
      local views = text:match("\n Views\n(.-)\n\n") or ""
      assert(not views:find("g?", 1, true) and not views:find("gq", 1, true), views)
      vim.cmd("close")
      require("kiln").setup({})
    end,
  },
  {
    "an unmerged file that a side deleted says so, and how to take the deletion",
    function()
      local dir = h.repo(table.concat({
        "echo a > d && echo a > k && git add -A && git commit -qm base",
        "git switch -qc other && git rm -q d && echo o > k && git commit -qam other",
        "git switch -q main && echo m > d && git rm -q k && git commit -qam mine",
        "(git merge -q other >/dev/null 2>&1 || true)",
      }, " && "))
      open_status(dir)
      wait_line("^Unmerged %(2%)")
      -- d was deleted by them and is still in the worktree; k was deleted by us.
      vim.api.nvim_win_set_cursor(0, { wait_line("^U d %(deleted by them%)$"), 0 })
      vim.cmd("normal >")
      wait_line("^  s keeps the file; delete it, then s, to take the deletion$")
      assert(find("^U k %(deleted by us%)$"))
    end,
  },
  {
    "a conflict marker left alone is still shown as a conflict",
    function()
      local dir = h.repo(table.concat({
        "seq 1 5 > f && git add -A && git commit -qm base",
        "git switch -qc other && perl -pi -e 's/^3$/other/' f && git commit -qam other",
        "git switch -q main && perl -pi -e 's/^3$/mine/' f && git commit -qam mine",
        "(git merge -q other >/dev/null 2>&1 || true)",
        "perl -ni -e 'print unless /^(<<<<<<<|=======)/' f",
      }, " && "))
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^U f$"), 0 })
      vim.cmd("normal >")
      local lnum = wait_line("^  Conflict at line 5$")
      h.eq({ "  >>>>>>> other" }, vim.list_slice(h.lines(), lnum + 1, lnum + 1))
    end,
  },
  {
    "lists unmerged files, opens them and asks before resolving one with markers left",
    function()
      local dir = h.repo(table.concat({
        "seq 1 5 > f && echo a > g && git add -A && git commit -qm base",
        "git switch -qc other && perl -pi -e 's/^3$/other/' f && echo o > g && git commit -qam other",
        "git switch -q main && perl -pi -e 's/^3$/mine/' f && echo m > g && git commit -qam mine",
        "(git merge -q other >/dev/null 2>&1 || true)",
      }, " && "))
      open_status(dir)
      wait_line("^Unmerged %(2%)")
      assert(find("^In progress: merge"))
      local status_win = vim.api.nvim_get_current_win()

      -- <CR> opens the file.
      vim.api.nvim_win_set_cursor(0, { find("^U g$"), 0 })
      vim.cmd("normal \r")
      h.eq(vim.fs.joinpath(vim.uv.fs_realpath(dir), "g"), vim.api.nvim_buf_get_name(0))
      vim.cmd("close")
      vim.api.nvim_set_current_win(status_win)

      -- > lists the conflicts left in the file, and <CR> opens it at a line of one.
      vim.api.nvim_win_set_cursor(0, { find("^U f$"), 0 })
      vim.cmd("normal >")
      local lnum = wait_line("^  Conflict at line 3$")
      h.eq(
        { "  <<<<<<< HEAD", "  mine", "  =======", "  other", "  >>>>>>> other" },
        vim.list_slice(h.lines(), lnum + 1, lnum + 5)
      )
      vim.api.nvim_win_set_cursor(0, { lnum + 2, 0 })
      vim.cmd("normal \r")
      h.eq({ "f", 4 }, { vim.fn.expand("%:t"), vim.fn.line(".") })
      vim.cmd("close")
      vim.api.nvim_set_current_win(status_win)
      vim.cmd("normal <")

      local asked = {}
      local answer = 2
      local confirm = vim.fn.confirm
      vim.fn.confirm = function(msg)
        table.insert(asked, msg)
        return answer
      end
      -- The question is a choice, not a confirmation: confirm_discard leaves it.
      require("kiln").setup({ confirm_discard = false })
      local ok, err = pcall(function()
        -- Declining leaves the file unmerged.
        vim.api.nvim_win_set_cursor(0, { find("^U f$"), 0 })
        vim.cmd("normal s")
        h.wait(function()
          return #asked == 1
        end, "asked")
        h.settle()
        h.eq("f still has conflict markers. Mark resolved anyway?", asked[1])
        h.eq("UU f\nUU g\n", h.sh(dir, "git status --porcelain"))

        -- Accepting marks it resolved.
        answer = 1
        vim.api.nvim_win_set_cursor(0, { find("^U f$"), 0 })
        vim.cmd("normal s")
        h.settle()
        h.eq("M  f\nUU g\n", h.sh(dir, "git status --porcelain"), "f resolved")
        h.settle()

        -- Without markers it does not ask.
        h.sh(dir, "echo resolved > g")
        vim.api.nvim_win_set_cursor(0, { wait_line("^U g$"), 0 })
        vim.cmd("normal s")
        h.settle()
        h.eq("M  f\nM  g\n", h.sh(dir, "git status --porcelain"), "g resolved")
        h.eq(2, #asked)
      end)
      vim.fn.confirm = confirm
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "a selection that cannot be expressed is refused with a way out",
    function()
      local dir = h.repo("printf a > f && git add f && git commit -qm c && printf 'a\\nb' > f")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M f$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+b$"), 0 })
      local msgs = {}
      local notify = vim.notify
      vim.notify = function(msg)
        table.insert(msgs, msg)
      end
      local ok, err = pcall(function()
        vim.cmd("normal Vs")
        h.wait(function()
          return #msgs > 0
        end, "refused")
      end)
      vim.notify = notify
      assert(ok, err)
      h.eq({
        "kiln: f: cannot express this selection around a missing newline at end of file;"
          .. " stage the whole hunk instead",
      }, msgs)
      h.eq("", h.sh(dir, "git diff --cached"))
    end,
  },
  {
    "the Head line shows the HEAD commit and takes the commit keys",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm 'Initial commit'")
      open_status(dir)
      local hash = vim.trim(h.sh(dir, "git rev-parse HEAD"))
      wait_line("^Nothing to commit")
      h.eq("Head: main " .. hash:sub(1, 7) .. " Initial commit", h.lines()[1])
      h.eq("Nothing to commit, working tree clean", h.lines()[3])
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      vim.cmd('normal "ayc')
      h.eq(hash, vim.fn.getreg("a"))
      -- The clean line is no file: keys on it do nothing instead of failing.
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      vim.cmd("normal s")
      vim.cmd("normal x")
      vim.cmd("normal >")
      h.eq("Nothing to commit, working tree clean", h.lines()[3])
    end,
  },
  {
    "<CR> on a staged line opens the worktree file where unstaged changes moved the line",
    function()
      -- Line 15 is changed and staged; three lines are then added above it
      -- in the worktree only.
      local dir = h.repo(
        SETUP
          .. " && perl -pi -e 's/^15$/fifteen/' n.txt && git add n.txt"
          .. " && perl -pi -e 'print \"a\\nb\\nc\\n\" if $. == 1' n.txt"
      )
      open_status(dir)
      local staged = wait_line("^Staged")
      vim.api.nvim_win_set_cursor(0, { staged + 1, 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+fifteen"), 0 })
      vim.cmd("normal \r")
      h.wait(function()
        return vim.fn.expand("%:t") == "n.txt"
      end, "file opened")
      h.eq({ 18, "fifteen" }, { vim.fn.line("."), vim.fn.getline(".") })
    end,
  },
  {
    "only <CR> opens by default; open_* actions open in a window of their kind",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      -- Vim keeps its keys: CTRL-V starts a blockwise selection, CTRL-W splits.
      for _, lhs in ipairs({ "<C-v>", "<C-t>", "<C-x>", "<C-w>v", "<C-w>s" }) do
        h.eq({}, vim.fn.maparg(lhs, "n", false, true))
      end
      require("kiln").setup({
        mappings = {
          status = {
            ["<C-x>"] = "open_split",
            ["<C-v>"] = "open_vsplit",
            ["<C-t>"] = "open_tab",
            ["<C-f>"] = "open_float",
          },
        },
      })
      vim.cmd("bwipe")
      open_status(dir)
      local status_win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+fifteen"), 0 })
      press("<C-v>")
      h.eq(
        { "row", { { "leaf", vim.api.nvim_get_current_win() }, { "leaf", status_win } } },
        vim.fn.winlayout()
      )
      h.eq({ "n.txt", 15 }, { vim.fn.expand("%:t"), vim.fn.line(".") })
      vim.cmd("close")
      vim.api.nvim_set_current_win(status_win)
      press("<C-x>")
      h.eq("col", vim.fn.winlayout()[1])
      vim.cmd("close")
      vim.api.nvim_set_current_win(status_win)
      press("<C-t>")
      h.eq(2, #vim.api.nvim_list_tabpages())
      h.eq("n.txt", vim.fn.expand("%:t"))
      vim.cmd("tabclose")
      vim.api.nvim_set_current_win(status_win)
      press("<C-f>")
      h.eq(true, require("kiln.ui").is_float(vim.api.nvim_get_current_win()))
      h.eq("n.txt", vim.fn.expand("%:t"))
      vim.cmd("close")
      require("kiln").setup({})
    end,
  },
  {
    "the operation in progress shows where it stands",
    function()
      local base = table.concat({
        "seq 1 5 > f && git add -A && git commit -qm base",
        "git switch -qc other && perl -pi -e 's/^3$/other/' f && git commit -qam 'Change three'",
        "echo x > x && git add x && git commit -qm 'Add x'",
        "git switch -q main && perl -pi -e 's/^3$/mine/' f && git commit -qam mine",
      }, " && ")
      local cases = {
        {
          "git merge -q other",
          "^In progress: merge: Merge branch 'other'  %(rr continue, ra abort%)$",
        },
        { "git rebase -q main other", "^In progress: rebase 1/2, at %x+ Change three  %(" },
        {
          "git format-patch -1 other~1 --stdout > .git/p && git am -q .git/p",
          "^In progress: am 1/1  %(rr continue, rs skip, ra abort%)$",
        },
        { "git cherry-pick other~1", "^In progress: cherry%-pick of %x+ Change three  %(" },
      }
      for _, c in ipairs(cases) do
        local dir = h.repo(base .. " && (" .. c[1] .. " >/dev/null 2>&1 || true)")
        open_status(dir)
        wait_line(c[2])
      end
      -- The commit keys act on the commit being applied.
      vim.api.nvim_win_set_cursor(0, { find("^In progress"), 0 })
      vim.cmd('normal "ayc')
      h.eq(vim.trim(h.sh(vim.fn.getcwd(), "git rev-parse other~1")), vim.fn.getreg("a"))
    end,
  },
  {
    "the hints name the keys the user mapped, or the command where there is none",
    function()
      require("kiln").setup({ mappings = { common = { rr = false, ra = false, gA = "abort" } } })
      local dir = h.repo(table.concat({
        "echo a > f && git add f && git commit -qm base",
        "git switch -qc other && echo b > f && git commit -qam b",
        "git switch -q main && echo c > f && git commit -qam c",
        "(git merge -q other >/dev/null 2>&1 || true)",
      }, " && "))
      open_status(dir)
      wait_line("^In progress: merge: .*  %(:Kiln git merge %-%-continue, gA abort%)$")
      vim.api.nvim_win_set_cursor(0, { find("^In progress"), 0 })
      press("gA")
      wait_line("^Head: main")
      h.settle()
      h.eq(0, vim.fn.filereadable(dir .. "/.git/MERGE_HEAD"), "merge aborted")
      require("kiln").setup({})
    end,
  },
  {
    "commit sections fold down to their heading",
    function()
      local dir = h.fixture()
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^Stashes %(1%)$"), 0 })
      press("=")
      h.eq(nil, find("^stash@{0}"))
      h.eq("Stashes (1)", vim.api.nvim_get_current_line())
      press("=")
      wait_line("^stash@{0}")
      vim.api.nvim_win_set_cursor(0, { find("^Unpushed to"), 0 })
      vim.cmd("normal <")
      h.eq(nil, find("^bd3c26d"))
      -- Folding survives a refresh.
      vim.cmd("doautocmd FocusGained")
      h.settle()
      h.eq(nil, find("^bd3c26d"))
      vim.cmd("normal >")
      wait_line("^bd3c26d")
    end,
  },
  {
    "a section lists at most status.max_files files and still acts on all of them",
    function()
      require("kiln").setup({ status = { max_files = 3 } })
      local ok, err = pcall(function()
        local dir = h.repo("git commit -q --allow-empty -m c && touch a b c d e")
        open_status(dir)
        local heading = wait_line("^Untracked %(5%)$")
        h.eq(
          { "? a", "? b", "? c", "(2 more)" },
          vim.list_slice(h.lines(), heading + 1, heading + 4)
        )
        vim.api.nvim_win_set_cursor(0, { heading, 0 })
        vim.cmd("normal s")
        h.settle()
        h.eq("a\nb\nc\nd\ne\n", h.sh(dir, "git diff --cached --name-only"), "all staged")
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "untracked files show their content and directories list their files flat",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c && printf 'one\\ntwo' > top.txt"
          .. " && mkdir -p d/sub && echo b > d/b.txt && echo a > d/sub/a.txt && : > d/empty"
      )
      open_status(dir)
      local function at(text)
        vim.api.nvim_win_set_cursor(0, { wait_line("^" .. vim.pesc(text) .. "$"), 0 })
      end
      at("? top.txt")
      vim.cmd("normal >")
      local l = wait_line("^  @@ %-0,0 %+1,2 @@$")
      h.eq(
        { "  +one", "  +two", "  \\ No newline at end of file" },
        vim.list_slice(h.lines(), l + 1, l + 3)
      )
      at("? d/")
      vim.cmd("normal >")
      local d = wait_line("^  %? d/b.txt$")
      h.eq({ "  ? d/b.txt", "  ? d/empty", "  ? d/sub/a.txt" }, vim.list_slice(h.lines(), d, d + 2))
      at("  ? d/empty")
      vim.cmd("normal >")
      wait_line("^    %(empty file%)$")
      -- s on a line of the content stages the whole file.
      at("  ? d/sub/a.txt")
      vim.cmd("normal >")
      at("    +a")
      vim.cmd("normal s")
      h.settle()
      h.eq("d/sub/a.txt\n", h.sh(dir, "git diff --cached --name-only"), "file staged")
      h.settle()
      -- x deletes one file of the directory.
      at("? d/b.txt")
      h.confirming(1, function()
        vim.cmd("normal x")
      end)
      h.settle()
      h.eq(0, vim.fn.filereadable(dir .. "/d/b.txt"), "file deleted")
      h.eq(1, vim.fn.filereadable(dir .. "/d/empty"))
    end,
  },
  {
    "an untracked file over 1 MiB shows its size instead of its content, without reading it",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c"
          .. " && head -c 1100000 /dev/zero | tr '\\0' 'a' > big.txt"
          .. " && printf 'text\\n' > late.bin && head -c 9000 /dev/zero | tr '\\0' 'b' >> late.bin"
          .. " && printf '\\0' >> late.bin"
      )
      open_status(dir)
      local open = io.open
      local read = {}
      io.open = function(path, ...)
        table.insert(read, path)
        return open(path, ...)
      end
      local ok, err = pcall(function()
        vim.api.nvim_win_set_cursor(0, { wait_line("^%? big%.txt$"), 0 })
        vim.cmd("normal >")
        wait_line("^  %(1%.0 MiB, too large to show%)$")
      end)
      io.open = open
      assert(ok, err)
      for _, p in ipairs(read) do
        assert(not p:find("big%.txt$"), "read " .. p)
      end
      -- Text before the first 8000 bytes decides, as git does.
      vim.api.nvim_win_set_cursor(0, { wait_line("^%? late%.bin$"), 0 })
      vim.cmd("normal >")
      wait_line("^  @@ %-0,0 %+1,2 @@$")
    end,
  },
  {
    "with confirm_discard off, Zd drops without asking",
    function()
      local dir = h.repo(SETUP .. " && git stash -q")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} "), 0 })
      require("kiln").setup({ confirm_discard = false })
      local ok, err = pcall(function()
        local asked = h.confirming(2, function()
          vim.cmd("normal Zd")
        end)
        h.eq({}, asked)
        h.settle()
        h.eq("", h.sh(dir, "git stash list"), "entry dropped")
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "a visual selection applies, pops or drops several stash entries, oldest first",
    function()
      local dir = h.repo(
        SETUP
          .. " && echo a > a.txt && echo b > b.txt && git add . && git commit -qm files"
          .. " && echo 1 >> a.txt && git stash -q -m one"
          .. " && echo 2 >> b.txt && git stash -q -m two"
          .. " && echo 3 >> n.txt && git stash -q -m three"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} On main: three$"), 0 })
      vim.cmd("normal VjZp")
      h.settle()
      h.eq("On main: one\n", h.sh(dir, "git stash list --format=%gs"), "two entries popped")
      h.eq(" M b.txt\n M n.txt\n", h.sh(dir, "git status --porcelain"))
      h.settle()
      vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} On main: one$"), 0 })
      local asked = h.confirming(1, function()
        vim.cmd("normal VZd")
      end)
      h.eq({ "Drop stash@{0}?" }, asked)
      h.settle()
      h.eq("", h.sh(dir, "git stash list"), "entry dropped")
    end,
  },
  {
    "apply takes single files of a stash entry, pop and drop refuse them",
    function()
      local dir = h.repo(
        SETUP
          .. " && echo a > a.txt && echo b > b.txt && git add . && git commit -qm files"
          .. " && echo 1 >> a.txt && echo 2 >> b.txt && git stash -q -m both"
      )
      open_status(dir)
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      local ok, err = pcall(function()
        vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} On main: both$"), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line("^  M a%.txt$"), 0 })
        vim.cmd("normal Za")
        h.settle()
        h.eq(" M a.txt\n", h.sh(dir, "git status --porcelain"), "one file applied")
        h.settle()
        h.eq("On main: both\n", h.sh(dir, "git stash list --format=%s"))
        -- Pop and drop work on whole entries only.
        h.settle()
        for i = #msgs, 1, -1 do
          msgs[i] = nil
        end
        vim.api.nvim_win_set_cursor(0, { wait_line("^  M b%.txt$"), 0 })
        vim.cmd("normal Zp")
        vim.cmd("normal Zd")
        h.eq({
          "kiln: Zp works on whole stash entries; Za also takes files, hunks and lines",
          "kiln: Zd works on whole stash entries; Za also takes files, hunks and lines",
        }, msgs)
        -- A file that does not apply cleanly is left as it is.
        vim.fn.writefile({ "changed" }, dir .. "/b.txt")
        vim.cmd("normal Za")
        h.wait(function()
          return #msgs == 3
        end, "refusal")
        assert(
          msgs[3]:find("b.txt of stash@{0} does not apply cleanly, nothing was changed", 1, true),
          msgs[3]
        )
        h.eq({ "changed" }, vim.fn.readfile(dir .. "/b.txt"))
        h.eq("On main: both\n", h.sh(dir, "git stash list --format=%s"))
      end)
      vim.notify = orig
      assert(ok, err)
    end,
  },
  {
    "a visual selection inside untracked content stages nothing",
    function()
      local dir = h.repo(SETUP .. " && printf 'one\\ntwo\\n' > u.txt && echo v > v.txt")
      open_status(dir)
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      local ok, err = pcall(function()
        vim.api.nvim_win_set_cursor(0, { wait_line("^%? u%.txt$"), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line("^  %+one$"), 0 })
        vim.cmd("normal Vjs")
        vim.cmd("normal Vjx")
        h.eq({
          "kiln: untracked files are only staged as a whole; select their file lines instead",
          "kiln: untracked files are only deleted as a whole; select their file lines instead",
        }, msgs)
        h.eq("", h.sh(dir, "git diff --cached --name-only"))
        h.eq(1, vim.fn.filereadable(dir .. "/u.txt"))
        -- Selecting the file lines stages the files.
        vim.api.nvim_win_set_cursor(0, { wait_line("^%? u%.txt$"), 0 })
        vim.cmd("normal <")
        wait_line("^%? v%.txt$")
        h.eq("? v.txt", h.lines()[vim.fn.line(".") + 1])
        vim.cmd("normal Vjs")
        h.settle()
        h.eq("u.txt\nv.txt\n", h.sh(dir, "git diff --cached --name-only"), "both staged")
      end)
      vim.notify = orig
      assert(ok, err)
    end,
  },
  {
    "apply takes hunks and lines of a stash entry",
    function()
      local dir = h.repo(
        SETUP .. " && perl -pi -e 's/^2$/two/; s/^19$/nineteen/' n.txt && git stash -q -m hunks"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^stash@{0} On main: hunks$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  M n%.txt$"), 0 })
      vim.cmd("normal >")
      -- SETUP changed lines 3 and 15 as well: the hunks are 2-3 and 15-19.
      -- Normal mode on a line of the first hunk applies that hunk.
      vim.api.nvim_win_set_cursor(0, { wait_line("^    %+two$"), 0 })
      vim.cmd("normal Za")
      h.settle()
      h.eq(
        "-2\n-3\n+two\n+three\n",
        h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"),
        "first hunk applied"
      )
      h.settle()
      h.sh(dir, "git checkout -q n.txt")
      h.settle()
      -- A visual selection applies the selected lines only.
      vim.api.nvim_win_set_cursor(0, { wait_line("^    %+nineteen$"), 0 })
      vim.cmd("normal VZa")
      h.settle()
      h.eq(
        "+nineteen\n",
        h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"),
        "added line applied"
      )
      h.eq("On main: hunks\n", h.sh(dir, "git stash list --format=%s"))
    end,
  },
  {
    "every line of a deleted file, or of a new file to unstage, takes the whole file",
    function()
      local setup = "printf '1\\n2\\n3\\n' > d && echo k > k && git add . && git commit -qm i"
      local function status(dir)
        return h.sh(dir, "git status --porcelain")
      end
      ---Open the status, expand `file` and press `keys` on the line `at`.
      local function press_on(dir, file, at, keys)
        open_status(dir)
        vim.api.nvim_win_set_cursor(0, { wait_line(file), 0 })
        vim.cmd("normal >")
        vim.api.nvim_win_set_cursor(0, { wait_line(at), 0 })
        local msgs, restore = h.capture_notify()
        local before = status(dir)
        local ok, err = pcall(h.confirming, 1, function()
          vim.cmd("normal " .. keys)
          h.wait(function()
            return status(dir) ~= before or #msgs > 0
          end)
        end)
        restore()
        assert(ok, err)
        h.settle()
        return msgs
      end
      -- s on the hunk of a file deleted in the worktree stages the deletion,
      -- not an empty file; a line stages that line only.
      local dir = h.repo(setup .. " && rm d")
      press_on(dir, "^D d$", "^  @@", "s")
      h.eq("D  d\n", status(dir))
      dir = h.repo(setup .. " && rm d")
      press_on(dir, "^D d$", "^  %-2$", "Vs")
      h.eq("MD d\n", status(dir))
      -- x on it brings the file back; lines of it cannot be put back alone.
      dir = h.repo(setup .. " && rm d")
      press_on(dir, "^D d$", "^  @@", "x")
      h.eq("", status(dir))
      dir = h.repo(setup .. " && rm d")
      local msgs = press_on(dir, "^D d$", "^  %-2$", "Vx")
      assert(msgs[1]:find("a deleted file is discarded only as a whole", 1, true), msgs[1])
      h.eq(" D d\n", status(dir))
      -- u on the hunk of a staged deletion unstages it.
      dir = h.repo(setup .. " && git rm -q d")
      press_on(dir, "^D d$", "^  @@", "u")
      h.eq(" D d\n", status(dir))
      -- u on every line of a staged new file leaves it untracked.
      dir = h.repo(setup .. " && printf 'a\\nb\\n' > n && git add n")
      press_on(dir, "^A n$", "^  %+a$", "Vju")
      h.eq("?? n\n", status(dir))
    end,
  },
  {
    "lines and hunks of a file with CRLF line endings keep their CR",
    function()
      local setup = [[printf 'a\r\nb\r\nc\r\nd\r\n' > w && git add w && git commit -qm i
printf 'a\r\nB\r\nc\r\nD\r\n' > w]]
      -- The output of h.sh is read as text, which drops CRs: compare bytes.
      local function bytes(dir, cmd)
        return h.sh(dir, cmd .. " | od -An -c | tr -s ' \n' ' '")
      end
      -- Lines, shown without their CR, are staged with it.
      local dir = h.repo(setup)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M w$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %-b$"), 0 })
      local msgs, restore = h.capture_notify()
      vim.cmd("normal Vjs")
      local ok = pcall(h.wait, function()
        return h.sh(dir, "git diff --cached --name-only") == "w\n"
      end)
      restore()
      assert(ok, table.concat(msgs, "\n"))
      h.eq(" a \\r \\n B \\r \\n c \\r \\n d \\r \\n ", bytes(dir, "git cat-file blob :w"))
      -- Discarding lines puts them back with their CR.
      h.wait(function()
        return find("^  %-b$") == nil
      end, "view redrawn")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %-d$"), 0 })
      msgs, restore = h.capture_notify()
      ok = pcall(h.confirming, 1, function()
        vim.cmd("normal Vjx")
        h.settle()
        h.eq("", h.sh(dir, "git diff --name-only"))
      end)
      restore()
      assert(ok, table.concat(msgs, "\n"))
      h.eq(" a \\r \\n B \\r \\n c \\r \\n d \\r \\n ", bytes(dir, "cat w"))
      -- A hunk without context lines, into an empty file.
      dir = h.repo(": > e && git add e && git commit -qm i && printf 'p\\r\\nq\\r\\n' > e")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M e$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  @@"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("e\n", h.sh(dir, "git diff --cached --name-only"))
      h.eq(" p \\r \\n q \\r \\n ", bytes(dir, "git cat-file blob :e"))
      h.eq("", h.sh(dir, "git diff --name-only"))
    end,
  },
  {
    "when git status fails, its message is shown as it is",
    function()
      local dir = h.repo(SETUP .. " && echo broken > .git/index")
      local msgs, restore = h.capture_notify()
      local msg
      local ok, err = pcall(function()
        open_status(dir)
        h.wait(function()
          msg = vim.iter(msgs):find(function(m)
            return m:find("index file", 1, true) ~= nil
          end)
          return msg ~= nil
        end, "notification")
      end)
      restore()
      assert(ok, err)
      h.eq("kiln: fatal: .git/index: index file smaller than expected", msg)
    end,
  },
  {
    "x on every line of a staged new file is refused and keeps its unstaged lines",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm i"
          .. " && printf 'one\ntwo\n' > new.txt && git add new.txt && echo three >> new.txt"
      )
      open_status(dir)
      local file
      h.wait(function()
        for i, l in ipairs(h.lines()) do
          if l == "A new.txt" and i > (find("^Staged") or math.huge) then
            file = i
          end
        end
        return file ~= nil
      end, "staged new.txt")
      vim.api.nvim_win_set_cursor(0, { file, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return h.lines()[file + 1] and h.lines()[file + 1]:find("^  @@") ~= nil
      end, "hunk")
      vim.api.nvim_win_set_cursor(0, { file + 1, 0 })
      local msgs, restore = h.capture_notify()
      local asked = h.confirming(1, function()
        vim.cmd("normal x")
      end)
      restore()
      h.eq({}, asked)
      h.eq({ "kiln: new.txt: discarding hunks or lines only works on unstaged changes" }, msgs)
      h.settle()
      h.eq("one\ntwo\nthree\n", h.sh(dir, "cat new.txt"))
      h.eq("AM new.txt\n", h.sh(dir, "git status --porcelain -- new.txt"))
    end,
  },
  {
    "x on the unstaged side of a file renamed in the index discards its changes",
    function()
      local dir = h.repo(
        "seq 1 3 > a.txt && git add a.txt && git commit -qm i && git mv a.txt b.txt"
          .. " && echo extra >> b.txt"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M b.txt"), 0 })
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        h.confirming(1, function()
          vim.cmd("normal x")
        end)
        h.settle()
        h.eq("R  a.txt -> b.txt\n", h.sh(dir, "git status --porcelain"), "changes discarded")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
    end,
  },
  {
    "x on a file added with git add -N that git sees as a rename deletes it",
    function()
      local dir = h.repo(
        "seq 1 9 > a.txt && git add a.txt && git commit -qm i && mv a.txt b.txt"
          .. " && echo extra >> b.txt && git add -N b.txt"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^R b.txt"), 0 })
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        h.confirming(1, function()
          vim.cmd("normal x")
        end)
        h.settle()
        h.eq("", h.sh(dir, "git status --porcelain"), "rename discarded")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(nil, vim.uv.fs_stat(dir .. "/b.txt"))
    end,
  },
  {
    "u before the first commit unstages a file changed after staging",
    function()
      local dir = h.repo("echo a > f && git add f && echo b >> f")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^A f"), 0 })
      vim.cmd("normal u")
      h.settle()
      h.eq("?? f\n", h.sh(dir, "git status --porcelain"), "unstaged")
      h.eq("a\nb\n", h.sh(dir, "cat f"))
    end,
  },
  {
    "lines of a file named like an index stage are staged",
    function()
      local dir = h.repo("seq 1 3 > 0:x && git add 0:x && git commit -qm i && seq 1 4 > 0:x")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M 0:x"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^  %+4$"), 0 })
      local msgs, restore = h.capture_notify()
      local ok = pcall(function()
        vim.cmd("normal Vs")
        h.settle()
        h.eq("0:x\n", h.sh(dir, "git diff --cached --name-only"))
      end)
      restore()
      assert(ok, table.concat(msgs, "\n"))
    end,
  },
  {
    "selecting only context lines is refused without asking",
    function()
      local dir = h.repo(SETUP)
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^M n.txt"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("^   4$"), 0 })
      local msgs, restore = h.capture_notify()
      local asked = h.confirming(1, function()
        vim.cmd("normal Vx")
      end)
      restore()
      h.eq({}, asked)
      h.eq({ "kiln: n.txt: only context lines are selected; select added or removed lines" }, msgs)
    end,
  },
  {
    "= on a section of more than max_files files collapses it",
    function()
      require("kiln").setup({ status = { max_files = 2 } })
      local dir = h.repo(
        "for f in a b c; do echo 1 > $f; done && git add . && git commit -qm i"
          .. " && for f in a b c; do echo 2 > $f; done"
      )
      open_status(dir)
      local heading = wait_line("^Unstaged")
      vim.api.nvim_win_set_cursor(0, { heading, 0 })
      press("=")
      wait_line("^  @@")
      vim.api.nvim_win_set_cursor(0, { find("^Unstaged"), 0 })
      press("=")
      h.wait(function()
        return hunks() == 0
      end, "collapsed")
      require("kiln").setup()
    end,
  },
  {
    "x on a staged file before the first commit is refused without asking",
    function()
      local dir = h.repo("echo a > f && git add f")
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^A f$"), 0 })
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      local asked = h.confirming(1, function()
        vim.cmd("normal x")
      end)
      vim.notify = orig
      h.eq(0, #asked)
      assert(msgs[1] and msgs[1]:find("before the first commit", 1, true), vim.inspect(msgs))
      h.eq("a\n", h.sh(dir, "cat f"))
    end,
  },
  {
    "the cursor takes the next file after one under an expanded directory leaves",
    function()
      local dir = h.repo(
        "echo 0 > base && git add base && git commit -qm base"
          .. " && mkdir d && echo a > d/a && echo b > d/b && echo c > d/c && echo z > z"
      )
      open_status(dir)
      vim.api.nvim_win_set_cursor(0, { wait_line("^%? d/$"), 0 })
      vim.cmd("normal >")
      vim.api.nvim_win_set_cursor(0, { wait_line("d/b$"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("d/b\n", h.sh(dir, "git diff --cached --name-only"))
      h.wait(function()
        return find("d/c$") ~= nil and not find("^%? d/$")
      end, "d/b staged in the view")
      assert(vim.api.nvim_get_current_line():find("d/c$"), vim.api.nvim_get_current_line())
    end,
  },
  {
    ". starts :Kiln git with the files, else the commits, under the cursor",
    function()
      local dir = h.repo(
        "echo a > f && echo a > 'a b' && git add . && git commit -qm c1"
          .. " && echo b > f && echo b > 'a b'"
      )
      open_status(dir)
      wait_line("^M f$")
      local typed
      local orig = vim.api.nvim_feedkeys
      vim.api.nvim_feedkeys = function(keys)
        typed = keys
      end
      local move = vim.keycode("<Home>" .. ("<Right>"):rep(9))
      vim.api.nvim_win_set_cursor(0, { find("^M f$"), 0 })
      vim.cmd("normal .")
      h.eq(":\21Kiln git  f" .. move, typed)
      -- Several files, a name that needs quoting among them.
      vim.api.nvim_win_set_cursor(0, { find("^M a b$"), 0 })
      vim.cmd("normal Vj.")
      h.eq(":\21Kiln git  'a b' f" .. move, typed)
      -- A blank line has nothing to add: the cursor waits at the end.
      vim.api.nvim_win_set_cursor(0, { find("^$"), 0 })
      vim.cmd("normal .")
      h.eq(":\21Kiln git ", typed)
      vim.api.nvim_feedkeys = orig
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return vim.fn.match(h.lines(), " c1$") >= 0
      end, "log")
      vim.api.nvim_feedkeys = function(keys)
        typed = keys
      end
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " c1$") + 1, 0 })
      vim.cmd("normal .")
      vim.api.nvim_feedkeys = orig
      local short = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      h.eq(":\21Kiln git  " .. short .. move, typed)
    end,
  },
  {
    ":Kiln from a file puts the cursor on that file, and leaves it when it is there",
    function()
      local dir = h.repo([[
mkdir d && for f in a b clean staged; do printf '1\n2\n' > d/$f; done && git add d
git commit -qm c && for f in a b staged; do echo 3 >> d/$f; done && git add d/b d/staged
echo 4 >> d/b && mkdir -p new/deep && echo n > new/deep/file]])
      vim.cmd.cd(dir)
      vim.cmd("silent! only")
      vim.cmd("enew")
      local function kiln(file)
        if file then
          vim.cmd.edit(file)
        end
        vim.cmd("Kiln kind=replace")
        h.settle()
        local n =
          require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).nodes[vim.fn.line(".")]
        return vim.api.nvim_get_current_line(), n and n.section
      end
      h.eq({ "M d/a", "unstaged" }, { kiln("d/a") })
      -- Staged and changed again: where there is something left to stage.
      h.eq({ "M d/b", "unstaged" }, { kiln("d/b") })
      h.eq({ "M d/staged", "staged" }, { kiln("d/staged") })
      -- In an untracked directory, that directory, and once it is open the file.
      h.eq({ "? new/", "untracked" }, { kiln("new/deep/file") })
      press("=")
      h.settle()
      h.eq({ "  ? new/deep/file", "untracked" }, { kiln("new/deep/file") })
      -- A file without changes, or no file at all, leaves the cursor alone.
      h.eq({ "  ? new/deep/file", "untracked" }, { kiln("d/clean") })
      vim.cmd("enew")
      h.eq({ "  ? new/deep/file", "untracked" }, { kiln() })
      -- Opened from a line of its diff, the file goes back to that line.
      kiln("d/a")
      press("=")
      h.settle()
      vim.api.nvim_win_set_cursor(0, { find("^  %+3$"), 0 })
      press("<CR>")
      h.settle()
      h.eq("a", vim.fn.expand("%:t"))
      vim.cmd("only")
      h.eq({ "  +3", "unstaged" }, { kiln() })
      -- The keys that switch views do not move it.
      press("gl")
      h.settle()
      press("gs")
      h.settle()
      h.eq("  +3", vim.api.nvim_get_current_line())
    end,
  },
}
