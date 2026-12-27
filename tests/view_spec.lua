local h = require("helpers")

local function open_status(dir)
  vim.cmd.cd(dir)
  require("kiln").open({ view = "status", kind = "replace" })
  h.wait(function()
    return (h.lines()[1] or ""):find("^Head:") ~= nil
  end, "status drawn")
end

return {
  {
    "gq on a view opened in a tab goes back to the tab page it was opened from",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      vim.cmd.cd(dir)
      vim.cmd("silent! tabonly")
      vim.cmd("tabnew")
      vim.cmd("tabnew")
      vim.cmd("tabfirst")
      local first = vim.api.nvim_get_current_tabpage()
      -- A view switched to in its window, by a key or by :Kiln, goes back to
      -- the same tab page.
      for _, switch in ipairs({ "normal gl", "Kiln log kind=replace" }) do
        -- tab split puts the view right after the first tab page.
        require("kiln").open({ view = "status", kind = "tab" })
        h.wait(function()
          return (h.lines()[1] or ""):find("^Head:") ~= nil
        end, "status drawn")
        vim.cmd(switch)
        h.eq("kilnlog", vim.bo.filetype, switch)
        vim.cmd("normal gq")
        h.eq(first, vim.api.nvim_get_current_tabpage(), switch)
        h.eq(3, #vim.api.nvim_list_tabpages(), switch)
      end
      vim.cmd("silent! tabonly")
    end,
  },
  {
    "a view opened in the previous window closes that window, as :quit does",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd.cd(dir)
      vim.cmd("edit a")
      local other = vim.api.nvim_get_current_win()
      vim.cmd("new")
      require("kiln").open({ view = "status", kind = "previous" })
      h.eq(other, vim.api.nvim_get_current_win())
      h.wait(function()
        return (h.lines()[1] or ""):find("^Head:") ~= nil
      end, "status drawn")
      vim.cmd("normal gq")
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
      h.eq(false, vim.api.nvim_win_is_valid(other))
    end,
  },
  {
    "a view opened in the previous window with none usable closes its split",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "previous" })
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      h.wait(function()
        return (h.lines()[1] or ""):find("^Head:") ~= nil
      end, "status drawn")
      vim.cmd("normal gq")
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
    end,
  },
  {
    "gq in the last window quits Neovim, as :quit does, also with a floating window open",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
      for _, float in ipairs({ false, true }) do
        local script = ([[
          vim.opt.runtimepath:prepend(%q)
          vim.cmd.runtime("plugin/kiln.lua")
          require("kiln").open({ view = "status", kind = "replace" })
          vim.wait(5000, function()
            return (vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""):find("^Head:") ~= nil
          end, 10)
          if %s then
            local opts = { relative = "editor", row = 0, col = 0, width = 10, height = 1 }
            vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, opts)
          end
          vim.cmd("normal gq")
          vim.wait(5000, function() return false end)
          os.exit(1)
        ]]):format(root, tostring(float))
        local file = vim.fn.tempname() .. ".lua"
        vim.fn.writefile(vim.split(script, "\n"), file)
        local res = vim
          .system({ vim.v.progpath, "--headless", "--clean", "-c", "luafile " .. file }, { cwd = dir })
          :wait(10000)
        h.eq(0, res.code, float and "with a float" or "without a float")
      end
    end,
  },
  {
    "closing a buffer in the last window shows an empty one, also with a floating window open",
    function()
      vim.cmd("silent! only")
      vim.cmd("silent! tabonly")
      vim.cmd("enew")
      local buf = vim.api.nvim_get_current_buf()
      -- Named, since :enew reuses an empty buffer without a name.
      vim.bo[buf].buftype = "nofile"
      vim.api.nvim_buf_set_name(buf, "kiln-test-close")
      local opts = { relative = "editor", row = 0, col = 0, width = 10, height = 1 }
      local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, opts)
      require("kiln.ui").close_buf(buf)
      vim.api.nvim_win_close(float, true)
      h.eq(1, #vim.api.nvim_list_wins())
      assert(vim.api.nvim_get_current_buf() ~= buf, "the buffer is still shown")
    end,
  },
  {
    "a view deleted with :bdelete opens again as a working view",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd("enew")
      open_status(dir)
      vim.cmd("bdelete")
      open_status(dir)
      h.eq(1, #vim.fn.win_findbuf(vim.api.nvim_get_current_buf()))
      assert(vim.fn.maparg("g?", "n", false, true).lhs, "no mappings in the view")
    end,
  },
  {
    ":Kiln in a view, commit buffer or edit buffer works on its repository",
    function()
      local cwd = h.repo("git commit -q --allow-empty -m cwd")
      local other = h.repo("echo a > a && git add a && git commit -qm other && echo b > a")
      local root = vim.fs.normalize(vim.uv.fs_realpath(other) or other)
      vim.cmd.cd(cwd)
      vim.cmd("enew")
      require("kiln").open({ view = "status", root = other, kind = "replace" })
      h.wait(function()
        return (h.lines()[1] or ""):find("^Head:") ~= nil
      end, "status of the other repository")
      -- From the view.
      vim.cmd("Kiln log kind=replace")
      h.eq("kiln://log/" .. root, vim.api.nvim_buf_get_name(0))
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        vim.cmd([[Kiln git commit -q --allow-empty -m "from the view"]])
        h.wait(function()
          return #msgs > 0
        end, "commit from the view")
        h.eq("from the view\n", h.sh(other, "git log -1 --format=%s"))
        -- From the edit buffer of :Kiln git.
        vim.cmd("Kiln git commit --allow-empty")
        local edit
        h.wait(function()
          edit = vim.fn.bufnr("^kiln://edit/")
          return edit > 0
        end, "edit buffer")
        vim.api.nvim_set_current_buf(edit)
        vim.cmd("Kiln branch kind=split")
        h.eq("kiln://branch/" .. root, vim.api.nvim_buf_get_name(0))
        vim.api.nvim_buf_delete(edit, { force = true })
        h.wait(function()
          return #msgs > 1
        end, "edit aborted")
      end)
      restore()
      assert(ok, tostring(err))
      -- From the commit buffer.
      h.sh(other, "git add a")
      require("kiln").open({ view = "commit", root = other, kind = "replace" })
      h.wait(function()
        return vim.api.nvim_buf_get_name(0):find("COMMIT_EDITMSG$") ~= nil
      end, "commit buffer")
      vim.cmd("Kiln status kind=split")
      h.eq("kiln://status/" .. root, vim.api.nvim_buf_get_name(0))
    end,
  },
  {
    "a view opens over the empty buffer a restored session left with its name",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd("enew")
      open_status(dir)
      local session = vim.fn.tempname()
      vim.cmd("mksession " .. vim.fn.fnameescape(session))
      vim.cmd("silent! %bwipeout!")
      -- Without the cleanup kiln does when a session is loaded.
      vim.o.eventignore = "SessionLoadPost"
      vim.cmd("silent source " .. vim.fn.fnameescape(session))
      vim.o.eventignore = ""
      local leftover = vim.fn.bufnr("^kiln://status/")
      assert(leftover > 0, "the session has no buffer of the view")
      local win = vim.fn.win_findbuf(leftover)[1]
      assert(win, "the session shows no buffer of the view")
      open_status(dir)
      assert(vim.fn.maparg("g?", "n", false, true).lhs, "no mappings in the view")
      h.eq(false, vim.api.nvim_buf_is_valid(leftover))
      -- The view takes the window of the leftover buffer.
      h.eq(win, vim.api.nvim_get_current_win())
    end,
  },
  {
    "loading a session drops the windows it saved of the views",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd.cd(dir)
      vim.cmd("silent! tabonly")
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "tab" })
      h.wait(function()
        return (h.lines()[1] or ""):find("^Head:") ~= nil
      end, "status drawn")
      vim.cmd("vsplit")
      require("kiln").open({ view = "log", kind = "replace" })
      h.eq(2, #vim.api.nvim_list_tabpages())
      local session = vim.fn.tempname()
      vim.cmd("mksession " .. vim.fn.fnameescape(session))
      vim.cmd("silent! %bwipeout!")
      vim.cmd("silent source " .. vim.fn.fnameescape(session))
      h.wait(function()
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(buf):find("^kiln://") then
            return false
          end
        end
        return true
      end, "no buffer of kiln left")
      h.eq(1, #vim.api.nvim_list_tabpages())
    end,
  },
  {
    "unstaging in a status that fits in the window keeps its first line in sight",
    function()
      local dir = h.repo(
        "for f in a b c d; do echo 1 > $f; done && git add . && git commit -qm init"
          .. " && for f in a b c d; do echo 2 > $f; done && git add ."
      )
      vim.cmd("enew")
      open_status(dir)
      h.wait(function()
        return vim.list_contains(h.lines(), "M a")
      end, "staged files")
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), "M a") + 1, 0 })
      for _, left in ipairs({ "b\nc\nd", "c\nd" }) do
        vim.cmd("normal u")
        h.settle()
        h.eq(left, vim.trim(h.sh(dir, "git diff --cached --name-only")), "unstaged")
        h.settle()
      end
      vim.cmd("redraw")
      h.eq(1, vim.fn.winsaveview().topline)
    end,
  },
  {
    "a view that gets shorter while scrolled to its end keeps the window filled",
    function()
      local dir =
        h.repo('for i in $(seq 1 60); do git commit -q --allow-empty -m "commit $i"; done')
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return #h.lines() > 60
      end, "log listed")
      local last = #h.lines()
      vim.cmd("normal G>")
      h.wait(function()
        return #h.lines() > last
      end, "commit expanded")
      vim.cmd("normal G")
      vim.cmd("normal <")
      vim.cmd("redraw")
      h.eq(last, vim.fn.line("w$"))
      h.eq(last - vim.api.nvim_win_get_height(0) + 1, vim.fn.line("w0"))
    end,
  },
  {
    "the jumps in a view stay on their lines when it is drawn again",
    function()
      local dir = h.repo(
        "for f in a b c d e f; do echo 1 > $f; done && git add . && git commit -qm init"
          .. " && for f in a b c d e f; do echo 2 > $f; done"
      )
      vim.cmd("enew")
      open_status(dir)
      h.settle()
      local function at(line)
        local l = vim.fn.index(h.lines(), line) + 1
        assert(l > 0, line)
        return l
      end
      -- The lines the jumps in the view are on, from the oldest one.
      local function jumps()
        local lines = {}
        for _, j in ipairs(vim.fn.getjumplist()[1]) do
          if j.bufnr == vim.api.nvim_get_current_buf() then
            table.insert(lines, h.lines()[j.lnum] or "")
          end
        end
        return lines
      end
      local function jump_from(...)
        vim.cmd("clearjumps")
        for _, line in ipairs({ ... }) do
          vim.api.nvim_win_set_cursor(0, { at(line), 0 })
          vim.cmd("normal! m'")
        end
      end

      jump_from("M c", "M e")
      vim.api.nvim_win_set_cursor(0, { at("M a"), 0 })
      vim.cmd("normal s")
      h.settle()
      h.eq("a", vim.trim(h.sh(dir, "git diff --cached --name-only")))
      h.eq({ "M c", "M e" }, jumps(), "stage")

      vim.api.nvim_win_set_cursor(0, { at("M b"), 0 })
      vim.cmd("normal >")
      h.settle()
      assert(vim.list_contains(h.lines(), "  +2"), "expanded")
      h.eq({ "M c", "M e" }, jumps(), "expand")
      vim.cmd("normal <")
      h.settle()
      h.eq({ "M c", "M e" }, jumps(), "collapse")

      jump_from("Unstaged (5)", "M c", "M e")
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      -- A line with a jump goes away, and the count of the heading changes.
      h.sh(dir, "git checkout -q -- c")
      vim.cmd("doautocmd FocusGained")
      h.wait(function()
        return not vim.list_contains(h.lines(), "M c")
      end, "c left the view")
      h.settle()
      assert(vim.list_contains(jumps(), "Unstaged (4)"), "the jump to the heading is kept")
      assert(vim.list_contains(jumps(), "M e"), "the jump to e is kept")
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      vim.cmd([[execute "normal! 9\<C-o>"]])

      require("kiln").open({ view = "log", kind = "replace" })
      h.settle()
      local init = h.lines()[vim.fn.search(" init$", "w")]
      jump_from(init)
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      h.eq({ init }, jumps())
      -- The commit loses the name of the branch, and stays the same line.
      h.sh(dir, "git commit -qm second")
      vim.cmd("doautocmd FocusGained")
      h.wait(function()
        return vim.fn.match(h.lines(), " second$") >= 0
      end, "commit listed")
      h.settle()
      local hash = vim.trim(h.sh(dir, "git rev-parse --short HEAD~"))
      h.eq({ hash .. " init" }, jumps(), "commit")
    end,
  },
  {
    "CTRL-O goes back through logs, diffs and files as they were",
    function()
      local dir = h.repo(
        "seq 1 5 > f && echo g > g && git add . && git commit -qm c1 && git tag v1"
          .. " && echo 6 >> f && git commit -qam c2 && echo g2 > g && git commit -qam c3"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("clearjumps")
      local function open(cmd)
        vim.cmd(cmd)
        h.settle()
      end
      local function at(pat)
        local l = vim.fn.match(h.lines(), pat) + 1
        assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
        vim.api.nvim_win_set_cursor(0, { l, 0 })
      end
      local function press(keys)
        vim.cmd(('execute "normal %s"'):format(keys))
        h.settle()
      end
      local function state()
        return { h.lines(), vim.api.nvim_get_current_line(), vim.api.nvim_buf_get_name(0) }
      end
      local win = vim.api.nvim_get_current_win()

      open("Kiln log kind=replace")
      at(" c2$")
      press(">")
      at("^  M f$")
      press(">")
      at("^    +6$")
      local log = state()
      open("Kiln log -- f")
      h.eq("Log: HEAD -- f", h.lines()[1])
      at(" c1$")
      local file_log = state()
      open("Kiln diff v1..HEAD kind=replace")
      at("^M f ")
      press(">")
      at(" c2$")
      local range = state()
      -- The commit of the range, in the diff view.
      press("\\<CR>")
      assert(h.lines()[1]:find("^Diff: %x+%^%.%.%x+$"), h.lines()[1])
      at("^M f ")
      local commit = state()
      h.eq(win, vim.api.nvim_get_current_win())
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
      for i, want in ipairs({ range, file_log, log }) do
        press("\\<C-o>")
        h.eq(want, state(), "back " .. i)
      end
      -- With a count, since :normal drops the white space it starts with.
      for i, want in ipairs({ file_log, range, commit }) do
        press("1\\<C-i>")
        h.eq(want, state(), "forward " .. i)
      end
      -- The repository changes while the others are hidden: they show the new
      -- commit, and the cursor is still on its line.
      h.sh(dir, "echo 7 >> f && git commit -qam c4")
      vim.cmd("doautocmd FocusGained")
      h.settle()
      for i, want in ipairs({ range, file_log, log }) do
        press("\\<C-o>")
        h.wait(function()
          return vim.fn.match(h.lines(), " c4$") >= 0
        end, "refreshed " .. i)
        h.settle()
        h.eq({ want[2], want[3] }, { select(2, unpack(state())) }, "back after a commit " .. i)
      end
      assert(vim.list_contains(h.lines(), "    +6"), "still expanded")
    end,
  },
  {
    "a hidden log keeps what is expanded and the cursor through a rewrite",
    function()
      local dir = h.repo(
        "echo 1 > f && git add . && git commit -qm c1 && echo 2 > f && git commit -qam c2"
          .. " && echo 3 > f && git commit -qam c3"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln log kind=replace")
      h.settle()
      for _, pat in ipairs({ " c2$", "^  M f$" }) do
        vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), pat) + 1, 0 })
        vim.cmd("normal >")
        h.settle()
      end
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^    +2$") + 1, 0 })
      local lines, lnum = h.lines(), vim.fn.line(".")
      vim.cmd("Kiln log -- f")
      h.settle()
      -- The hashes change twice before the log is shown again.
      local repo = require("kiln.repo").get(dir)
      for i = 1, 2 do
        local old = vim.trim(h.sh(dir, "git rev-parse HEAD~"))
        h.sh(
          dir,
          ("git reset -q --hard HEAD~ && GIT_COMMITTER_DATE='2030-01-0%dT00:00:00Z'"):format(i)
            .. " git commit -q --amend --no-edit && echo 3 > f && git commit -qam c3"
        )
        repo:carry({ [old] = vim.trim(h.sh(dir, "git rev-parse HEAD~")) })
        repo:refresh_views()
        h.settle()
      end
      vim.cmd([[execute "normal \<C-o>"]])
      h.settle()
      h.eq("Log: HEAD", h.lines()[1])
      h.eq("    +2", vim.api.nvim_get_current_line())
      -- The committer date shows now that it differs from that of the author.
      h.eq(lnum + 1, vim.fn.line("."))
      h.eq(#lines + 1, #h.lines())
    end,
  },
  {
    "a log or diff with other arguments opens in the window that shows one",
    function()
      local dir =
        h.repo("echo a > f && git add . && git commit -qm c1 && echo b > f && git commit -qam c2")
      vim.cmd.cd(dir)
      vim.cmd("silent! only | enew")
      local base = vim.api.nvim_get_current_win()
      -- None is shown: `kind` applies.
      vim.cmd("Kiln log kind=split")
      h.settle()
      local win = vim.api.nvim_get_current_win()
      assert(win ~= base)
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      local buf = vim.api.nvim_get_current_buf()
      -- Another log: in its window, whatever `kind` says, from any window.
      vim.api.nvim_set_current_win(base)
      vim.cmd("Kiln log kind=vsplit -- f")
      h.settle()
      h.eq(win, vim.api.nvim_get_current_win())
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      h.eq("Log: HEAD -- f", h.lines()[1])
      -- The same arguments: the same buffer, and its window when it is shown.
      vim.cmd("Kiln log kind=vsplit")
      h.settle()
      h.eq({ win, buf }, { vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf() })
      vim.api.nvim_set_current_win(base)
      vim.cmd("Kiln log kind=vsplit")
      h.settle()
      h.eq({ win, buf }, { vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf() })
      -- A diff is no log, and opens a window of its own.
      vim.cmd("Kiln diff HEAD~..HEAD kind=split")
      h.settle()
      h.eq(3, #vim.api.nvim_tabpage_list_wins(0))
      vim.cmd("only")
    end,
  },
  {
    "logs of paths that read alike are different logs",
    function()
      local view = require("kiln.view")
      local seen = {}
      for _, words in ipairs({
        { "a b" },
        { "a", "b" },
        { '"a b"' },
        { "a\nb" },
        { "a\\nb" },
        { "" },
        {},
      }) do
        local text = view.args_text(words)
        assert(not seen[text], text)
        seen[text] = true
      end
      local dir = h.repo("echo a > f && git add . && git commit -qm c1")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      -- Longer than the name of a buffer can be, and different at the end.
      local bufs = {}
      for _, last in ipairs({ "f", "g" }) do
        local paths = {}
        for i = 1, 600 do
          table.insert(paths, "some/long/path" .. i)
        end
        table.insert(paths, last)
        require("kiln").open({ view = "log", kind = "replace", paths = paths })
        h.settle()
        table.insert(bufs, vim.api.nvim_get_current_buf())
        h.eq(last == "f", vim.fn.match(h.lines(), " c1$") >= 0, last)
      end
      assert(bufs[1] ~= bufs[2])
    end,
  },
  {
    "i, ]c and [c scroll to show the hunk whole",
    function()
      local dir = h.repo(
        "for i in 1 2 3 4 5 6; do echo x > a$i; done; seq 1 90 > f && git add . && git commit -qm c1"
          -- A hunk of 8 lines, one of 27 lines and one of 8 lines.
          .. " && perl -pi -e 's/^10$/ten/; $_ = qq(b$_) if $. >= 40 && $. < 50; s/^80$/eighty/' f"
          .. " && for i in 1 2 3 4 5 6; do echo y > a$i; done"
      )
      vim.cmd.cd(dir)
      ---Whether the hunk of the cursor line starts there, and the first and
      ---last lines of it and of the window.
      local function state()
        local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        local lnum = vim.fn.line(".")
        local first, last = view:hunk_lines(lnum)
        h.eq(lnum, first, "at the header")
        vim.cmd("redraw")
        h.eq(lnum, vim.fn.line("."), "still at the header")
        return first, last, vim.fn.line("w0"), vim.fn.line("w$")
      end
      for _, wrap in ipairs({ false, true }) do
        for _, scrolloff in ipairs({ 0, 3 }) do
          local case = ("wrap=%s scrolloff=%d"):format(wrap, scrolloff)
          vim.cmd("silent! only | silent! %bwipeout!")
          vim.cmd("Kiln status kind=split")
          vim.cmd("resize 14")
          vim.wo.wrap = wrap
          vim.wo.scrolloff = scrolloff
          h.settle()
          -- The file is at the end of the window.
          vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^M f$") + 1, 0 })
          vim.cmd("normal i")
          h.settle()
          local first, last, top, bottom = state()
          assert(top <= first and last <= bottom, case .. ": opened, " .. vim.inspect({ state() }))
          -- No further than it takes.
          if scrolloff == 0 then
            h.eq(last, bottom, case)
          end
          -- Higher than the window: from its top.
          vim.cmd("normal ]c")
          first, last, top, bottom = state()
          assert(last > bottom, case)
          h.eq(first - scrolloff, top, case)
          vim.cmd("normal ]c")
          first, last, top, bottom = state()
          assert(top <= first and last <= bottom, case .. ": next")
          vim.cmd("normal 2[c")
          first, last, top, bottom = state()
          assert(top <= first and last <= bottom, case .. ": previous")
          -- Already whole in the window: nothing moves.
          vim.cmd("normal! j")
          vim.cmd("normal [c")
          h.eq(top, select(3, state()), case)
        end
      end
      vim.cmd("silent! only")
    end,
  },
  {
    "a hunk with lines that wrap and a conflict are shown whole",
    function()
      local dir = h.repo(
        "seq 1 30 > f && git add . && git commit -qm c1 && git switch -qc side"
          .. " && perl -pi -e 's/^20$/theirs/' f && git commit -qam s1 && git switch -q main"
          .. " && perl -pi -e 's/^20$/ours/' f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      local function last_shown()
        vim.cmd("redraw")
        local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        local first, last = view:hunk_lines(vim.fn.line("."))
        assert(first == vim.fn.line(".") and first >= vim.fn.line("w0"))
        return last <= vim.fn.line("w$")
      end
      h.sh(dir, [[perl -pi -e 's/^10$/"ten " x 60/e' f]])
      vim.cmd("silent! only | silent! %bwipeout!")
      vim.cmd("Kiln status kind=split")
      vim.cmd("resize 14")
      vim.wo.wrap = true
      h.settle()
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^M f$") + 1, 0 })
      vim.cmd("normal i")
      h.settle()
      assert(last_shown(), "wrapped")

      h.sh(dir, "git checkout -q f && (git merge -q side >/dev/null || true)")
      vim.cmd("silent! only | silent! %bwipeout!")
      vim.cmd("Kiln status kind=split")
      vim.cmd("resize 8")
      h.settle()
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " f$") + 1, 0 })
      vim.cmd("normal i")
      h.settle()
      assert(vim.api.nvim_get_current_line():find("Conflict at line"))
      assert(last_shown(), "conflict")
      vim.cmd("silent! only")
    end,
  },
  {
    "a line is followed from the log to the blame and the worktree, and CTRL-O leads back",
    function()
      local dir = h.repo(
        "for i in a f z; do seq 1 20 > $i; done && git add . && git commit -qm c1 && git switch -qc side"
          .. " && for i in a f z; do perl -pi -e 's/^12$/twelve/' $i; done && git commit -qam s1"
          .. " && git switch -q main && echo x > other && git add other && git commit -qm c2"
          .. " && git merge -q --no-edit side && perl -pi -e 's/^/new\\n/ if $. == 1' f"
      )
      vim.cmd.cd(dir)
      vim.cmd("silent! only | silent! %bwipeout!")
      local function press(pat, keys)
        if pat then
          local l = vim.fn.match(h.lines(), pat) + 1
          assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
          vim.api.nvim_win_set_cursor(0, { l, 0 })
        end
        vim.cmd(('execute "normal %s"'):format(keys))
        h.settle()
      end
      vim.cmd("Kiln log --all kind=replace")
      h.settle()
      local win = vim.api.nvim_get_current_win()
      press(" s1$", ">")
      press("^  M f$", ">")
      press("^    +twelve$", "gl")
      h.eq("Log: HEAD -- f", h.lines()[1])
      press(" s1$", "\\<CR>")
      assert(vim.api.nvim_get_current_line():find("^M f "), "the file of the log is open")
      press("^  +twelve$", "ga")
      h.eq("kilnblame", vim.bo.filetype)
      h.eq(12, vim.fn.line("."))
      press(nil, "gq")
      press("^  +twelve$", "\\<S-CR>")
      h.eq(dir .. "/f", vim.api.nvim_buf_get_name(0))
      h.eq({ "twelve", 13 }, { vim.api.nvim_get_current_line(), vim.fn.line(".") })
      h.eq("", vim.bo.buftype)
      vim.api.nvim_set_current_win(win)
      -- The file that was blamed was in this window too.
      press(nil, "\\<C-o>")
      h.eq({ "f", 12 }, { vim.b.kiln_path, vim.fn.line(".") })
      press(nil, "\\<C-o>")
      h.eq("Log: HEAD -- f", h.lines()[1])
      assert(vim.api.nvim_get_current_line():find(" s1$"))
      press(nil, "\\<C-o>")
      h.eq({ "Log: --all", "    +twelve" }, { h.lines()[1], vim.api.nvim_get_current_line() })
      vim.cmd("silent! only")
    end,
  },
}
