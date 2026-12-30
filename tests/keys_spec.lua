-- Keys shared by every view: section jumps, copying paths, and dv, with
-- :Kiln diffsplit, which opens the same diff from a file.
local h = require("helpers")

local function at(pat)
  local l
  h.wait(function()
    l = vim.fn.match(h.lines(), pat) + 1
    return l > 0
  end, pat)
  vim.api.nvim_win_set_cursor(0, { l, 0 })
  return l
end

local function open(dir, opts)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open(vim.tbl_extend("force", { kind = "replace" }, opts))
end

---The two windows of the current tab with diff mode on, left first.
local function diff_wins()
  local wins = vim.tbl_filter(function(w)
    return vim.wo[w].diff
  end, vim.api.nvim_tabpage_list_wins(0))
  table.sort(wins, function(a, b)
    return vim.api.nvim_win_get_position(a)[2] < vim.api.nvim_win_get_position(b)[2]
  end)
  return wins
end

local function wait_diff_tab()
  h.wait(function()
    return #diff_wins() == 2
  end, "diff tab")
  local wins = diff_wins()
  return vim.api.nvim_win_get_buf(wins[1]), vim.api.nvim_win_get_buf(wins[2])
end

local function close_tab()
  vim.cmd("tabclose")
end

-- A merge that stops on conflicts: f is changed by both sides, and d is
-- deleted by them.
local CONFLICT = [[
printf '1\n2\n3\n' > f && echo d > d && git add . && git commit -qm base
git switch -qc other && printf '1\ntheirs\n3\n' > f && git rm -q d && git commit -qam other
git switch -q main && printf '1\nours\n3\n' > f && echo d2 > d && git commit -qam ours
git merge -q other >/dev/null 2>&1 || true
]]

---The buffers of the three windows of the conflict in the current tab, left
---first: ours, the worktree and theirs.
local function wait_conflict_tab()
  h.wait(function()
    return #diff_wins() == 3
  end, "conflict tab")
  return vim.tbl_map(vim.api.nvim_win_get_buf, diff_wins())
end

return {
  {
    "]] and [[ jump between the sections of the branch and diff views",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git update-ref refs/remotes/origin/main HEAD && echo a > a && git add a"
          .. " && git commit -qm c2"
      )
      open(dir, { view = "branch" })
      at("^Head:")
      vim.cmd("normal ]]")
      h.eq("Local (1)", vim.fn.getline("."))
      vim.cmd("normal ]]")
      h.eq("Remote origin (1)", vim.fn.getline("."))
      vim.cmd("normal [[")
      h.eq("Local (1)", vim.fn.getline("."))
      open(dir, { view = "diff", range = "HEAD~..HEAD" })
      at("^Diff:")
      vim.cmd("normal ]]")
      h.eq("Commits (1)", vim.fn.getline("."))
      vim.cmd("normal ]]")
      h.eq("Files (1)", vim.fn.getline("."))
    end,
  },
  {
    "yp copies the path of the file under the cursor",
    function()
      local dir =
        h.repo("mkdir d && echo a > d/a && git add d && git commit -qm c && echo b >> d/a")
      open(dir, { view = "status" })
      at("^M d/a$")
      vim.cmd('normal "ayp')
      h.eq("d/a", vim.fn.getreg("a"))
    end,
  },
  {
    "dv shows index and worktree of an unstaged file, the worktree side editable",
    function()
      local dir = h.repo("printf '1\\n2\\n' > f && git add f && git commit -qm c && echo 3 >> f")
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      local left, right = wait_diff_tab()
      h.eq({ "1", "2" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq(("kiln://show/%s//index:f"):format(dir), vim.api.nvim_buf_get_name(left))
      h.eq(vim.fs.joinpath(dir, "f"), vim.api.nvim_buf_get_name(right))
      h.eq(true, vim.bo[right].modifiable)
      h.eq(right, vim.api.nvim_get_current_buf())
      close_tab()
      -- On a line of the diff, the right side opens at that line.
      vim.cmd("normal >")
      at("^  +3$")
      vim.cmd("normal dv")
      wait_diff_tab()
      h.eq(3, vim.fn.line("."))
      close_tab()
    end,
  },
  {
    "closing the tab page of dv goes back to the one it was opened from",
    function()
      local dir = h.repo("echo 1 > f && git add f && git commit -qm c && echo 2 >> f")
      vim.cmd("silent! tabonly")
      vim.cmd("tabnew")
      vim.cmd("tabnew")
      vim.cmd("tabfirst")
      open(dir, { view = "status" })
      local first = vim.api.nvim_get_current_tabpage()
      for _, close in ipairs({ "quit | quit", "tabclose" }) do
        at("^M f$")
        vim.cmd("normal dv")
        wait_diff_tab()
        vim.cmd(close)
        h.eq(first, vim.api.nvim_get_current_tabpage(), close)
        h.eq(3, #vim.api.nvim_list_tabpages(), close)
      end
      -- Closed from another tab page, that one stays.
      at("^M f$")
      vim.cmd("normal dv")
      wait_diff_tab()
      vim.cmd("tablast")
      local last = vim.api.nvim_get_current_tabpage()
      vim.cmd("tabclose 2")
      h.eq(last, vim.api.nvim_get_current_tabpage())
      h.eq(3, #vim.api.nvim_list_tabpages())
      vim.cmd("silent! tabonly")
    end,
  },
  {
    "dv on a file whose name another open side contains opens a side of its own",
    function()
      local dir = h.repo(
        "echo c > a.c && echo cpp > a.cpp && git add . && git commit -qm c"
          .. " && echo c2 >> a.c && echo cpp2 >> a.cpp"
      )
      open(dir, { view = "status", kind = "tab" })
      local view = vim.api.nvim_get_current_tabpage()
      at("^M a.cpp$")
      vim.cmd("normal dv")
      local cpp = wait_diff_tab()
      vim.api.nvim_set_current_tabpage(view)
      at("^M a.c$")
      vim.cmd("normal dv")
      h.wait(function()
        return vim.api.nvim_get_current_tabpage() ~= view
          and #diff_wins() == 2
          and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(diff_wins()[1]))
            == ("kiln://show/%s//index:a.c"):format(dir)
      end, "diff tab of a.c")
      h.eq(
        { "c" },
        vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(diff_wins()[1]), 0, -1, false)
      )
      h.eq(("kiln://show/%s//index:a.cpp"):format(dir), vim.api.nvim_buf_get_name(cpp))
      h.eq({ "cpp" }, vim.api.nvim_buf_get_lines(cpp, 0, -1, false))
      close_tab()
      close_tab()
    end,
  },
  {
    "dv shows the parent and the commit for a file of a commit, empty for a new file",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && echo 2 > f && echo n > n && git add f n"
          .. " && git commit -qm c2"
      )
      open(dir, { view = "log" })
      at(" c2$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal dv")
      local left, right = wait_diff_tab()
      h.eq({ "1" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq({ "2" }, vim.api.nvim_buf_get_lines(right, 0, -1, false))
      h.eq(false, vim.bo[right].modifiable)
      close_tab()
      at("^  A n$")
      vim.cmd("normal dv")
      left, right = wait_diff_tab()
      h.eq({ "" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq({ "n" }, vim.api.nvim_buf_get_lines(right, 0, -1, false))
      close_tab()
    end,
  },
  {
    "dv in the diff view compares the merge base with the worktree when the right side is HEAD",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm base && git branch old"
          .. " && echo 2 > f && git commit -qam c2 && echo 3 > f"
      )
      open(dir, { view = "diff", range = "old...HEAD" })
      at("^M f ")
      vim.cmd("normal dv")
      local left, right = wait_diff_tab()
      h.eq({ "1" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq(vim.fs.joinpath(dir, "f"), vim.api.nvim_buf_get_name(right))
      h.eq({ "3" }, vim.api.nvim_buf_get_lines(right, 0, -1, false))
      close_tab()
    end,
  },
  {
    "dv on a line of the diff view opens the worktree where that line of HEAD went",
    function()
      local dir = h.repo(
        "seq 1 5 > f && git add f && git commit -qm base && git branch old"
          .. " && perl -pi -e 's/^4$/four/' f && git commit -qam c2"
          .. " && perl -pi -e 'print \"0\\n\" if $. == 1' f"
      )
      open(dir, { view = "diff", range = "old...HEAD" })
      at("^M f ")
      vim.cmd("normal >")
      at("^  +four$")
      vim.cmd("normal dv")
      wait_diff_tab()
      h.eq("four", vim.fn.getline("."))
      h.eq(5, vim.fn.line("."))
      close_tab()
    end,
  },
  {
    "writing the index side of dv stages it, and dv shows what git has now",
    function()
      local dir = h.repo(
        "printf '1\\n2\\n' > f && printf 'x' > nl && git add f nl && git commit -qm c"
          .. " && echo 3 >> f && printf 'x\\ny' > nl"
      )
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      local left = wait_diff_tab()
      h.eq("acwrite", vim.bo[left].buftype)
      vim.api.nvim_buf_set_lines(left, 2, 2, false, { "3" })
      local msgs, restore = h.capture_notify()
      vim.api.nvim_buf_call(left, function()
        vim.cmd("write")
      end)
      h.wait(function()
        return #msgs > 0
      end, "written")
      restore()
      h.eq("kiln: wrote f to the index", msgs[1])
      h.eq(false, vim.bo[left].modified)
      h.eq("1\n2\n3\n", h.sh(dir, "git show :f"))
      h.eq("", h.sh(dir, "git diff -- f"))
      close_tab()
      -- dv shows the index as it is after a change made outside.
      h.sh(dir, "git reset -q -- f")
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      left = wait_diff_tab()
      h.eq({ "1", "2" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      close_tab()
      -- A file without a final newline keeps it so.
      open(dir, { view = "status" })
      at("^M nl$")
      vim.cmd("normal dv")
      left = wait_diff_tab()
      vim.api.nvim_buf_set_lines(left, 0, -1, false, { "x", "y" })
      msgs, restore = h.capture_notify()
      vim.api.nvim_buf_call(left, function()
        vim.cmd("write")
      end)
      h.wait(function()
        return #msgs > 0
      end, "written")
      restore()
      h.eq("x\ny", h.sh(dir, "git show :nl"))
      close_tab()
    end,
  },
  {
    "dv keeps the CRLF line endings of a file, and writing the index side keeps them",
    function()
      local dir = h.repo(
        "printf 'a\\r\\nb\\r\\n' > f && git add f && git commit -qm c && printf 'a\\r\\nB\\r\\n' > f"
      )
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      local left = wait_diff_tab()
      h.eq({ "a", "b" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq("dos", vim.bo[left].fileformat)
      vim.api.nvim_buf_set_lines(left, 2, 2, false, { "c" })
      local msgs, restore = h.capture_notify()
      vim.api.nvim_buf_call(left, function()
        vim.cmd("write")
      end)
      h.wait(function()
        return #msgs > 0
      end, "written")
      restore()
      h.eq("kiln: wrote f to the index", msgs[1])
      -- h.sh reads its output as text, which drops CRs: compare bytes.
      h.eq(
        " a \\r \\n b \\r \\n c \\r \\n ",
        h.sh(dir, "git show :f | od -An -c | tr -s ' \\n' ' '")
      )
      close_tab()
    end,
  },
  {
    "writing the index side of dv keeps the CRLF of the index under core.autocrlf",
    function()
      local dir = h.repo(
        "printf '1\\r\\n2\\r\\n' > f && git add f && git commit -qm c"
          .. " && git config core.autocrlf true && printf '1\\r\\n2\\r\\n3\\r\\n' > f"
      )
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      local left = wait_diff_tab()
      vim.api.nvim_buf_set_lines(left, 0, 1, false, { "ONE" })
      local msgs, restore = h.capture_notify()
      vim.api.nvim_buf_call(left, function()
        vim.cmd("write")
      end)
      h.wait(function()
        return #msgs > 0
      end, "written")
      restore()
      h.eq(" O N E \\r \\n 2 \\r \\n ", h.sh(dir, "git show :f | od -An -c | tr -s ' \\n' ' '"))
      close_tab()
    end,
  },
  {
    "lines written to the empty index side of a file added with git add -N end with a newline",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm c && printf 'x\\ny\\n' > n && git add -N n"
      )
      open(dir, { view = "status" })
      at("^A n$")
      vim.cmd("normal dv")
      local left = wait_diff_tab()
      vim.api.nvim_buf_set_lines(left, 0, -1, false, { "x", "y" })
      local msgs, restore = h.capture_notify()
      vim.api.nvim_buf_call(left, function()
        vim.cmd("write")
      end)
      h.wait(function()
        return #msgs > 0
      end, "written")
      restore()
      h.eq("x\ny\n", h.sh(dir, "git show :n"))
      h.eq("", h.sh(dir, "git diff -- n"))
      close_tab()
    end,
  },
  {
    "writing the index side of dv refuses when the index changed since it was loaded",
    function()
      local dir = h.repo("printf '1\\n2\\n' > f && git add f && git commit -qm c && echo 3 >> f")
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal dv")
      local index = wait_diff_tab()
      local function write()
        local msgs, restore = h.capture_notify()
        vim.api.nvim_buf_call(index, function()
          vim.cmd("write")
        end)
        h.wait(function()
          return #msgs > 0
        end, "written")
        restore()
        return msgs[1]
      end
      vim.api.nvim_buf_set_lines(index, 0, 1, false, { "one" })
      -- Staged meanwhile, as s in the status view does.
      h.sh(dir, "git add f")
      local msg = write()
      assert(msg:find("index entry of f changed since it was loaded"), msg)
      h.eq(true, vim.bo[index].modified)
      h.eq("1\n2\n3\n", h.sh(dir, "git show :f"))
      -- dv again keeps the edits, and with them what they were made on. The
      -- file is staged now: the index is the right side.
      vim.cmd("tabfirst")
      h.wait(function()
        return vim.fn.match(h.lines(), "^Unstaged") == -1
      end, "status redrawn")
      at("^M f$")
      vim.cmd("normal dv")
      local _, right = wait_diff_tab()
      h.eq(index, right)
      h.eq({ "one", "2" }, vim.api.nvim_buf_get_lines(index, 0, -1, false))
      msg = write()
      assert(msg:find("changed since it was loaded"), msg)
      -- With the edits given up, dv loads the index again; the buffer then
      -- writes, and writes again after that.
      vim.bo[index].modified = false
      vim.cmd("tabfirst | tabonly")
      at("^M f$")
      vim.cmd("normal dv")
      _, index = wait_diff_tab()
      h.eq({ "1", "2", "3" }, vim.api.nvim_buf_get_lines(index, 0, -1, false))
      vim.api.nvim_buf_set_lines(index, 0, 1, false, { "one" })
      h.eq("kiln: wrote f to the index", write())
      vim.api.nvim_buf_set_lines(index, 1, 2, false, { "two" })
      h.eq("kiln: wrote f to the index", write())
      h.eq("one\ntwo\n3\n", h.sh(dir, "git show :f"))
      close_tab()
    end,
  },
  {
    "yC copies the hash of HEAD whatever is under the cursor",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git commit -q --allow-empty -m c2")
      open(dir, { view = "log" })
      at(" c1$")
      vim.fn.setreg("a", "")
      vim.cmd('normal "ayC')
      local head = vim.trim(h.sh(dir, "git rev-parse HEAD"))
      h.wait(function()
        return vim.fn.getreg("a") == head
      end, "HEAD copied")
    end,
  },
  {
    "yC on an unborn branch says there is no commit",
    function()
      local dir = h.repo("true")
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        open(dir, { view = "status" })
        at("^Head:")
        vim.fn.setreg("a", "kept")
        vim.cmd('normal "ayC')
        h.wait(function()
          return table.concat(msgs, "\n"):find("no commit at HEAD", 1, true) ~= nil
        end, "no commit message")
      end)
      restore()
      assert(ok, err)
      h.eq("kept", vim.fn.getreg("a"))
    end,
  },
  {
    "dv on an unmerged file shows ours, the worktree and theirs, the cursor in the worktree",
    function()
      local dir = h.repo(CONFLICT)
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      local bufs = wait_conflict_tab()
      h.eq(("kiln://show/%s//ours:f"):format(dir), vim.api.nvim_buf_get_name(bufs[1]))
      h.eq(vim.fs.joinpath(dir, "f"), vim.api.nvim_buf_get_name(bufs[2]))
      h.eq(("kiln://show/%s//theirs:f"):format(dir), vim.api.nvim_buf_get_name(bufs[3]))
      h.eq(vim.split(h.sh(dir, "git show :2:f"), "\n", { trimempty = true }), h.lines(bufs[1]))
      h.eq(vim.split(h.sh(dir, "git show :3:f"), "\n", { trimempty = true }), h.lines(bufs[3]))
      h.eq(false, vim.bo[bufs[1]].modifiable)
      h.eq(false, vim.bo[bufs[3]].modifiable)
      h.eq(bufs[2], vim.api.nvim_get_current_buf())
      -- On the line of the file, at its first conflict.
      h.eq(2, vim.fn.line("."))
      close_tab()
      h.eq("UU f\n", h.sh(dir, "git status --porcelain -- f"), "nothing is staged")
      -- On a line of a conflict, the worktree opens at that line.
      vim.cmd("normal >")
      local header = at("^  Conflict at line")
      local lnum = tonumber(h.lines()[header]:match("%d+"))
      -- The line below the marker.
      vim.cmd("normal 2j")
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq(lnum + 1, vim.fn.line("."))
      close_tab()
      -- The side that deleted the file is empty.
      at("^U d ")
      vim.cmd("normal dv")
      bufs = wait_conflict_tab()
      h.eq({ "d2" }, h.lines(bufs[1]))
      h.eq({ "" }, h.lines(bufs[3]))
      close_tab()
    end,
  },
  {
    "d2o and d3o take a hunk from ours and theirs, and go when the sides close",
    function()
      local dir = h.repo(CONFLICT)
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      local bufs = wait_conflict_tab()
      local function keys()
        local out = {}
        for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufs[2], "n")) do
          table.insert(out, m.lhs)
        end
        table.sort(out)
        return out
      end
      h.eq({ "[x", "]x", "d2o", "d3o" }, keys())
      -- Anywhere inside the markers, the conflict is taken whole, though
      -- linematch splits it into pieces line by line.
      h.eq(true, vim.o.diffopt:find("linematch") ~= nil)
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      vim.cmd("normal d2o")
      h.eq({ "1", "ours", "3" }, h.lines(bufs[2]))
      vim.cmd("silent normal u")
      vim.api.nvim_win_set_cursor(0, { 4, 0 })
      vim.cmd("normal d3o")
      h.eq({ "1", "theirs", "3" }, h.lines(bufs[2]))
      vim.cmd("silent write")
      h.eq("1\ntheirs\n3\n", h.sh(dir, "cat f"))
      -- Outside the markers, it is :diffget.
      vim.api.nvim_win_set_cursor(0, { 2, 0 })
      vim.cmd("normal d2o")
      h.eq({ "1", "ours", "3" }, h.lines(bufs[2]))
      vim.cmd("silent edit!")
      close_tab()
      h.settle()
      h.eq({}, keys())
      -- Another buffer in one of the windows ends them too.
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq({ "[x", "]x", "d2o", "d3o" }, keys())
      vim.cmd("enew")
      h.settle()
      h.eq({}, keys())
      close_tab()
    end,
  },
  {
    "]x and [x move between the conflicts",
    function()
      local dir = h.repo(
        "seq 12 > f && git add f && git commit -qm base"
          .. " && git switch -qc other && perl -pi -e 's/^2$/b/; s/^11$/k/' f && git commit -qam other"
          .. " && git switch -q main && perl -pi -e 's/^2$/B/; s/^11$/K/' f && git commit -qam ours"
          .. " && (git merge -q other >/dev/null 2>&1 || true)"
      )
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      local bufs = wait_conflict_tab()
      local starts = {}
      for i, l in ipairs(h.lines(bufs[2])) do
        if l:match("^<<<<<<<") then
          table.insert(starts, i)
        end
      end
      h.eq(2, #starts)
      h.eq(starts[1], vim.fn.line("."))
      vim.cmd("normal ]x")
      h.eq(starts[2], vim.fn.line("."))
      -- No conflict below: it stays.
      vim.cmd("normal ]x")
      h.eq(starts[2], vim.fn.line("."))
      vim.cmd("normal [x")
      h.eq(starts[1], vim.fn.line("."))
      vim.cmd("normal G2[x")
      h.eq(starts[1], vim.fn.line("."))
      vim.cmd("normal gg5]x")
      h.eq(starts[2], vim.fn.line("."))
      vim.cmd("normal d3o")
      vim.cmd("normal gg]xd2o")
      vim.cmd("silent write")
      h.eq("1\nB\n3\n4\n5\n6\n7\n8\n9\n10\nk\n12\n", h.sh(dir, "cat f"))
      close_tab()
    end,
  },
  {
    "the sides of a conflict open with the line of the cursor in the middle of the window",
    function()
      local dir = h.repo(
        "seq 300 > f && git add f && git commit -qm base"
          .. " && git switch -qc other && perl -pi -e 's/^25$/b/' f && git commit -qam other"
          .. " && git switch -q main && perl -pi -e 's/^25$/B/' f && git commit -qam ours"
          .. " && (git merge -q other >/dev/null 2>&1 || true)"
      )
      -- Line 25 is just below the window, where moving the cursor alone
      -- would leave it at the bottom. Without folds, which leave nothing
      -- above the line to scroll to.
      local diffopt = vim.o.diffopt
      vim.opt.diffopt:append("context:1000")
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq(25, vim.fn.line("."))
      local winline, middle = vim.fn.winline(), math.floor((vim.fn.winheight(0) + 1) / 2)
      close_tab()
      vim.o.diffopt = diffopt
      assert(math.abs(winline - middle) <= 1, ("line %d of the window"):format(winline))
    end,
  },
  {
    "the winbars of a conflict name ours and theirs, and go when it closes",
    function()
      ---The winbar of a side: its label, then the commit `rev` of `dir`.
      local function bar(dir, label, rev, prefix)
        local hash = vim.trim(h.sh(dir, "git rev-parse " .. rev))
        local subject = vim.trim(h.sh(dir, "git log -1 --format=%s " .. rev))
        return ("%%<%s %s%%#%s#%s%%* %s"):format(
          label,
          prefix or "",
          require("kiln.ui").hash_group(hash),
          hash:sub(1, 7),
          subject
        )
      end
      local function bars()
        return vim.tbl_map(function(w)
          return vim.api.nvim_get_option_value("winbar", { win = w, scope = "local" })
        end, diff_wins())
      end
      -- A merge: ours is the branch, theirs the commit merged.
      local dir = h.repo(CONFLICT)
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq({ bar(dir, "ours", "HEAD", "main "), "%<f", bar(dir, "theirs", "other") }, bars())
      -- Another buffer in one of the windows takes them off the others.
      local wins = diff_wins()
      vim.cmd("enew")
      h.settle()
      for _, w in ipairs(wins) do
        h.eq("", vim.api.nvim_get_option_value("winbar", { win = w, scope = "local" }))
      end
      close_tab()
      -- A rebase: ours is where it stands, theirs the commit it applies.
      dir = h.repo(
        "echo 1 > f && git add f && git commit -qm base && git switch -qc other"
          .. " && echo 2 > f && git commit -qam mine && git switch -q main"
          .. " && echo 3 > f && git commit -qam upstream && git switch -q other"
          .. " && (git rebase -q main >/dev/null 2>&1 || true)"
      )
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq({ bar(dir, "ours", "HEAD"), "%<f", bar(dir, "theirs", "other") }, bars())
      close_tab()
      -- A revert: theirs is the file before the commit it reverts.
      dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && echo 2 > f && git commit -qam c2"
          .. " && echo 3 > f && git commit -qam c3"
          .. " && (git revert --no-edit HEAD~ >/dev/null 2>&1 || true)"
      )
      open(dir, { view = "status" })
      at("^U f$")
      vim.cmd("normal dv")
      wait_conflict_tab()
      h.eq(
        { bar(dir, "ours", "HEAD", "main "), "%<f", bar(dir, "theirs", "HEAD~", "before ") },
        bars()
      )
      close_tab()
    end,
  },
  {
    ":Kiln diffsplit on a conflicted file shows its conflict, and blame refuses its sides",
    function()
      local dir = h.repo(CONFLICT)
      vim.cmd.cd(dir)
      vim.cmd.edit("f")
      local file = vim.api.nvim_get_current_buf()
      vim.cmd("Kiln diffsplit")
      local bufs = wait_conflict_tab()
      h.eq(file, bufs[2])
      vim.api.nvim_set_current_buf(bufs[1])
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln blame")
      restore()
      h.eq({ "kiln: a side of a conflict is not blamed; blame the file in the worktree" }, msgs)
      close_tab()
      -- A revision given compares with it, as for any file.
      vim.api.nvim_set_current_buf(file)
      vim.cmd("Kiln diffsplit HEAD")
      wait_diff_tab()
      close_tab()
    end,
  },
  {
    ":Kiln diffsplit shows the index beside the file of the current buffer, or a revision",
    function()
      local dir = h.repo(
        "mkdir d && echo 1 > d/f && git add d && git commit -qm c1 && echo 2 > d/f"
          .. " && git commit -qam c2 && echo 3 > d/f && git add d/f && echo 4 > d/f"
      )
      vim.cmd.cd(dir)
      vim.cmd.edit("d/f")
      local file = vim.api.nvim_get_current_buf()
      vim.cmd("Kiln diffsplit")
      local left, right = wait_diff_tab()
      h.eq(("kiln://show/%s//index:d/f"):format(dir), vim.api.nvim_buf_get_name(left))
      h.eq({ "3" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq("acwrite", vim.bo[left].buftype)
      h.eq(file, right)
      h.eq(right, vim.api.nvim_get_current_buf())
      close_tab()
      vim.api.nvim_set_current_buf(file)
      vim.cmd("Kiln diffsplit HEAD~")
      left, right = wait_diff_tab()
      h.eq(("kiln://show/%s//HEAD~:d/f"):format(dir), vim.api.nvim_buf_get_name(left))
      h.eq({ "1" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      h.eq(false, vim.bo[left].modifiable)
      h.eq(file, right)
      close_tab()
    end,
  },
  {
    ":Kiln diffsplit in a file shown at a commit compares it with the worktree, or a revision",
    function()
      local dir = h.repo([[
c() { git add -A && git commit -qm "$1"; }
seq 0 9 > f && c c1 && seq 1 9 > f && c c2 && git mv f g && c c3 && echo gone > gone && c c4
git rm -q gone && c c5
printf 'a\nb\n' | cat - g > tmp && mv tmp g]])
      ---Open `path` as it is in `rev`, with the cursor on line `lnum`.
      local function shown(rev, path, lnum)
        vim.cmd.cd(dir)
        vim.cmd("enew")
        require("kiln").open({ view = "log", kind = "replace" })
        h.settle()
        local repo = require("kiln.repo").get(dir)
        local hash = vim.trim(h.sh(dir, "git rev-parse " .. rev))
        local buf
        require("kiln.async").run(function()
          buf = require("kiln.show").buffer(repo, hash, hash:sub(1, 7), path)
        end)
        h.settle()
        vim.api.nvim_win_set_buf(0, buf)
        vim.api.nvim_win_set_cursor(0, { lnum, 0 })
        return buf
      end
      local buf = shown("HEAD~3", "f", 5)
      local win = vim.api.nvim_get_current_win()
      vim.cmd("Kiln diffsplit")
      local left, right = wait_diff_tab()
      h.eq(buf, left)
      -- The file was renamed since, and lines were added above.
      h.eq(vim.fs.joinpath(dir, "g"), vim.api.nvim_buf_get_name(right))
      h.eq(right, vim.api.nvim_get_current_buf())
      h.eq("5", vim.api.nvim_get_current_line())
      h.eq(7, vim.fn.line("."))
      close_tab()
      h.eq(win, vim.api.nvim_get_current_win())
      h.eq({ buf, 5 }, { vim.api.nvim_get_current_buf(), vim.fn.line(".") })
      vim.cmd("Kiln diffsplit HEAD~4")
      left, right = wait_diff_tab()
      h.eq(buf, right)
      h.eq("0", vim.api.nvim_buf_get_lines(left, 0, 1, false)[1])
      h.eq({ right, 5 }, { vim.api.nvim_get_current_buf(), vim.fn.line(".") })
      close_tab()
      local tabs = #vim.api.nvim_list_tabpages()
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln diffsplit nope")
      h.settle()
      shown("HEAD~", "gone", 1)
      vim.cmd("Kiln diffsplit")
      h.settle()
      restore()
      h.eq({ "kiln: unknown revision nope", "kiln: gone is not in the worktree" }, msgs)
      h.eq(tabs, #vim.api.nvim_list_tabpages())
    end,
  },
  {
    "closing a diffsplit wipes the side git holds once its window is gone, keeping edits",
    function()
      local dir = h.repo("echo 1 > f && git add f && git commit -qm c && echo 2 > f")
      vim.cmd.cd(dir)
      vim.cmd.edit("f")
      local file = vim.api.nvim_get_current_buf()
      -- Looking at the windows from DiffUpdated while the tab closes crashed
      -- Neovim when the side was wiped with its window (neovim#43015).
      local group = vim.api.nvim_create_augroup("kiln_test_diffupdated", {})
      vim.api.nvim_create_autocmd("DiffUpdated", {
        group = group,
        callback = function()
          vim.fn.win_findbuf(file)
          vim.fn.getwininfo()
        end,
      })
      vim.cmd("Kiln diffsplit")
      local left = wait_diff_tab()
      close_tab()
      h.wait(function()
        return not vim.api.nvim_buf_is_valid(left)
      end, "the index side wiped")
      vim.api.nvim_set_current_buf(file)
      vim.cmd("Kiln diffsplit")
      left = wait_diff_tab()
      vim.api.nvim_buf_set_lines(left, 0, -1, false, { "edited" })
      close_tab()
      vim.wait(50)
      vim.api.nvim_del_augroup_by_id(group)
      h.eq(true, vim.api.nvim_buf_is_valid(left))
      h.eq({ "edited" }, vim.api.nvim_buf_get_lines(left, 0, -1, false))
      vim.api.nvim_buf_delete(left, { force = true })
    end,
  },
  {
    ":Kiln diffsplit refuses a buffer that is no file of the repository and a missing revision",
    function()
      local dir = h.repo("echo 1 > f && git add f && git commit -qm c")
      vim.cmd.cd(dir)
      local tabs = #vim.api.nvim_list_tabpages()
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        vim.cmd("enew")
        vim.cmd("Kiln diffsplit")
        vim.cmd.edit("f")
        vim.cmd("Kiln diffsplit nope")
        h.wait(function()
          return #msgs == 2
        end, "refused")
        vim.cmd("Kiln diffsplit kind=tab")
      end)
      restore()
      assert(ok, err)
      h.eq({
        "kiln: diffsplit needs a file of the repository",
        "kiln: unknown revision nope",
        "kiln: diffsplit opens a tab page and takes no kind",
      }, msgs)
      h.eq(tabs, #vim.api.nvim_list_tabpages())
    end,
  },
  {
    ":Kiln diffsplit completes one revision and no kind",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c")
      vim.cmd.cd(dir)
      local complete = require("kiln.command").complete
      h.eq({ "main" }, complete("m", "Kiln diffsplit m"))
      h.eq({}, complete("", "Kiln diffsplit main "))
      h.eq({}, complete("kind=", "Kiln diffsplit kind="))
    end,
  },
  {
    "gu, gU, gs, gp and gP go to the sections of the status view",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && echo a > a && echo b > b && echo c > c"
          .. " && git add . && git commit -qm c1 && git update-ref refs/remotes/origin/main HEAD"
          .. " && git branch -q -u origin/main && git commit -q --allow-empty -m c2"
          .. " && echo a >> a && echo b >> b && echo c >> c && git add b c && echo u > u"
      )
      open(dir, { view = "status" })
      at("^Staged")
      vim.cmd("normal gg")
      vim.cmd("normal gs")
      h.eq("M b", vim.fn.getline("."))
      vim.cmd("normal 2gs")
      h.eq("M c", vim.fn.getline("."))
      vim.cmd("normal gU")
      h.eq("M a", vim.fn.getline("."))
      -- gu counts on from Untracked into Unstaged.
      vim.cmd("normal gu")
      h.eq("? u", vim.fn.getline("."))
      vim.cmd("normal 2gu")
      h.eq("M a", vim.fn.getline("."))
      vim.cmd("normal gp")
      assert(vim.fn.getline("."):find(" c2$"), vim.fn.getline("."))
    end,
  },
  {
    "gu counts on from Unmerged into Untracked and Unstaged",
    function()
      local dir = h.repo(
        "echo a > f && echo a > g && git add . && git commit -qm base && git checkout -qb side"
          .. " && echo s > f && git commit -qam side && git checkout -q main"
          .. " && echo m > f && git commit -qam main && (git merge -q side || true)"
          .. " && echo g >> g && echo u > u"
      )
      open(dir, { view = "status" })
      at("^Unmerged")
      vim.cmd("normal G")
      vim.cmd("normal gu")
      h.eq("U f", vim.fn.getline("."))
      vim.cmd("normal 2gu")
      h.eq("? u", vim.fn.getline("."))
      vim.cmd("normal 3gu")
      h.eq("M g", vim.fn.getline("."))
    end,
  },
  {
    "i opens the file and goes to its hunk, ][ and [] go to the ends of sections",
    function()
      local dir = h.repo(
        "echo a > a && echo b > b && git add . && git commit -qm c"
          .. " && echo a >> a && echo b >> b && echo s > s && git add s"
      )
      open(dir, { view = "status" })
      at("^M a$")
      vim.cmd("normal i")
      h.wait(function()
        return vim.fn.getline("."):find("^  @@") ~= nil
      end, "first hunk of a")
      vim.cmd("normal i")
      h.eq("M b", vim.fn.getline("."))
      vim.cmd("normal gg][")
      h.eq("M b", vim.fn.getline("."))
      vim.cmd("normal ][")
      h.eq("A s", vim.fn.getline("."))
      vim.cmd("normal []")
      h.eq("M b", vim.fn.getline("."))
      vim.cmd("normal ]m")
      h.eq("A s", vim.fn.getline("."))
      vim.cmd("normal [/")
      h.eq("M b", vim.fn.getline("."))
    end,
  },
  {
    "i on a file of a commit goes to its hunk, not to the next file while it loads",
    function()
      local dir = h.repo(
        "echo a > a && echo b > b && git add . && git commit -qm c1"
          .. " && echo a >> a && echo b >> b && git commit -qam c2"
      )
      for _, case in ipairs({ { "i", "^    @@" }, { "ii", "^  M b$" } }) do
        vim.cmd("silent! only | silent! %bwipeout!")
        open(dir, { view = "log" })
        at(" c2$")
        vim.cmd("normal >")
        local a = at("^  M a$")
        -- The second key comes while the diff still loads.
        vim.cmd("normal " .. case[1])
        h.settle()
        assert(vim.fn.getline("."):find(case[2]), case[1] .. ": " .. vim.fn.getline("."))
        assert(vim.fn.getline(a + 1):find("^    @@"), "a is open")
        if case[1] == "i" then
          h.eq(a + 1, vim.fn.line("."))
          vim.cmd("normal i")
          h.eq("  M b", vim.fn.getline("."))
        end
      end
    end,
  },
  {
    "i on a file without hunks opens it and stays, and on a directory goes to its first file",
    function()
      local dir = h.repo(
        "printf 'x\\000' > bin && echo z > z && git add . && git commit -qm c"
          .. " && printf 'y\\000' > bin && echo z >> z && mkdir d && echo 1 > d/1 && echo 2 > d/2"
      )
      open(dir, { view = "status" })
      at("^? d/$")
      vim.cmd("normal i")
      h.wait(function()
        return vim.fn.getline(".") == "  ? d/1"
      end, "first file of d/")
      at("^M bin$")
      vim.cmd("normal i")
      h.settle()
      h.eq({ "M bin", "  Binary file" }, vim.fn.getline(vim.fn.line("."), vim.fn.line(".") + 1))
      vim.cmd("normal i")
      h.eq("M z", vim.fn.getline("."))
    end,
  },
  {
    "* and # on the sign of a changed line find the line with the other sign",
    function()
      local dir = h.repo(
        "printf 'x\\ny\\nz\\n' > f && git add f && git commit -qm c"
          .. " && printf 'y\\nz\\nx\\n' > f"
      )
      open(dir, { view = "status" })
      at("^M f$")
      vim.cmd("normal =")
      local minus = at("^  -x$")
      vim.cmd("silent normal 0*")
      h.eq("  +x", vim.fn.getline("."))
      vim.cmd("silent normal 0#")
      h.eq(minus, vim.fn.line("."))
    end,
  },
}
