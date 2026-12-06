local h = require("helpers")
local gitcmd = require("kiln.gitcmd")

local function edit_buf()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):find("^kiln://edit/") then
      return b
    end
  end
end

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

---Run `fn` with an environment that asks git for its messages in German.
local function in_german(fn)
  local saved = { LC_ALL = vim.env.LC_ALL, LANGUAGE = vim.env.LANGUAGE }
  vim.env.LC_ALL = "en_US.UTF-8"
  vim.env.LANGUAGE = "de"
  local ok, err = pcall(fn)
  vim.env.LC_ALL = saved.LC_ALL
  vim.env.LANGUAGE = saved.LANGUAGE
  if not ok then
    error(err, 0)
  end
end

---The result of `git checkout missing`, run by gitcmd.run.
---@return kiln.GitResult
local function checkout_missing()
  local dir = h.repo("echo a > a && git add a && git commit -qm a")
  local res
  gitcmd.run(require("kiln.repo").get(dir), { "checkout", "missing" }, {
    on_exit = function(r)
      res = r
    end,
  })
  h.wait(function()
    return res ~= nil
  end, "git checkout")
  return res
end

return {
  {
    "a buffer of a file that a command changes shows the new content",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm c && echo b > f")
      vim.cmd.cd(dir)
      vim.cmd.edit("f")
      local buf = vim.api.nvim_get_current_buf()
      h.eq({ "b" }, h.lines(buf))
      vim.cmd("split | enew")
      local msgs, restore = capture()
      vim.cmd("Kiln git restore f")
      local ok, err = pcall(h.wait, function()
        return h.lines(buf)[1] == "a"
      end, "the buffer of f reloaded")
      restore()
      vim.cmd("only")
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
    end,
  },
  {
    ":Kiln git add -p ends without a terminal to ask on, changing nothing",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm c && echo b >> f")
      vim.cmd.cd(dir)
      local done
      require("kiln").git({ "add", "-p" }, {
        on_exit = function(res)
          done = res
        end,
      })
      h.wait(function()
        return done ~= nil
      end, "git add -p exited")
      h.eq(" M f\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "commands kiln runs print git's messages in English",
    function()
      in_german(function()
        h.eq(
          "error: pathspec 'missing' did not match any file(s) known to git",
          vim.trim(checkout_missing().stderr)
        )
      end)
    end,
  },
  {
    "commands run through :Kiln git keep the language of the user",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a")
      vim.cmd.cd(dir)
      in_german(function()
        -- Without a German translation of git, both are in English.
        local plain = vim.system({ "git", "checkout", "missing" }, { text = true }):wait()
        local msgs, restore = capture()
        vim.cmd("Kiln git checkout missing")
        h.wait(function()
          return #msgs > 0
        end, "notification")
        restore()
        h.eq("kiln: git checkout missing failed: " .. vim.trim(plain.stderr), msgs[1])
      end)
    end,
  },
  {
    "splits arguments like a shell",
    function()
      h.eq({ "commit", "-m", "two words" }, gitcmd.split_args([[commit -m "two words"]]))
      h.eq({ "a b", "c", 'd"e' }, gitcmd.split_args([['a b'  c d\"e]]))
      h.eq({}, gitcmd.split_args("   "))
      -- In double quotes, a backslash escapes only what a shell lets it.
      h.eq({ "--grep=a\\.b", 'x"y', "a\\nb" }, gitcmd.split_args([[--grep="a\.b" "x\"y" "a\nb"]]))
    end,
  },
  {
    "a stash made by the command is no conflicted autostash, and answers are not output",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a && echo b > a")
      vim.cmd.cd(dir)
      local msgs, restore = capture()
      vim.cmd([[Kiln git -c core.abbrev=9 stash push -q]])
      local ok, err = pcall(h.wait, function()
        return #msgs > 0
      end, "notification")
      -- The warning would come right after.
      vim.wait(200)
      restore()
      assert(ok, err)
      h.eq(1, #msgs, table.concat(msgs, "\n"))
      h.eq("1\n", h.sh(dir, "git stash list | wc -l | tr -d ' '"))
      -- rev-parse --verify -q of refs/stash before the stash said "none".
      local entries = require("kiln.output").entries(vim.fs.normalize(dir))
      for _, e in ipairs(entries) do
        assert(e.args[1] ~= "rev-parse", table.concat(e.args, " "))
      end
    end,
  },
  {
    "a command that cannot run still reports that it failed",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c")
      local repo = require("kiln.repo").get(vim.fs.normalize(dir))
      vim.fn.delete(dir, "rf")
      local msgs, restore = capture()
      local res
      gitcmd.run(repo, { "status" }, {
        on_exit = function(r)
          res = r
        end,
      })
      -- The error is reported too, after on_exit.
      local ok, err = pcall(h.wait, function()
        return res ~= nil and #msgs > 0
      end, "on_exit and the error")
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(-1, res.code)
    end,
  },
  {
    "require('kiln').git() calls on_exit with the result instead of notifying",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a")
      local msgs, restore = capture()
      local res
      require("kiln").git({ "log", "--format=%s" }, {
        root = dir,
        on_exit = function(r)
          res = r
        end,
      })
      local ok, err = pcall(h.wait, function()
        return res ~= nil
      end, "on_exit")
      vim.wait(100)
      restore()
      assert(ok, err)
      h.eq({ 0, "a\n" }, { res.code, res.stdout })
      h.eq({}, msgs)
    end,
  },
  {
    "runs a command with quoted arguments",
    function()
      local dir = h.repo("echo a > a && git add a")
      vim.cmd.cd(dir)
      local msgs, restore = capture()
      vim.cmd([[Kiln git commit -q -m "two words"]])
      h.wait(function()
        return #msgs > 0
      end, "notification")
      restore()
      h.eq("two words\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "git strips the comments of a commit message edited in a buffer",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm init && echo b > a && git add a"
          .. " && printf '#123 fix\\n' > .git/tmpl && git config commit.template .git/tmpl"
          .. " && git config core.commentChar auto"
      )
      vim.cmd.cd(dir)
      vim.cmd("Kiln git commit -v")
      h.wait(edit_buf, "message buffer")
      local buf = edit_buf()
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "subject", "" })
      vim.api.nvim_set_current_buf(buf)
      local msgs, restore = capture()
      vim.cmd("write")
      h.wait(function()
        return #msgs > 0
      end, "committed")
      restore()
      h.eq("subject\n\n#123 fix\n\n", h.sh(dir, "git log -1 --format=%B"))
    end,
  },
  {
    "an error opening the edit buffer makes git give up instead of waiting",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd.cd(dir)
      local editor = require("kiln.editor")
      local edit = editor.edit
      editor.edit = function()
        error("Vim:E95: Buffer with this name already exists", 0)
      end
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("Kiln git commit --allow-empty")
        h.wait(function()
          return table.concat(msgs, "\n"):find("git commit %-%-allow%-empty failed") ~= nil
        end, "git gave up")
        assert(table.concat(msgs, "\n"):find("E95"), table.concat(msgs, "\n"))
      end)
      restore()
      editor.edit = edit
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("init\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "two commands of one repository edit their files in buffers of their own",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      vim.cmd.cd(dir)
      local msgs, restore = capture()
      local bufs = {}
      local ok, err = pcall(function()
        vim.cmd("Kiln git commit --allow-empty")
        vim.cmd("Kiln git commit --allow-empty")
        h.wait(function()
          bufs = vim.tbl_filter(function(b)
            return vim.api.nvim_buf_get_name(b):find("^kiln://edit/") ~= nil
          end, vim.api.nvim_list_bufs())
          return #bufs == 2
        end, "two message buffers")
        for _, b in ipairs(bufs) do
          vim.api.nvim_buf_delete(b, { force = true })
        end
        h.wait(function()
          return #msgs == 2
        end, "both aborted")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
    end,
  },
  {
    "edits the rebase todo in a buffer",
    function()
      local dir = h.repo("for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done")
      vim.cmd.cd(dir)
      vim.cmd("Kiln git rebase -i HEAD~2")
      h.wait(edit_buf, "todo buffer")
      local buf = edit_buf()
      h.eq("gitrebase", vim.bo[buf].filetype)
      vim.api.nvim_set_current_buf(buf)
      vim.cmd([[silent %s/^pick \(\x\+\)\(.*c2\)$/drop \1\2/]])
      local msgs, restore = capture()
      vim.cmd("write")
      h.wait(function()
        return #msgs > 0
      end, "rebase finished")
      restore()
      h.eq("c3\nc1\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "closing the edit buffer aborts",
    function()
      local dir = h.repo("for i in 1 2; do echo $i > f$i; git add f$i; git commit -qm c$i; done")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln git rebase -i HEAD~1")
      h.wait(edit_buf, "todo buffer")
      local msgs, restore = capture()
      vim.api.nvim_set_current_buf(edit_buf())
      vim.cmd("bwipeout!")
      h.wait(function()
        return #msgs > 0
      end, "rebase result")
      restore()
      h.eq("kiln: git rebase -i HEAD~1 aborted: the buffer was closed without writing", msgs[1])
      h.eq("c2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("", h.sh(dir, "ls .git | grep rebase || true"))
    end,
  },
  {
    "completes git subcommands",
    function()
      local items = require("kiln.command").complete("comm", "Kiln git comm")
      assert(vim.list_contains(items, "commit"), vim.inspect(items))
    end,
  },
  {
    "completes paths from the root of the repository",
    function()
      local dir = h.repo("mkdir -p sub/deep && touch sub/file.txt 'sub/a b.txt' top.txt .hidden")
      vim.cmd.cd(dir .. "/sub")
      local function complete(arglead)
        return require("kiln.command").complete(arglead, "Kiln git add " .. arglead)
      end
      h.eq({ "sub/", "top.txt" }, complete(""))
      h.eq({ "sub/a\\ b.txt", "sub/deep/", "sub/file.txt" }, complete("sub/"))
      h.eq({ "sub/file.txt" }, complete("sub/f"))
      h.eq({ ".git/", ".hidden" }, complete("."))
      h.eq({}, complete("file"))
      h.eq({}, complete("nope/"))
    end,
  },
  {
    "% names the current file, relative to the root",
    function()
      local dir = h.repo("mkdir sub && echo a > sub/f.txt && git add . && git commit -qm a")
      vim.cmd.edit(dir .. "/sub/f.txt")
      vim.cmd.cd(dir .. "/sub")
      local function root()
        return vim.uv.fs_realpath(dir)
      end
      h.eq({ "sub/f.txt" }, gitcmd.expand({ "%" }, {}, root))
      h.eq(
        { "sub", "f", "txt", "f.txt" },
        gitcmd.expand({ "%:h", "%:t:r", "%:e", "%:t" }, {}, root)
      )
      -- Only a whole unquoted argument is expanded, as git uses % in formats.
      h.eq(
        { "--format=%s", "%", "%(refname)" },
        gitcmd.expand({ "--format=%s", "%", "%(refname)" }, { false, true, false }, root)
      )
      local _, err = gitcmd.expand({ "%" }, {}, function()
        return vim.fs.normalize(vim.fn.tempname())
      end)
      h.eq("% is not inside the repository", err)
      _, err = gitcmd.expand({ "%" }, {}, function()
        return nil, "not inside a git repository"
      end)
      h.eq("not inside a git repository", err)
      vim.cmd("enew")
      _, err = gitcmd.expand({ "%" }, {}, root)
      h.eq("no file name for %", err)
      -- A file kiln shows at a revision names that file.
      vim.bo.buftype = "nofile"
      vim.b.kiln_root = root()
      vim.b.kiln_path = "d/f"
      h.eq({ "d/f", "d" }, gitcmd.expand({ "%", "%:h" }, {}, root))
    end,
  },
  {
    ":Kiln git expands % and leaves quoted ones alone",
    function()
      local dir = h.repo("mkdir sub && echo a > sub/f.txt && git add . && git commit -qm a")
      vim.cmd.edit(dir .. "/sub/f.txt")
      vim.cmd.cd(dir .. "/sub")
      h.sh(dir, "echo b >> sub/f.txt")
      local msgs, restore = capture()
      vim.cmd("Kiln git add %")
      h.wait(function()
        return #msgs > 0
      end, "git add")
      vim.cmd([[Kiln git commit -q -m '%' -m \%]])
      h.wait(function()
        return #msgs > 1
      end, "git commit")
      restore()
      h.eq("%\n\n%\n\n", h.sh(dir, "git log -1 --format=%B"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "git runs in a session of its own, without GPG_TTY",
    function()
      local saved = vim.env.GPG_TTY
      vim.env.GPG_TTY = "/dev/pts/99"
      local _, opts = require("kiln.git").build("/", { "status" })
      vim.env.GPG_TTY = saved
      h.eq(true, opts.detach)
      h.eq(nil, opts.env.GPG_TTY)
    end,
  },
  {
    "<C-c> stops a slow git command, which first says how to stop it",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm a && echo b > a && git add a"
          .. " && printf '#!/bin/sh\\nsleep 30\\n' > .git/hooks/pre-commit"
          .. " && chmod +x .git/hooks/pre-commit"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end, "status")
      local slow = gitcmd.SLOW_MS
      gitcmd.SLOW_MS = 100
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal \3")
        h.wait(function()
          return table.concat(msgs, "\n"):find("no git command is running") ~= nil
        end, "nothing to stop")
        vim.cmd([[Kiln git commit -q -m "never"]])
        h.wait(function()
          return table
            .concat(msgs, "\n")
            :find("git commit %-q %-m is still running; <C%-c> in a view stops it") ~= nil
        end, "slow")
        local started = vim.uv.now()
        vim.cmd("normal \3")
        h.wait(function()
          return not gitcmd.busy()
        end, "stopped")
        assert(vim.uv.now() - started < 5000, "stopped in time")
        assert(table.concat(msgs, "\n"):find("stopped git commit %-q %-m"))
      end)
      gitcmd.SLOW_MS = slow
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("a\n", h.sh(dir, "git log --format=%s"))
      h.eq("", h.sh(dir, "ls .git/index.lock 2>/dev/null || true"))
    end,
  },
  {
    "<C-c> gives up a commit buffer",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a && echo b > a && git add a")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end, "status")
      local status = vim.api.nvim_get_current_buf()
      require("kiln").open({ view = "commit", kind = "split" })
      local buf
      h.wait(function()
        buf = vim.api.nvim_get_current_buf()
        return vim.api.nvim_buf_get_name(buf):find("COMMIT_EDITMSG$") ~= nil
      end, "commit buffer")
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "typed" })
      vim.cmd("wincmd p")
      h.eq(status, vim.api.nvim_get_current_buf())
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal \3")
        h.wait(function()
          return gitcmd.active(require("kiln.repo").get(dir)) == nil
        end, "commit given up")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(false, vim.api.nvim_buf_is_valid(buf))
      h.eq("a\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "<C-c> during the hooks of a written commit fails",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm a && echo b > a && git add a"
          .. " && printf '#!/bin/sh\\nsleep 30\\n' > .git/hooks/commit-msg"
          .. " && chmod +x .git/hooks/commit-msg"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end, "status")
      local repo = require("kiln.repo").get(dir)
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(function()
        return vim.api.nvim_buf_get_name(0):find("COMMIT_EDITMSG$") ~= nil
      end, "commit buffer")
      vim.api.nvim_buf_set_lines(0, 0, 1, false, { "typed" })
      vim.cmd("write")
      h.wait(function()
        return gitcmd.busy()
      end, "hook running")
      local msgs, restore = capture()
      local ok, err = pcall(function()
        gitcmd.stop(repo)
        h.wait(function()
          return table.concat(msgs, "\n"):find("commit failed") ~= nil
        end, "commit failed")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("a\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "<C-c> during the hooks of ci folds nothing",
    function()
      local dir = h.repo(
        "for i in 0 1 2; do echo $i > f$i && git add f$i && git commit -qm c$i; done"
          .. " && echo x >> f1 && git add f1"
          .. " && printf '#!/bin/sh\\nsleep 30\\n' > .git/hooks/pre-commit"
          .. " && chmod +x .git/hooks/pre-commit"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      local lnum
      h.wait(function()
        for i, l in ipairs(h.lines()) do
          if l:find(" c1$") then
            lnum = i
            return true
          end
        end
      end, "commit line")
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      local repo = require("kiln.repo").get(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal ci")
        h.wait(function()
          return gitcmd.busy()
        end, "hook running")
        gitcmd.stop(repo)
        h.wait(function()
          return table.concat(msgs, "\n"):find("fixup failed: stopped by signal 15") ~= nil
        end, "fixup failed")
        h.settle()
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("c2\nc1\nc0\n", h.sh(dir, "git log --format=%s"))
      h.eq("M  f1\n", h.sh(dir, "git status --short"))
    end,
  },
}
