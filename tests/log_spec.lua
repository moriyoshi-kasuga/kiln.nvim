local h = require("helpers")

return {
  {
    "gl opens the log of the file or from the commit under the cursor",
    function()
      local dir = h.repo(
        "echo 1 > a && echo 1 > b && git add a b && git commit -qm both"
          .. " && echo 2 > a && git commit -qam only-a"
          .. " && git remote add origin /nonexistent && git update-ref refs/remotes/origin/main HEAD~"
          .. " && git branch -q -u origin/main && echo 3 > b"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      local function at(pat)
        local l
        h.wait(function()
          l = vim.fn.match(h.lines(), pat) + 1
          return l > 0
        end, pat)
        vim.api.nvim_win_set_cursor(0, { l, 0 })
      end
      at("^M b$")
      vim.cmd("normal gl")
      h.wait(function()
        return h.lines()[1] == "Log: HEAD -- b"
      end, "log of b")
      h.wait(function()
        return vim.fn.match(h.lines(), " both$") >= 0
      end, "commits of b")
      h.eq(-1, vim.fn.match(h.lines(), " only-a$"))
      -- gL goes back to the log of HEAD, whatever is under the cursor.
      at(" both$")
      vim.cmd("normal gL")
      h.wait(function()
        return h.lines()[1] == "Log: HEAD"
      end, "log of HEAD from the log of b")
      h.wait(function()
        return vim.fn.match(h.lines(), " only-a$") >= 0
      end, "commits of HEAD")
      require("kiln").open({ view = "status", kind = "replace" })
      at("^M b$")
      vim.cmd("normal gL")
      h.wait(function()
        return h.lines()[1] == "Log: HEAD"
      end, "log of HEAD from a file")
      require("kiln").open({ view = "status", kind = "replace" })
      at(" only-a$")
      vim.cmd("normal gl")
      -- The full hash is shortened in the heading, as git shortens it.
      local short = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      h.wait(function()
        return h.lines()[1] == "Log: " .. short
      end, "log from the commit")
      require("kiln").open({ view = "log", kind = "replace", revs = {} })
      h.sh(dir, "git stash -q && (git rebase -q --exec false HEAD~1 >/dev/null 2>&1 || true)")
      vim.cmd("doautocmd FocusGained")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return h.lines()[1] == "Log: HEAD (rebasing main)"
      end, "log during a rebase")
    end,
  },
  {
    "gl in the log and gd in the diff view open others, and CTRL-O goes back",
    function()
      local dir = h.repo(
        "echo 1 > a && echo 1 > b && git add a b && git commit -qm both"
          .. " && echo 2 > a && git commit -qam only-a && echo 2 > b && git commit -qam only-b"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local function press(pat, keys)
        vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), pat) + 1, 0 })
        vim.cmd(('execute "normal %s"'):format(keys))
        h.settle()
      end
      local function short(rev)
        return vim.trim(h.sh(dir, "git rev-parse --short " .. rev))
      end
      require("kiln").open({ view = "log", kind = "replace" })
      h.settle()
      press(" only-a$", ">")
      -- On a file, the log of the file; on a commit, the log from it.
      press("^  M a$", "gl")
      h.eq("Log: HEAD -- a", h.lines()[1])
      h.eq(-1, vim.fn.match(h.lines(), " only-b$"))
      press("^Log", "\\<C-o>")
      h.eq("Log: HEAD", h.lines()[1])
      h.eq("  M a", vim.api.nvim_get_current_line())
      press(" only-a$", "gl")
      h.eq("Log: " .. short("HEAD~"), h.lines()[1])

      vim.cmd("Kiln diff HEAD~2..HEAD")
      h.settle()
      press(" only-a$", "gd")
      h.eq(("Diff: %s^..%s"):format(short("HEAD~"), short("HEAD~")), h.lines()[1])
      vim.cmd([[execute "normal \<C-o>"]])
      h.settle()
      h.eq("Diff: HEAD~2..HEAD", h.lines()[1])
      press(" only-a$", "gD")
      h.eq(("Diff: %s^..HEAD"):format(short("HEAD~")), h.lines()[1])
    end,
  },
  {
    "gl and gL keep the cursor on the commit, loading the pages down to it",
    function()
      require("kiln").setup({ log = { page_size = 3 } })
      local ok, err = pcall(function()
        -- 60 commits; f is changed by every third one.
        local dir = h.repo([[
for i in $(seq 60); do
  if [ $((i % 3)) = 0 ]; then echo $i > f; git add f; fi
  git commit -q --allow-empty -m c$i
done
git switch -qc side HEAD~50 && git commit -q --allow-empty -m s1 && git switch -q main]])
        vim.cmd.cd(dir)
        vim.cmd("enew")
        local function on(subject)
          h.eq(subject, vim.api.nvim_get_current_line():match("%w+$"))
        end
        local function press(pat, keys)
          local l = vim.fn.match(h.lines(), pat) + 1
          assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
          vim.api.nvim_win_set_cursor(0, { l, 0 })
          vim.cmd(('execute "normal %s"'):format(keys))
          h.settle()
        end
        local function log(...)
          require("kiln").open({ view = "log", kind = "replace", revs = { ... } })
          h.settle()
        end
        -- From an old commit to the log of its file, and from there to its
        -- neighbours in the log of HEAD, both further down than a page.
        log("HEAD~45")
        press(" c15$", ">")
        press("^  M f$", "gl")
        h.eq("Log: HEAD -- f", h.lines()[1])
        on("c15")
        press(" c12$", "gL")
        h.eq("Log: HEAD", h.lines()[1])
        on("c12")
        local l = vim.fn.line(".")
        h.eq("c13", h.lines()[l - 1]:match("%w+$"))
        h.eq("c11", h.lines()[l + 1]:match("%w+$"))
        -- No commit is listed twice or left out on the way down.
        local expected = {}
        for i = 60, 60 - #vim.tbl_filter(function(x)
          return x:find(" c%d+$") ~= nil
        end, h.lines()) + 1, -1 do
          table.insert(expected, "c" .. i)
        end
        h.eq(
          expected,
          vim.tbl_map(function(c)
            return c.subject
          end, require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).commits)
        )
        -- gl on a commit starts at it, with the cursor on it.
        press(" c20$", "gl")
        h.eq(3, vim.fn.line("."))
        on("c20")
        -- A commit HEAD does not have leaves the cursor where it was.
        log("side")
        press(" s1$", "gL")
        h.eq("Log: HEAD", h.lines()[1])
        on("c20")
        -- The cursor is not brought back to it when the log is drawn again.
        press(" c50$", "R")
        on("c50")
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "the log of a file goes on past its renames, page by page",
    function()
      require("kiln").setup({ log = { page_size = 2 } })
      local ok, err = pcall(function()
        -- Commits that do not touch the file stand between those that do, and
        -- the file is renamed twice.
        local dir = h.repo([[
c() { git add -A && git commit -qm "$1"; }
other() { echo "$1" > other && c "other$1"; }
mkdir d && seq 9 > d/a && c one && other 1 && echo x >> d/a && c two && other 2 && other 3
git mv d/a 'd/b c' && c three && other 4 && echo y >> 'd/b c' && c four && other 5
git mv 'd/b c' d/e && c five && echo z >> d/e && c six && git config log.follow true]])
        vim.cmd.cd(dir)
        vim.cmd("silent! only")
        vim.cmd("enew")
        local function view()
          return require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        end
        ---What the log of `args` lists, with every page loaded.
        local function subjects(args)
          vim.cmd("Kiln log kind=replace " .. args)
          h.settle()
          for _ = 1, 10 do
            vim.api.nvim_win_set_cursor(0, { #h.lines(), 0 })
            view():load_more()
            h.settle()
          end
          h.eq(true, view().done)
          return vim.tbl_map(function(c)
            return c.subject
          end, view().commits)
        end
        local all = { "six", "five", "four", "three", "two", "one" }
        h.eq(all, subjects("-- d/e"))
        h.eq(all, subjects("--follow -- d/e"))
        h.eq({ "six", "five" }, subjects("--no-follow -- d/e"))
        h.eq(all, subjects("-- d"))
        h.eq(11, #subjects("--"))
        ---The line gd or gD goes to from the commit `subject`.
        local function open(subject, key)
          vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " " .. subject .. "$") + 1, 0 })
          vim.cmd("normal " .. key)
          h.settle()
          local line = vim.api.nvim_get_current_line()
          vim.cmd([[execute "normal \<C-o>"]])
          h.settle()
          return line
        end
        subjects("-- d/e")
        h.eq("M d/e  +1 -0", open("six", "gd"))
        h.eq("R d/e (from d/b c)", open("five", "gd"))
        h.eq("M d/b c  +1 -0", open("four", "gd"))
        h.eq("M d/a  +1 -0", open("two", "gd"))
        -- Up to HEAD, the file has the name it has there.
        assert(vim.startswith(open("two", "gD"), "R d/e (from d/a)"))
        -- git follows the lines of a file itself.
        vim.cmd.edit("d/e")
        vim.cmd("10Kiln log kind=replace")
        h.settle()
        h.eq({ "two" }, { view().commits[1].subject, view().commits[2] })
        h.eq("M d/a  +1 -0", open("two", "gd"))
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    ":Kiln log with a range lists the commits that changed the lines",
    function()
      -- Line 2 is changed by two, line 5 by five.
      local dir = h.repo([[
seq 9 > old && echo x > other && git add . && git commit -qm base
perl -pi -e 's/^2$/two/' old && git commit -qam two
perl -pi -e 's/^5$/five/' old && git commit -qam five
git mv old f && printf 'a\nb\n' | cat - f > tmp && mv tmp f && git add f
perl -pi -e 's/^five$/FIVE/' f && echo new > untracked]])
      vim.cmd.cd(dir)
      vim.cmd.edit("f")
      local file = vim.api.nvim_get_current_buf()
      ---The heading of the log `cmd` opens from the file, and what it lists.
      local function log(cmd)
        vim.cmd(cmd .. " kind=replace")
        h.settle()
        local subjects = {}
        for _, c in ipairs(require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).commits) do
          table.insert(subjects, c.subject)
        end
        local head = h.lines()[1]
        vim.api.nvim_set_current_buf(file)
        return { head, unpack(subjects) }
      end
      -- Through lines added in the index, a rename there, and a change in the
      -- worktree, to the lines HEAD has.
      h.eq("two", vim.fn.getline(4))
      h.eq({ "Log: HEAD -L2,2:old", "two", "base" }, log("4Kiln log"))
      h.eq("FIVE", vim.fn.getline(7))
      h.eq({ "Log: HEAD -L5,5:old", "five", "base" }, log("7Kiln log"))
      h.eq({ "Log: HEAD -L1,5:old", "five", "two", "base" }, log("2,7Kiln log"))
      -- And through what is not written yet.
      vim.api.nvim_buf_set_lines(0, 0, 0, false, { "not", "written" })
      h.eq({ "Log: HEAD -L2,2:old", "two", "base" }, log("6Kiln log"))
      -- From a revision given, as it has the lines, with options.
      h.eq({ "Log: HEAD~2 -L2,2:old", "base" }, log("6Kiln log HEAD~2"))
      h.eq({ "Log: HEAD --grep=base -L2,2:old", "base" }, log("6Kiln log --grep=base"))
      h.eq({ "Log: HEAD~2..HEAD -L2,2:old", "two" }, log("6Kiln log HEAD~2..HEAD"))
      -- A file kiln shows at a commit has its lines there.
      local short = vim.trim(h.sh(dir, "git rev-parse --short HEAD~"))
      local hash = vim.trim(h.sh(dir, "git rev-parse HEAD~"))
      require("kiln.async").run(function()
        file = require("kiln.show").buffer(require("kiln.repo").get(dir), hash, short, "old")
      end)
      h.settle()
      vim.api.nvim_set_current_buf(file)
      h.eq({ ("Log: %s -L4,5:old"):format(short), "base" }, log("4,5Kiln log"))
      -- What has no such log says why.
      local msgs, restore = h.capture_notify()
      vim.cmd("2,3Kiln log -- old")
      vim.cmd("2Kiln branch")
      vim.cmd("2Kiln git log")
      vim.cmd("buffer f")
      vim.cmd("1,4Kiln log")
      h.settle()
      vim.cmd("silent! undo")
      vim.cmd("1,2Kiln log")
      h.settle()
      vim.cmd("4Kiln log nope")
      h.settle()
      vim.cmd.edit("untracked")
      vim.cmd("1Kiln log")
      h.settle()
      vim.cmd("enew")
      vim.cmd("1Kiln log")
      restore()
      h.eq({
        "kiln: the log of a range of lines is of the current file and takes no paths",
        "kiln: only :Kiln log takes a range of lines",
        "kiln: only :Kiln log takes a range of lines",
        "kiln: the lines are not committed yet",
        "kiln: the lines are not committed yet",
        "kiln: nope has none of the lines",
        "kiln: the lines are not committed yet",
        "kiln: the log of a range of lines needs a file of the repository",
      }, msgs)
      h.eq("", vim.bo.filetype)
    end,
  },
  {
    "gl on selected lines of a diff or the blame opens the log of the lines",
    function()
      local dir = h.repo([[
seq 9 > f && echo x > g && git add . && git commit -qm base
perl -pi -e 's/^2$/two/' f && echo y >> g && git commit -qam two
perl -ni -e 'print unless /^7$/' f && git commit -qam gone
perl -pi -e 's/^two$/TWO/' f && git stash -q
perl -pi -e 's/^1$/0\n1/' f && git add f && perl -pi -e 's/^9$/nine/' f]])
      vim.cmd.cd(dir)
      vim.cmd("silent! only")
      vim.cmd("enew")
      local function short(rev)
        return vim.trim(h.sh(dir, "git rev-parse --short " .. rev))
      end
      local function at(pat)
        local l = vim.fn.match(h.lines(), pat) + 1
        assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
        vim.api.nvim_win_set_cursor(0, { l, 0 })
      end
      ---Select from `from` to `to` in the current view, press gl, and give the
      ---heading and the subjects of the log it opens.
      local function gl(from, to)
        at(from)
        vim.cmd("normal! V")
        at(to)
        vim.cmd("normal gl")
        h.settle()
        local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        local out = { h.lines()[1] }
        for _, c in ipairs(view.commits or {}) do
          table.insert(out, c.subject)
        end
        return out
      end
      local function open(opts, ...)
        require("kiln").open(vim.tbl_extend("force", { kind = "replace" }, opts))
        h.settle()
        for _, pat in ipairs({ ... }) do
          at(pat)
          vim.cmd("normal >")
          h.settle()
        end
      end
      -- In a commit, at that commit; a removed line alone at its parent.
      open({ view = "log" }, " two$", "^  M f$")
      h.eq({ ("Log: %s -L2,3:f"):format(short("HEAD~")), "two", "base" }, gl("+two$", "^     3$"))
      h.eq(short("HEAD~") .. " two", vim.api.nvim_get_current_line())
      open({ view = "log" })
      h.eq({ ("Log: %s^ -L2,2:f"):format(short("HEAD~")), "base" }, gl("-2$", "-2$"))
      -- The diff view of it has the file open, as from the log of the file.
      at(" base$")
      vim.cmd("normal gd")
      h.settle()
      h.eq("A f  +9 -0", vim.api.nvim_get_current_line())
      -- Lines of two files have no common log.
      open({ view = "log" }, "^  M g$")
      local msgs, restore = h.capture_notify()
      gl("+two$", "+y$")
      restore()
      h.eq({ "kiln: select lines of one file" }, msgs)
      -- In the status, back to HEAD, from the worktree and the index.
      open({ view = "status" }, "^M f$", "^stash@", "^  M f$")
      h.eq({ "Log: HEAD -L8,8:f", "base" }, gl("+nine$", "+nine$"))
      open({ view = "status" })
      at("^Staged")
      vim.cmd("normal >")
      h.settle()
      msgs, restore = h.capture_notify()
      gl("^  +0$", "^  +0$")
      restore()
      h.eq({ "kiln: the lines are not committed yet" }, msgs)
      h.eq({ "Log: HEAD -L1,2:f", "two", "base" }, gl("^   1$", "^   two$"))
      -- A stash entry is no history: its line is the one it changed in HEAD.
      open({ view = "status" })
      h.eq({ "Log: HEAD -L2,2:f", "two", "base" }, gl("+TWO$", "+TWO$"))
      -- In the diff view, on the right side of the range.
      open({ view = "diff", range = "HEAD~2..HEAD~" }, "^M f")
      h.eq({ "Log: HEAD~ -L2,2:f", "two", "base" }, gl("+two$", "+two$"))
      -- Beside the blame, the lines of the file, on its right.
      vim.cmd.edit("f")
      vim.cmd("Kiln blame")
      h.settle()
      vim.api.nvim_win_set_cursor(0, { 3, 0 })
      vim.cmd("normal Vjgl")
      h.settle()
      h.eq("Log: HEAD -L2,3:f", h.lines()[1])
      vim.cmd("silent! only")
      -- With commit lines selected, gl is the log from the first of them.
      open({ view = "log" })
      h.eq("Log: " .. short("HEAD"), gl(" gone$", " two$")[1])
      -- :Kiln log with a range does the same in a view.
      open({ view = "diff", range = "HEAD~2..HEAD~" })
      vim.cmd(vim.fn.match(h.lines(), "+two$") + 1 .. "Kiln log")
      h.settle()
      h.eq("Log: HEAD~ -L2,2:f", h.lines()[1])
    end,
  },
  {
    "a cursor moved while the log loads down to a commit stays",
    function()
      require("kiln").setup({ log = { page_size = 30 } })
      local ok, err = pcall(function()
        local dir = h.repo("for i in $(seq 60); do git commit -q --allow-empty -m c$i; done")
        vim.cmd.cd(dir)
        vim.cmd("enew")
        require("kiln").open({ view = "log", kind = "replace", revs = { "HEAD~55" } })
        h.settle()
        vim.api.nvim_win_set_cursor(0, { 3, 0 })
        local hash = vim.trim(h.sh(dir, "git rev-parse HEAD~55"))
        vim.cmd("normal gL")
        local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        h.wait(function()
          return #view.commits > 0
        end, "the first page")
        h.eq(hash, view.wanted)
        vim.api.nvim_win_set_cursor(0, { 5, 0 })
        h.settle()
        h.eq(5, vim.fn.line("."))
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "gl on a file of a commit HEAD does not have opens its log from that commit",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && git switch -qc side"
          .. " && echo side > side.txt && git add side.txt && git commit -qm s1"
          .. " && echo 2 > side.txt && git commit -qam s2 && git switch -q main"
          .. " && echo 2 > f && git commit -qam c2 && echo 3 > f && git stash -q"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local function press(pat, keys)
        local l = vim.fn.match(h.lines(), pat) + 1
        assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
        vim.api.nvim_win_set_cursor(0, { l, 0 })
        vim.cmd("normal " .. keys)
        h.settle()
      end
      local function subjects()
        return vim.tbl_map(function(c)
          return c.subject
        end, require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).commits)
      end
      vim.cmd("Kiln log --all kind=replace")
      h.settle()
      press(" s2$", ">")
      press("^  M side.txt$", "gl")
      h.eq(
        "Log: " .. vim.trim(h.sh(dir, "git rev-parse --short side")) .. " -- side.txt",
        h.lines()[1]
      )
      h.eq({ "s2", "s1" }, subjects())
      -- HEAD has the commit: the log goes on to HEAD.
      vim.cmd("Kiln log --all kind=replace")
      h.settle()
      press(" c1$", ">")
      press("^  A f$", "gl")
      h.eq("Log: HEAD -- f", h.lines()[1])
      h.eq({ "c2", "c1" }, subjects())
      -- The file of a range is listed at its right side.
      vim.cmd("Kiln diff HEAD...side kind=replace")
      h.settle()
      press("^A side.txt ", "gl")
      h.eq("Log: side -- side.txt", h.lines()[1])
      h.eq({ "s2", "s1" }, subjects())
      -- The commits of a stash entry are no history.
      vim.cmd("Kiln status kind=replace")
      h.settle()
      press("^stash@{0}", ">")
      press("^  M f$", "gl")
      h.eq("Log: HEAD -- f", h.lines()[1])
    end,
  },
  {
    "a commit line shows its author and age at the right edge, outside the text",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), " c1$")
        return l >= 0
      end, "commit line")
      local marks = vim.api.nvim_buf_get_extmarks(0, -1, { l, 0 }, { l, -1 }, { details = true })
      local virt
      for _, m in ipairs(marks) do
        if m[4].virt_text then
          virt = m[4]
        end
      end
      assert(virt, "no virtual text")
      h.eq("right_align", virt.virt_text_pos)
      local text = virt.virt_text[1][1]
      -- The tests fix "now" in 2024, so the age of a new commit is "in the future".
      assert(text:find("^t  %S"), text)
      assert(h.lines()[l + 1]:find(" c1$"), "the text ends with the subject")
    end,
  },
  {
    "lists, expands and pages commits",
    function()
      require("kiln").setup({ log = { page_size = 2 } })
      local dir = h.repo(
        'for i in 1 2 3; do echo $i >> f; git add f; git commit -qm "c$i" -m "body $i"; done'
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[3] or ""):find(" c3$") ~= nil
      end, "first page")
      -- Moving near the end loads the next page.
      vim.cmd("normal G")
      -- CursorMoved is not fired by :normal in headless mode.
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
      h.wait(function()
        return (h.lines()[5] or ""):find(" c1$") ~= nil
      end, "second page")
      vim.cmd("normal 3G>")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "  M f")
      end, "commit expanded")
      assert(vim.tbl_contains(h.lines(), "  body 3"))
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), "  M f") + 1, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "    +3")
      end, "file diff")
      vim.cmd("normal <")
      h.eq(false, vim.tbl_contains(h.lines(), "    +3"))
      -- = on the commit line closes it.
      vim.cmd("normal 3G")
      vim.api.nvim_feedkeys("=", "mx", false)
      h.eq(false, vim.tbl_contains(h.lines(), "  M f"))
      -- = over a selection toggles every commit, not only the first.
      vim.cmd("normal 3GVj=")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "  body 2")
      end, "both expanded")
      assert(vim.tbl_contains(h.lines(), "  body 3"))
      require("kiln").setup({})
    end,
  },
  {
    "a page loaded while the log is listed again is not listed twice",
    function()
      require("kiln").setup({ log = { page_size = 3 } })
      local ok, err = pcall(function()
        local dir = h.repo("for i in 1 2 3 4 5 6; do git commit -q --allow-empty -m c$i; done")
        vim.cmd.cd(dir)
        vim.cmd("enew")
        require("kiln").open({ view = "log", kind = "replace" })
        h.wait(function()
          return vim.fn.match(h.lines(), " c4$") >= 0
        end, "first page")
        -- Listing other revisions starts a refresh, and the cursor near the
        -- end loads a page before the refresh has drawn.
        require("kiln").open({ view = "log", kind = "replace", revs = { "main" } })
        vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
        h.wait(function()
          return h.lines()[1] == "Log: main" and vim.fn.match(h.lines(), " c4$") >= 0
        end, "log of main")
        h.settle()
        vim.wait(100)
        local count = 0
        for _, l in ipairs(h.lines()) do
          if l:find(" c6$") then
            count = count + 1
          end
        end
        h.eq(1, count)
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "the files of a commit are shown quoted as git quotes them",
    function()
      local dir = h.repo(
        "seq 1 3 > \"$(printf 'a\\nb')\" && git add -A && git commit -qm c1"
          .. " && git mv \"$(printf 'a\\nb')\" \"$(printf 'c\\td')\" && git commit -qm c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[4] or ""):find(" c1$") ~= nil
      end, "log")
      vim.cmd("normal 4G>")
      h.wait(function()
        return vim.tbl_contains(h.lines(), '  A "a\\nb"')
      end, "commit expanded")
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), '  A "a\\nb"') + 1, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "    +3")
      end, "file diff")
      vim.cmd("normal 3G>")
      h.wait(function()
        return vim.tbl_contains(h.lines(), '  R "c\\td" (from "a\\nb")')
      end, "rename shown")
    end,
  },
  {
    "status and log replace each other and close their window",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm c1 && echo b >> f")
      vim.cmd.cd(dir)
      vim.cmd("edit f")
      vim.cmd("vsplit")
      local win = vim.api.nvim_get_current_win()
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end, "status")
      local status_buf = vim.api.nvim_get_current_buf()
      vim.cmd("normal gl")
      h.wait(function()
        return (h.lines()[3] or ""):find(" c1$") ~= nil
      end, "log")
      h.eq(win, vim.api.nvim_get_current_win())
      local log_buf = vim.api.nvim_get_current_buf()
      vim.cmd("normal gs")
      h.eq(status_buf, vim.api.nvim_get_current_buf())
      vim.cmd("normal gl")
      h.eq(log_buf, vim.api.nvim_get_current_buf())
      -- Closing closes the window, as :quit does.
      vim.cmd("normal gq")
      h.eq(false, vim.api.nvim_win_is_valid(win))
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
      -- From a tab of its own, closing the log closes the tab page.
      require("kiln").open({ view = "status", kind = "tab" })
      vim.cmd("normal gl")
      h.eq(log_buf, vim.api.nvim_get_current_buf())
      vim.cmd("normal gq")
      h.eq(1, #vim.api.nvim_list_tabpages())
      require("kiln").setup({})
    end,
  },
  {
    "shows refs before the subject and copies hashes with yc",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1 && git tag v1"
          .. " && git update-ref refs/remotes/origin/main HEAD"
          .. " && echo b >> f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[4] or ""):find(" c1$") ~= nil
      end, "log")
      assert(h.lines()[3]:find("^%x+ %(HEAD %-> main%) c2$"), h.lines()[3])
      assert(h.lines()[4]:find("^%x+ %(tag: v1, origin/main%) c1$"), h.lines()[4])
      -- yc copies the full hash, into the register given to it.
      local head = vim.trim(h.sh(dir, "git rev-parse HEAD~"))
      vim.api.nvim_win_set_cursor(0, { 4, 0 })
      vim.api.nvim_feedkeys('"ayc', "mx", false)
      h.eq(head, vim.fn.getreg("a"))
      vim.api.nvim_feedkeys("yc", "mx", false)
      h.eq(head, vim.fn.getreg('"'))
      -- Plain Vim yy still works.
      vim.api.nvim_feedkeys("yy", "mx", false)
      h.eq(h.lines()[4] .. "\n", vim.fn.getreg('"'))
    end,
  },
  {
    "the log of a tracked symlink is the history of the link",
    function()
      local dir = h.repo(
        "echo a > target && git add target && git commit -qm c1"
          .. " && ln -s target link && git add link && git commit -qm c2"
          .. " && echo b >> target && git commit -qam c3"
      )
      vim.cmd.cd(dir)
      vim.cmd("edit link")
      vim.cmd("Kiln log kind=replace -- %")
      h.wait(function()
        return h.lines()[1] == "Log: HEAD -- link" and (h.lines()[3] or ""):find(" c2$") ~= nil
      end, "log of the link")
      h.eq(nil, h.lines()[4])
    end,
  },
  {
    ":Kiln log -- % in a file kiln shows at a revision is the log of that file",
    function()
      local dir = h.repo(
        "mkdir d && echo a > d/f && echo g > g && git add . && git commit -qm c1"
          .. " && echo b >> d/f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local owner =
        { repo = require("kiln.repo").get(dir), origin_win = vim.api.nvim_get_current_win() }
      require("kiln.commits").show_file(owner, "HEAD~", "d/f", 1, "replace")
      h.wait(function()
        return vim.b.kiln_path == "d/f"
      end, "file shown")
      vim.cmd("Kiln log kind=replace -- %")
      h.wait(function()
        return h.lines()[1] == "Log: HEAD -- d/f" and (h.lines()[4] or ""):find(" c1$") ~= nil
      end, "log of d/f")
      -- A view names no file: % is refused, as :Kiln git refuses it.
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln log kind=replace -- %")
      restore()
      h.eq({ "kiln: no file name for %" }, msgs)
    end,
  },
  {
    "<CR> on a commit opens the diff view of it, and on a stash entry shows it",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1 && echo b >> f && git commit -qam c2"
          .. " && echo c >> f && git stash -q"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return vim.fn.match(h.lines(), " c2$") >= 0
      end, "log")
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " c2$") + 1, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
      h.wait(function()
        return (h.lines()[1] or ""):find("^Diff: %x+%^%.%.%x+$") ~= nil
      end, "diff view of c2")
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), "^stash@{0} ") + 1
        return l > 0
      end, "stash entry")
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
      h.wait(function()
        return vim.fn.match(h.lines(), "^  M f$") >= 0
      end, "files of the entry")
    end,
  },
  {
    "<CR> on a diff line of a commit opens the file at that line",
    function()
      local dir = h.repo(
        "seq 1 30 > f && git add f && git commit -qm c1"
          .. " && perl -pi -e 's/^20$/twenty/' f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      local function at(pat)
        local l
        h.wait(function()
          l = vim.fn.match(h.lines(), pat) + 1
          return l > 0
        end, pat)
        vim.api.nvim_win_set_cursor(0, { l, 0 })
      end
      at(" c2$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    +twenty$")
      vim.cmd("normal \r")
      h.wait(function()
        return vim.api.nvim_buf_get_name(0):find("kiln://show/", 1, true) ~= nil
      end, "file of the commit")
      h.eq(20, vim.api.nvim_win_get_cursor(0)[1])
      h.eq("twenty", vim.api.nvim_get_current_line())
    end,
  },
  {
    "CTRL-O goes back to a file of a commit, also after a blame or a diff of it closed",
    function()
      local dir = h.repo(
        "seq 1 30 > f && git add f && git commit -qm c1 && echo 31 >> f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      local owner = { repo = require("kiln.repo").get(dir) }
      local function back(what)
        vim.cmd("enew")
        vim.cmd([[execute "normal! \<C-o>"]])
        h.eq("f", vim.b.kiln_path, what)
        h.eq(20, vim.fn.line("."), what)
        h.eq("20", vim.api.nvim_get_current_line(), what)
      end
      require("kiln.commits").show_file(owner, "HEAD~", "f", 20, "replace")
      h.wait(function()
        return vim.b.kiln_path == "f"
      end, "file shown")
      back("hidden")

      vim.cmd("Kiln blame")
      h.settle()
      h.eq("kilnblame", vim.bo.filetype)
      vim.cmd("normal gq")
      h.settle()
      back("blame closed")

      -- The side of a diff is the same buffer.
      require("kiln.diffsplit").open(
        owner.repo,
        { rev = "HEAD~", label = vim.trim(h.sh(dir, "git rev-parse --short HEAD~")), path = "f" },
        { worktree = true, path = "f" }
      )
      h.settle()
      h.eq(2, #vim.api.nvim_list_tabpages())
      vim.cmd("tabclose")
      h.settle()
      back("diff closed")
    end,
  },
  {
    "lists other revisions and the history of paths",
    function()
      local dir = h.repo(
        "echo a > f && echo a > g && git add f g && git commit -qm c1"
          .. " && git checkout -qb side && echo b >> g && git commit -qam side1"
          .. " && git checkout -q main && echo b >> f && git commit -qam c2"
      )
      vim.cmd.cd(dir .. "/")
      vim.cmd("edit g")
      vim.cmd("Kiln log side kind=replace")
      h.wait(function()
        return (h.lines()[4] or ""):find(" c1$") ~= nil
      end, "side log")
      h.eq("Log: side", h.lines()[1])
      assert(h.lines()[3]:find(" side1$"), h.lines()[3])
      -- "%" is the file that was current; only commits touching it are listed.
      vim.cmd("Kiln log --all -- #")
      h.wait(function()
        return h.lines()[1] == "Log: --all -- g"
      end, "path log")
      h.wait(function()
        return (h.lines()[4] or ""):find(" c1$") ~= nil and h.lines()[5] == nil
      end, "path commits")
      vim.cmd("Kiln log nope")
      h.wait(function()
        return (h.lines()[3] or ""):find("nope") ~= nil
      end, "error shown")
    end,
  },
  {
    "options of git log that change what it prints are refused",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm c1")
      vim.cmd.cd(dir)
      local opts = { "--oneline", "--format=%H", "--graph", "--reverse", "-p", "--skip=1" }
      vim.list_extend(opts, { "--output=out", "--log-size", "--show-linear-break" })
      vim.list_extend(opts, { "--show-linear-break=x", "--line-prefix=x", "--encoding=UTF-16" })
      for _, opt in ipairs(opts) do
        local msgs, restore = h.capture_notify()
        vim.cmd("Kiln log " .. opt)
        restore()
        h.eq({
          ("kiln: the log view does not take %s, which changes what git log prints"):format(opt),
        }, msgs)
      end
      h.eq(0, vim.fn.filereadable(dir .. "/out"))
    end,
  },
  {
    "options of git log that add to what it prints are undone",
    function()
      local dir = h.repo(
        "printf 'a\\nb\\n' > f && git add f && git commit -qm c1 && git tag v1"
          .. " && echo c >> f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      local c1 = vim.trim(h.sh(dir, "git rev-parse HEAD~"))
      for _, opt in ipairs({
        "--summary",
        "--dirstat",
        "--patch-with-stat",
        "--decorate=short",
        "-L1,2:f",
      }) do
        vim.cmd("Kiln log " .. opt)
        h.wait(function()
          return h.lines()[1] == "Log: " .. opt
        end, opt)
        local l = vim.fn.search(" c1$")
        assert(h.lines()[l]:find("^%x+ %(tag: v1%) c1$"), h.lines()[l])
        vim.api.nvim_feedkeys('"ayc', "mx", false)
        h.eq(c1, vim.fn.getreg("a"), opt)
      end
    end,
  },
  {
    "the commits listed with options of git log have the hashes git gives them",
    function()
      local dir = h.repo(
        "printf 'a\\nb\\n' > f && git add f && git commit -qm c1 && git branch side"
          .. " && echo c >> f && git commit -qam c2 && git switch -q side"
          .. " && git commit -q --allow-empty -m s1 && git switch -q main"
          .. " && git merge -q --no-ff -m merged side"
      )
      vim.cmd.cd(dir)
      for _, opt in ipairs({
        "--all",
        "--author=t",
        "--first-parent",
        "--no-merges",
        "--topo-order",
        "--parents",
        "--children",
        "--boundary",
        "--cherry-mark",
        "--abbrev-commit",
        "--no-color",
        "--color=always",
        "--notes",
        "--date=raw",
        "--relative-date",
        "--summary",
        "--cc",
        "-L1,2:f",
      }) do
        vim.cmd("Kiln log " .. opt)
        h.wait(function()
          return h.lines()[1] == "Log: " .. opt
        end, opt)
        h.settle()
        local want = vim.split(
          vim.trim(
            h.sh(dir, "git log -s --no-color --format=%H " .. opt .. " | grep -oE '[0-9a-f]{40}'")
          ),
          "\n"
        )
        local got = vim.tbl_map(function(c)
          return c.hash
        end, require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).commits)
        h.eq(want, got, opt)
      end
    end,
  },
  {
    "a revision named like a kind is a revision; kind= picks the window",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1"
          .. " && git branch tab && echo b >> f && git commit -qam c2"
      )
      vim.cmd.cd(dir .. "/")
      local tabs = #vim.api.nvim_list_tabpages()
      vim.cmd("Kiln log tab kind=replace")
      h.wait(function()
        return (h.lines()[3] or ""):find(" c1$") ~= nil
      end, "log of the tab branch")
      h.eq("Log: tab", h.lines()[1])
      h.eq(tabs, #vim.api.nvim_list_tabpages())
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln kind=nope")
      restore()
      assert(msgs[1]:find('unknown kind "nope"'), msgs[1])
    end,
  },
  {
    "g/ lists only the commits whose message matches, and nothing lists all again",
    function()
      local dir = h.repo(
        "for s in 'Add parser' 'Fix typo' 'add tests'; do git commit -q --allow-empty -m \"$s\"; done"
      )
      vim.cmd.cd(dir .. "/")
      vim.cmd("Kiln log kind=replace")
      h.wait(function()
        return (h.lines()[5] or ""):find(" Add parser$") ~= nil
      end, "log")
      local orig = vim.ui.input
      local answer
      vim.ui.input = function(_, cb)
        cb(answer)
      end
      local ok, err = pcall(function()
        answer = "^add"
        vim.cmd("normal g/")
        h.wait(function()
          return h.lines()[2] == "Search: ^add  (g/ with nothing lists every commit)"
            and (h.lines()[5] or ""):find(" Add parser$") ~= nil
        end, "searched")
        assert(h.lines()[4]:find(" add tests$"), h.lines()[4])
        h.eq(5, #h.lines())
        answer = ""
        vim.cmd("normal g/")
        h.wait(function()
          return h.lines()[2] == "" and #h.lines() == 5
        end, "every commit")
      end)
      vim.ui.input = orig
      assert(ok, err)
    end,
  },
  {
    "g/ narrows a log already limited by --grep, and --glob leaves the stash out",
    function()
      local dir = h.repo(
        "for s in 'Add parser' 'Fix typo' 'add tests'; do git commit -q --allow-empty -m \"$s\"; done"
          .. " && echo x > x && git add x && git stash -q"
      )
      vim.cmd.cd(dir .. "/")
      vim.cmd("Kiln log --glob=refs/* --grep=add -i kind=replace")
      h.wait(function()
        return (h.lines()[4] or ""):find(" Add parser$") ~= nil
      end, "log")
      -- Only the commits of the branch: no commit of the stash entry.
      h.eq(4, #h.lines())
      local orig = vim.ui.input
      vim.ui.input = function(_, cb)
        cb("test")
      end
      local ok, err = pcall(function()
        vim.cmd("normal g/")
        h.wait(function()
          return h.lines()[2]:find("^Search: test") ~= nil and #h.lines() == 4
        end, "searched")
        assert(h.lines()[4]:find(" add tests$"), h.lines()[4])
      end)
      vim.ui.input = orig
      assert(ok, ok or (err .. "\n" .. table.concat(h.lines(), "\n")))
    end,
  },
  {
    "completes kind= and its values",
    function()
      local complete = require("kiln.command").complete
      local items = complete("", "Kiln ")
      assert(vim.list_contains(items, "kind="), vim.inspect(items))
      assert(not vim.list_contains(items, "tab"), vim.inspect(items))
      h.eq({ "kind=float" }, complete("kind=f", "Kiln log kind=f"))
      -- The log takes paths after --; the diff view takes a range only.
      assert(vim.list_contains(complete("", "Kiln log "), "--"))
      assert(not vim.list_contains(complete("", "Kiln diff "), "--"))
      assert(vim.list_contains(complete("l", "Kiln kind=tab l"), "log"))
      assert(vim.list_contains(complete("", "Kiln kind=tab diff "), "HEAD"))
      h.eq({ "main...HEAD" }, complete("main...H", "Kiln diff main...H"))
      h.eq({ "HEAD~1..HEAD" }, complete("HEAD~1..H", "Kiln diff HEAD~1..H"))
    end,
  },
  {
    "the Commit line is shown only when the committer or the date differs",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm same"
          .. " && echo b >> f && GIT_COMMITTER_NAME=other git commit -qam differs"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[4] or ""):find(" same$") ~= nil
      end, "log")
      vim.cmd("normal 3G>")
      h.wait(function()
        return (h.lines()[5] or ""):find("^  Commit:  other ") ~= nil
      end, "committer shown")
      vim.cmd("normal <")
      vim.api.nvim_win_set_cursor(0, { h.lines()[4]:find(" same$") and 4 or 3, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return (h.lines()[5] or ""):find("^  Author:  ") ~= nil
      end, "expanded")
      h.eq("", h.lines()[6])
    end,
  },
  {
    "expanding and collapsing keep the cursor column and its place on the screen",
    function()
      local dir =
        h.repo('for i in $(seq 1 60); do git commit -q --allow-empty -m "commit $i"; done')
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return #h.lines() > 60
      end, "log listed")
      vim.fn.winrestview({ lnum = 30, col = 10, curswant = 10, topline = 20 })
      vim.cmd("normal >")
      h.wait(function()
        return (h.lines()[31] or ""):find("^  Author:") ~= nil
      end, "commit expanded")
      local view = vim.fn.winsaveview()
      h.eq({ 30, 10, 20 }, { view.lnum, view.col, view.topline })
      vim.cmd("normal <")
      view = vim.fn.winsaveview()
      h.eq({ 30, 10, 20 }, { view.lnum, view.col, view.topline })
    end,
  },
  {
    "open_tab opens a file of a commit in a new tab",
    function()
      local dir = h.repo("echo 1 > f && git add f && git commit -qm c1")
      require("kiln").setup({ mappings = { log = { ["<C-t>"] = "open_tab" } } })
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[3] or ""):find(" c1$") ~= nil
      end, "log listed")
      vim.cmd("normal 3G>")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "  A f")
      end, "commit expanded")
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), "  A f") + 1, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<C-t>"), "mx", false)
      h.wait(function()
        return #vim.api.nvim_list_tabpages() == 2
      end, "tab opened")
      h.eq({ "1" }, h.lines())
      vim.cmd("tabclose")
      require("kiln").setup({})
    end,
  },
}
