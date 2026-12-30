local h = require("helpers")

local function capture()
  local msgs = {}
  local orig = vim.notify
  vim.notify = function(m)
    table.insert(msgs, m)
  end
  return msgs, function()
    vim.notify = orig
  end
end

---Put the cursor on the first line matching the vim regex `pat`, once there is one.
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

return {
  {
    "gd on the root commit shows what it added",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm root && echo b > b && git add b && git commit -qm second"
      )
      open(dir, { view = "log" })
      at(" root$")
      vim.cmd("normal gd")
      at("^A a ")
      local text = table.concat(h.lines(), "\n")
      assert(not text:find("fatal", 1, true), text)
      assert(not text:find("\nA b "), text)
      assert(text:find(" root\n") or text:find(" root$"), text)
    end,
  },
  {
    "parses ranges",
    function()
      local p = require("kiln.views.diff").parse_range
      h.eq({ left = "main", right = "HEAD", merge_base = true }, p("main...HEAD"))
      h.eq({ left = "a", right = "b", merge_base = false }, p("a..b"))
      h.eq({ left = "main", right = "HEAD", merge_base = true }, p("main"))
      h.eq({ left = "HEAD", right = "x", merge_base = true }, p("...x"))
    end,
  },
  {
    "a range that starts with - is refused, not given to git as an option",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c")
      local out = vim.fn.tempname()
      local msgs = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(msgs, m)
      end
      local ok, err = pcall(open, dir, { view = "diff", range = "--output=" .. out })
      vim.notify = orig
      assert(ok, err)
      h.eq({ "kiln: a range cannot start with -: --output=" .. out }, msgs)
      vim.wait(200)
      h.eq(nil, vim.uv.fs_stat(out))
    end,
  },
  {
    "shows the commits and files of a range and opens files at the diff line",
    function()
      local dir = h.repo(
        "printf '1\\n2\\n3\\n' > f && echo o > old && git add f old && git commit -qm base"
          .. " && git checkout -qb topic && printf '1\\n2\\nthree\\n' > f && git mv old new"
          .. " && git commit -qam t1 && git checkout -q main && echo m > m && git add m"
          .. " && git commit -qm m1"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "branch", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), "^  topic ") + 1
        return l > 0
      end, "branch view")
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.cmd("normal gd")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "Files (2)")
      end, "diff view")
      local lines = h.lines()
      assert(lines[1]:find("^Diff: HEAD%.%.%.topic  %(base %x+%)$"), lines[1])
      h.eq("Commits (1)", lines[3])
      assert(lines[4]:find(" t1$"), lines[4])
      assert(lines[5]:find("^  Author:  t "), lines[5])
      -- m1 is only on main, so m is not part of the range.
      -- Files tell how many lines they add and remove; a pure rename none.
      assert(lines[8]:find("^M f +%+1 %-1$"), lines[8])
      h.eq("R new (from old)", lines[9])
      vim.api.nvim_win_set_cursor(0, { 8, 0 })
      vim.cmd("normal >")
      lines = h.lines()
      h.eq("  -3", lines[12])
      h.eq("  +three", lines[13])
      vim.cmd("normal ]/")
      h.eq(14, vim.fn.line("."))
      -- <CR> on +three opens topic's f at line 3.
      vim.api.nvim_win_set_cursor(0, { 13, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
      h.wait(function()
        return vim.b.kiln_path == "f"
      end, "file opened")
      -- Named after the commit, which topic may leave.
      h.eq(vim.trim(h.sh(dir, "git rev-parse topic")), vim.b.kiln_rev)
      h.eq(3, vim.fn.line("."))
      h.eq("three", vim.fn.getline("."))
    end,
  },
  {
    "a file opened at a revision shows it from its own repository, as the revision is now",
    function()
      local commits = require("kiln.commits")
      local function show(dir)
        local owner =
          { repo = require("kiln.repo").get(dir), origin_win = vim.api.nvim_get_current_win() }
        local before = vim.api.nvim_get_current_buf()
        commits.show_file(owner, "topic", "f", 1, "replace")
        h.wait(function()
          return vim.api.nvim_get_current_buf() ~= before
        end, "file opened")
        return vim.api.nvim_buf_get_lines(0, 0, -1, false)
      end
      local setup = "git commit -q --allow-empty -m c && git checkout -qb topic"
      local a = h.repo(setup .. " && echo a > f && git add f && git commit -qm a")
      local b = h.repo(setup .. " && echo b > f && git add f && git commit -qm b")
      vim.cmd("enew")
      h.eq({ "a" }, show(a))
      vim.cmd("vsplit")
      h.eq({ "b" }, show(b))
      -- topic moves while its f is still shown.
      h.sh(a, "echo a2 > f && git commit -qam a2")
      vim.cmd("split")
      vim.cmd("enew")
      h.eq({ "a2" }, show(a))
      vim.cmd("only")
    end,
  },
  {
    "the files of a range are shown quoted as git quotes them",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && seq 1 3 > \"$(printf 'a\\nb')\""
          .. " && git add -A && git commit -qm c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln diff HEAD~..HEAD kind=replace")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "Files (1)")
      end, "diff")
      local l = vim.fn.match(h.lines(), '^A "a\\\\nb"  +3') + 1
      assert(l > 0, table.concat(h.lines(), "\n"))
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "  +3")
      end, "file diff")
    end,
  },
  {
    ":Kiln diff takes a two-dot range and reports bad ones",
    function()
      local dir =
        h.repo("git commit -q --allow-empty -m c1 && echo x > f && git add f && git commit -qm c2")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln diff HEAD~..HEAD kind=replace")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "Files (1)")
      end, "diff")
      h.eq("Diff: HEAD~..HEAD", h.lines()[1])
      vim.cmd("Kiln diff nope...HEAD kind=replace")
      h.wait(function()
        return (h.lines()[3] or ""):find("nope") ~= nil
      end, "error")
    end,
  },
  {
    "gd opens the commit or the selected commits, gD from them to HEAD",
    function()
      local dir = h.repo(
        "for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
          .. " && git remote add origin /nonexistent"
          .. " && git update-ref refs/remotes/origin/main HEAD~2 && git branch -q -u origin/main"
      )
      local short = function(rev)
        return vim.trim(h.sh(dir, "git rev-parse --short " .. rev))
      end
      local function expect(want)
        h.wait(function()
          return h.lines()[1] == want
        end, want)
      end
      open(dir, { view = "log" })
      at(" c3$")
      vim.cmd("normal Vjgd")
      at("^Diff: ")
      h.eq("Diff: " .. short("HEAD~") .. "^.." .. short("HEAD"), h.lines()[1])
      h.eq("Files (2)", h.lines()[vim.fn.match(h.lines(), "^Files") + 1])
      -- One commit is that commit alone.
      open(dir, { view = "log" })
      at(" c2$")
      vim.cmd("normal gd")
      expect("Diff: " .. short("HEAD~") .. "^.." .. short("HEAD~"))
      -- gD goes from the commit, included, to HEAD.
      open(dir, { view = "log" })
      at(" c2$")
      vim.cmd("normal gD")
      expect("Diff: " .. short("HEAD~") .. "^..HEAD")
      -- Away from a commit, gd and gD have nothing to start from.
      for _, key in ipairs({ "gd", "gD" }) do
        open(dir, { view = "status" })
        at("^Nothing to commit")
        local msgs, restore = capture()
        vim.cmd("normal " .. key)
        restore()
        assert(msgs[1] and msgs[1]:find("no commit under the cursor"), key)
      end
    end,
  },
  {
    "the only commit of a range shows its author and message, and its files once expanded",
    function()
      local dir = h.repo([[
d=2024-01-02T03:04:05Z
c() { GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d git commit -q --allow-empty "$@"; }
c -m c1 && echo a > a && git add a && c -m c2 -m 'Why it is so.' -m 'And more.' && c -m c3]])
      open(dir, { view = "diff", range = "HEAD~2..HEAD~" })
      at("^A a ")
      local short = vim.trim(h.sh(dir, "git rev-parse --short HEAD~"))
      local commit = {
        "Commits (1)",
        short .. " c2",
        "  Author:  t <t@example.invalid>  2024-01-02 03:04",
        "  ",
        "  Why it is so.",
        "  ",
        "  And more.",
      }
      ---The lines from the heading of the commits to the end of their section.
      local function section()
        local lines = h.lines()
        local first = vim.fn.match(lines, "^Commits")
        return vim.list_slice(lines, first + 1, vim.fn.match(lines, "^Files") - 1)
      end
      local function trimmed(lines)
        return vim.tbl_map(function(l)
          return (l:gsub("%s+$", ""))
        end, lines)
      end
      h.eq(trimmed(commit), trimmed(section()))
      at(" c2$")
      vim.cmd("normal =")
      h.settle()
      h.eq(trimmed(vim.list_extend(vim.list_slice(commit), { "", "  A a" })), trimmed(section()))
      vim.cmd("normal =")
      h.eq(trimmed(commit), trimmed(section()))
      -- The lines of the message stand for the commit.
      at("Why it is so")
      vim.cmd("normal yc")
      h.eq(vim.trim(h.sh(dir, "git rev-parse HEAD~")), vim.fn.getreg(vim.v.register))
      -- Of several commits, each shows its own once expanded.
      open(dir, { view = "diff", range = "HEAD~2..HEAD" })
      at("^A a ")
      h.eq({ "Commits (2)", h.lines()[4], short .. " c2" }, section())
    end,
  },
  {
    "a heading of commits opens the diff of them all, or their log",
    function()
      -- main and its upstream have parted, and so have main and topic.
      local dir = h.repo([[
c() { git add -A && git commit -qm "$1"; }
echo 0 > f && c base && git switch -qc theirs && echo t > t && c pulled
git switch -q main && git switch -qc topic && echo o > o && c topic1
git switch -q main && echo 1 > f && c one && echo 2 > f && c two
git remote add origin /nonexistent && git update-ref refs/remotes/origin/main theirs
git branch -q -u origin/main
echo x > untracked]])
      ---Press `key` on `pat` in a view, and give the first line of the view it opens.
      local function press(opts, pat, key)
        open(dir, opts)
        at(pat)
        vim.cmd("normal " .. vim.keycode(key))
        h.settle()
        return h.lines()[1]
      end
      local status, branch = { view = "status" }, { view = "branch" }
      for _, key in ipairs({ "<CR>", "gd" }) do
        local head = press(status, "^Unpushed", key)
        assert(vim.startswith(head, "Diff: origin/main...HEAD"), head)
        at("^M f ")
        h.eq(0, vim.fn.search("^A t ", "nw"))
        head = press(status, "^Unpulled", key)
        assert(vim.startswith(head, "Diff: HEAD...origin/main"), head)
        at("^A t ")
        h.eq(0, vim.fn.search("^M f ", "nw"))
      end
      local function subjects()
        local out = {}
        for _, l in ipairs(h.lines()) do
          table.insert(out, l:match("^%x+ .-(%w+)$"))
        end
        return out
      end
      h.eq("Log: origin/main..HEAD", press(status, "^Unpushed", "gl"))
      h.eq({ "two", "one" }, subjects())
      h.eq("Log: HEAD..origin/main", press(status, "^Unpulled", "gl"))
      h.eq({ "pulled" }, subjects())
      for _, key in ipairs({ "<CR>", "gl" }) do
        h.eq("Log: origin/main", press(status, "^Upstream", key))
        h.eq({ "pulled", "base" }, subjects())
        -- The diff view has no other diff to open.
        for _, pat in ipairs({ "^Diff", "^Commits" }) do
          h.eq(
            "Log: main~1..main",
            press({ view = "diff", range = "main~1...main" }, pat, key),
            pat .. key
          )
          h.eq({ "two" }, subjects())
        end
      end
      -- The two sides of a branch in the branch view.
      open(dir, branch)
      at("^  topic")
      vim.cmd("normal >")
      at("Only in HEAD")
      local head = press(branch, "Only in topic", "<CR>")
      assert(vim.startswith(head, "Diff: HEAD...topic"), head)
      at("^A o ")
      press(branch, "Only in HEAD", "gl")
      h.eq({ "two", "one" }, subjects())
      -- Other headings have nothing to open, and say so.
      local msgs, restore = capture()
      h.eq("kilnstatus", (press(status, "^Untracked", "<CR>") and vim.bo.filetype))
      restore()
      h.eq({ "kiln: nothing to open under the cursor" }, msgs)
    end,
  },
  {
    "the heading of the commits no remote has opens them without an upstream",
    function()
      local dir = h.repo([[
c() { git add -A && git commit -qm "$1"; }
echo 0 > f && c base && git remote add origin /nonexistent
git update-ref refs/remotes/origin/main HEAD && git switch -qc topic
echo 1 > f && c one && echo 2 > g && c two]])
      open(dir, { view = "status" })
      at("^Unpushed to \\*")
      vim.cmd("normal gd")
      at("^M f ")
      at("^A g ")
      local oldest = vim.trim(h.sh(dir, "git rev-parse --short HEAD~"))
      h.eq(("Diff: %s^..HEAD"):format(oldest), h.lines()[1])
      open(dir, { view = "status" })
      at("^Unpushed to \\*")
      vim.cmd("normal gl")
      at(" one$")
      h.eq(0, vim.fn.search(" base$", "nw"))
      -- A selection takes the commits in it, not the heading.
      open(dir, { view = "status" })
      at("^Unpushed to \\*")
      vim.cmd("normal Vjgd")
      at("^A g ")
      h.eq(0, vim.fn.search("^M f ", "nw"))
    end,
  },
  {
    "the Files heading expands and collapses every file and Commits folds",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c0 && echo a > a && echo b > b && git add a b"
          .. " && git commit -qm c1"
      )
      open(dir, { view = "diff", range = "HEAD~..HEAD" })
      at("^Files (2)$")
      vim.cmd("normal >")
      at("^  +a$")
      at("^  +b$")
      at("^Files (2)$")
      vim.cmd("normal <")
      h.wait(function()
        return vim.fn.match(h.lines(), "^  +") < 0
      end, "collapsed")
      at("^Commits (1)$")
      vim.cmd("normal <")
      h.wait(function()
        return vim.fn.match(h.lines(), " c1$") < 0
      end, "commits folded")
      vim.cmd("normal >")
      at(" c1$")
    end,
  },
  {
    "cp and cr apply parts of the range to the worktree, or their reverse",
    function()
      local dir = h.repo(
        "seq 1 20 > f && git add f && git commit -qm base && git checkout -qb topic"
          .. " && perl -pi -e 's/^2$/two/; s/^18$/eighteen/' f && echo n > n && git add n"
          .. " && git commit -qam t1 && git checkout -q main"
      )
      open(dir, { view = "diff", range = "main...topic" })
      at("^M f ")
      vim.cmd("normal >")
      at("^  +two$")
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal cp")
        h.wait(function()
          return table.concat(msgs, "\n"):find("applied f of main%.%.%.topic to the worktree")
            ~= nil
        end, "applied")
        h.eq("-2\n+two\n", h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"))
        -- A file line takes the whole file, also a new one.
        at("^A n ")
        vim.cmd("normal cp")
        h.settle()
        h.eq("n\n", h.sh(dir, "cat n"), "n applied")
        -- cr takes it back out.
        vim.cmd("normal cr")
        h.settle()
        h.eq("gone\n", h.sh(dir, "test -e n || echo gone"), "n reverted")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("main\n", h.sh(dir, "git branch --show-current"))
    end,
  },
  {
    "<CR> on a diff line of HEAD goes to where the line is in the worktree",
    function()
      local dir = h.repo(
        "seq 1 10 > f && git add f && git commit -qm base && perl -pi -e 's/^8$/eight/' f"
          .. " && git commit -qam c1 && perl -pi -e 'print \"new0\\n\" if $. == 1' f && perl -pi -e 's/^3$/x/' f"
      )
      open(dir, { view = "diff", range = "HEAD~..HEAD" })
      at("^M f ")
      vim.cmd("normal >")
      at("^  +eight$")
      vim.cmd("normal \r")
      h.wait(function()
        return vim.api.nvim_buf_get_name(0) == vim.fs.joinpath(dir, "f")
      end, "file opened")
      h.eq(9, vim.fn.line("."))
      h.eq("eight", vim.fn.getline("."))
    end,
  },
  {
    "u and x take commits out in the diff view, and point to cr on its files",
    function()
      local dir =
        h.repo("echo a > f && git add f && git commit -qm c1 && echo b >> f && git commit -qam c2")
      open(dir, { view = "diff", range = "HEAD~..HEAD" })
      at("^M f ")
      local msgs, restore = capture()
      vim.cmd("normal x")
      restore()
      assert(msgs[1]:find("cr reverts changes of the range"), msgs[1])
      at(" c2$")
      msgs, restore = capture()
      vim.cmd("normal u")
      h.wait(function()
        return #msgs > 0
      end, "taken out")
      restore()
      h.eq("c1\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq(" M f\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "gd from a file shows it open in the diff view, at the same line",
    function()
      local dir = h.repo(
        "seq 1 60 > a && seq 1 60 > f && seq 1 60 > z && echo x > gone && git add . && git commit -qm c1"
          .. " && for i in a f z; do perl -pi -e 's/^5$/five/; s/^50$/fifty/' $i; done"
          .. " && git rm -q gone && git commit -qam c2"
          .. " && perl -pi -e 's/^/new\\n/ if $. == 1' f && git commit -qam c3"
      )
      vim.cmd.cd(dir)
      local function press(pat, keys)
        local l = vim.fn.match(h.lines(), pat) + 1
        assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
        vim.api.nvim_win_set_cursor(0, { l, 0 })
        vim.cmd(('execute "normal %s"'):format(keys))
        h.settle()
      end
      ---The file the cursor is in and the cursor line, after opening the log
      ---`cmd` and pressing the keys on the lines matching each pattern.
      local function from(cmd, steps)
        vim.cmd("silent! %bwipeout!")
        vim.cmd("Kiln " .. cmd .. " kind=replace")
        h.settle()
        for _, s in ipairs(steps) do
          press(s[1], s[2])
        end
        h.eq("kilndiff", vim.bo.filetype)
        local n =
          require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).nodes[vim.fn.line(".")]
        return { n.diff and n.diff.path or "", vim.api.nvim_get_current_line() }
      end
      local c2, f = { " c2$", ">" }, { "^  M f$", ">" }
      h.eq({ "f", "  +fifty" }, from("log", { c2, f, { "^    +fifty$", "gd" } }))
      h.eq({ "f", "  -50" }, from("log", { c2, f, { "^    -50$", "gd" } }))
      h.eq({ "f", "   48" }, from("log", { c2, f, { "^     48$", "gd" } }))
      h.eq("f", from("log", { c2, { "^  M f$", "gd" } })[1])
      h.eq({ "gone", "  -x" }, from("log", { c2, { "^  D gone$", ">" }, { "^    -x$", "gd" } }))
      -- To HEAD, where the line may be another one: the file.
      local to_head = from("log", { c2, f, { "^    +fifty$", "gD" } })
      h.eq("f", to_head[1])
      assert(to_head[2]:find("^M f "), to_head[2])
      assert(vim.list_contains(h.lines(), "  +fifty"), "open")
      -- The commit of a log of one file.
      vim.cmd("silent! %bwipeout!")
      require("kiln").open({ view = "log", kind = "replace", paths = { "f" } })
      h.settle()
      press(" c2$", "\\<CR>")
      assert(vim.api.nvim_get_current_line():find("^M f "), vim.api.nvim_get_current_line())
      assert(vim.list_contains(h.lines(), "  +fifty"), "open")
      -- A path that is no file of the range, and a log of every file.
      vim.cmd("silent! %bwipeout!")
      require("kiln").open({ view = "log", kind = "replace", paths = { "." } })
      h.settle()
      press(" c2$", "\\<CR>")
      h.eq(1, vim.fn.line("."))
      h.eq(
        { "", "Diff: " },
        (function()
          local got = from("log", { { " c2$", "\\<CR>" } })
          return { got[1], got[2]:sub(1, 6) }
        end)()
      )
    end,
  },
}
