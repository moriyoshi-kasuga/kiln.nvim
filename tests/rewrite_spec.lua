local h = require("helpers")

local HISTORY = "for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done"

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

---Open the log and put the cursor on the commit with `subject`.
local function log_at(dir, subject)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "log", kind = "replace" })
  local lnum
  h.wait(function()
    for i, l in ipairs(h.lines()) do
      if l:find(" " .. subject .. "$") then
        lnum = i
        return true
      end
    end
  end, "commit line")
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
end

---The buffer of a file git asked kiln to edit, once it is open.
local function edit_buf()
  local found
  h.wait(function()
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):find("^kiln://edit/") and vim.api.nvim_buf_is_loaded(b) then
        found = b
        return true
      end
    end
  end, "edit buffer")
  return found
end

---Write `lines` to the buffer `buf` of a file git asked to edit.
local function write_edit(buf, lines)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_set_current_buf(buf)
  vim.cmd("write")
end

return {
  {
    "rewrites that would redo a merge commit are refused and change nothing",
    function()
      -- The merge adds `e` itself, which redoing the merge would lose.
      local setup = "echo 0 > f0 && git add f0 && git commit -qm c0"
        .. " && echo x > x && git add x && git commit -qm X"
        .. " && git switch -qc side && echo s > s && git add s && git commit -qm S"
        .. " && git switch -q main && echo b > b && git add b && git commit -qm B"
        .. " && git merge -q --no-commit side && echo e > e && git add e"
        .. " && git commit -qm M && echo a > a && git add a && git commit -qm after"
      for _, case in ipairs({
        { "X", "rd", 1 },
        { "X", "rw" },
        { "X", "u" },
        { "X", "ci", stage = true },
        { "M", "ci", stage = true },
      }) do
        local dir = h.repo(setup .. (case.stage and " && echo y >> a && git add a" or ""))
        local head = h.sh(dir, "git rev-parse HEAD")
        log_at(dir, case[1])
        local msgs, restore = capture()
        local ok, err = pcall(h.confirming, case[3] or 1, function()
          vim.cmd("normal " .. case[2])
          h.wait(function()
            return #msgs > 0
          end, "refused")
        end)
        restore()
        assert(ok, err)
        assert(msgs[1]:find("merge commit", 1, true), case[2] .. ": " .. msgs[1])
        h.eq(head, h.sh(dir, "git rev-parse HEAD"), case[2] .. " on " .. case[1])
        h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo stuck || true"))
      end
      -- Folding into a merge at HEAD is an amend, which redoes nothing.
      local dir = h.repo(setup .. " && git reset -q --hard HEAD~ && echo y >> e && git add e")
      log_at(dir, "M")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amended")
      restore()
      assert(msgs[1]:find("^kiln: amended"), msgs[1])
      h.eq("e\ny\n", h.sh(dir, "git show HEAD:e"))
      -- ri shows its todo list, so what it redoes is left to git.
      dir = h.repo(setup)
      log_at(dir, "X")
      vim.cmd("normal ri")
      local todo = edit_buf()
      assert(vim.api.nvim_buf_get_name(todo):find("git%-rebase%-todo$"))
      vim.api.nvim_buf_delete(todo, { force = true })
      h.settle()
    end,
  },
  {
    "fixup creates a fixup commit for the selected commit",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1")
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal cf")
      h.wait(function()
        return #msgs > 0
      end)
      restore()
      h.eq("fixup! c1\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "ci folds staged changes into an older commit",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1 && echo wip >> f3")
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      local old = vim.trim(h.sh(dir, "git rev-parse --short HEAD~2"))
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amend finished")
      restore()
      local new = vim.trim(h.sh(dir, "git rev-parse --short HEAD~2"))
      h.eq(("kiln: amended %s c1 (was %s); HEAD was %s"):format(new, old, before), msgs[1])
      h.eq("c3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("1\nx\n", h.sh(dir, "git show $(git rev-list --max-parents=0 HEAD):f1"))
      -- The cursor stays on the commit, which has a new hash.
      h.wait(function()
        return vim.api.nvim_get_current_line():find("^" .. new) ~= nil
      end, "cursor on the amended commit")
      -- Unstaged work survives thanks to --autostash.
      h.eq(" M f3\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "ci leaves other fixup commits alone",
    function()
      local dir = h.repo(
        HISTORY
          .. " && echo y >> f2 && git commit -qa --fixup=HEAD~"
          .. " && echo x >> f1 && git add f1"
      )
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amend finished")
      restore()
      assert(msgs[1]:find("amended"), msgs[1])
      h.eq("fixup! c2\nc3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("1\nx\n", h.sh(dir, "git show $(git rev-list --max-parents=0 HEAD):f1"))
      h.eq("2\n", h.sh(dir, "git show HEAD~2:f2"))
    end,
  },
  {
    "ci squashes its fixup commit into a commit without a subject",
    function()
      local dir = h.repo(
        "echo 1 > f1 && git add f1 && git commit -q --allow-empty-message -m ''"
          .. " && echo 2 > f2 && git add f2 && git commit -qm c2"
          .. " && echo x >> f1 && git add f1"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      local lnum
      h.wait(function()
        lnum = vim.fn.match(h.lines(), [[^\x\+ \?$]]) + 1
        return lnum > 0
      end, "commit line without a subject")
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amend finished")
      restore()
      assert(msgs[1]:find("amended"), msgs[1])
      h.eq("c2\n\n", h.sh(dir, "git log --format=%s"))
      h.eq("1\nx\n", h.sh(dir, "git show HEAD~:f1"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "ci squashes its fixup commit into a commit whose subject starts with fixup!",
    function()
      local dir = h.repo(
        HISTORY
          .. " && echo y >> f1 && git commit -qam 'fixup! c1' && echo 4 > f4 && git add f4"
          .. " && git commit -qm c4 && echo z >> f2 && git add f2"
      )
      log_at(dir, "fixup! c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amend finished")
      restore()
      assert(msgs[1]:find("amended"), msgs[1])
      h.eq("c4\nfixup! c1\nc3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("2\nz\n", h.sh(dir, "git show HEAD~:f2"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "ci whose rebase does not start leaves its fixup commit",
    function()
      local dir = h.repo(
        HISTORY
          .. " && printf '#!/bin/sh\\nexit 1\\n' > .git/hooks/pre-rebase"
          .. " && chmod +x .git/hooks/pre-rebase && echo x >> f1 && git add f1 && echo u >> f2"
      )
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "message")
      restore()
      assert(msgs[1]:find("the rebase did not start"), msgs[1])
      assert(not msgs[1]:find("continue with", 1, true), msgs[1])
      h.settle()
      h.eq("fixup! c1\nc3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq(" M f2\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "after ci the cursor stays on the amended commit",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f2 && git add f2")
      log_at(dir, "c2")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "amend finished")
      restore()
      local new = vim.trim(h.sh(dir, "git rev-parse --short HEAD~"))
      h.wait(function()
        return vim.api.nvim_get_current_line():find("^" .. new .. " c2$") ~= nil
      end, "cursor on the amended commit")
      h.settle()
      vim.wait(200)
      h.eq(new .. " c2", vim.api.nvim_get_current_line())
    end,
  },
  {
    "rr after ci stopped on its fixup commit takes the message without opening it",
    function()
      local dir = h.repo(
        "printf 'a\\nkeep\\n' > f && git add f && git commit -qm c1"
          .. " && printf 'b\\nkeep\\n' > f && git commit -qam c2"
          .. " && printf 'x\\nkeep\\n' > f && git add f"
      )
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "message")
      restore()
      assert(msgs[1]:find("the rebase stopped", 1, true), msgs[1])
      -- Resolved so that c2 still applies, and the fixup is not empty.
      h.sh(dir, "printf 'a\\nkeep\\nextra\\n' > f && git add f")
      local repo = require("kiln.repo").get(vim.uv.fs_realpath(dir))
      require("kiln.ops").step(repo, "continue")
      h.settle()
      h.eq("done\n", h.sh(dir, "test -d .git/rebase-merge || echo done"), "rebase finished")
      h.settle()
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        assert(not vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$"), "message opened")
      end
      h.eq("c2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("b\nkeep\nextra\n", h.sh(dir, "cat f"))
    end,
  },
  {
    "ci on HEAD amends directly",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f3 && git add f3")
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      log_at(dir, "c3")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end)
      restore()
      local new = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      h.eq(("kiln: amended %s c3 (was %s); HEAD was %s"):format(new, before, before), msgs[1])
      h.eq("c3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "a conflicting ci leaves the rebase in progress",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && echo 2 > f && git commit -qam c2"
          .. " && echo 3 > f && git commit -qam c3 && echo x > f && git add f"
      )
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal ci")
      h.wait(function()
        return #msgs > 0
      end, "warning")
      restore()
      assert(msgs[1]:find("rebase stopped"), msgs[1])
      -- HEAD before the fixup commit ci made.
      assert(msgs[1]:find("continue with rr or abort with ra; HEAD was " .. before .. "$"), msgs[1])
      h.eq("1\n", h.sh(dir, "test -d .git/rebase-merge && echo 1"))
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return vim.fn.match(
          h.lines(),
          [[^In progress: rebase \d\+/\d\+, at \x\+ .*  (rr continue, rs skip, ra abort)$]]
        ) >= 0
      end, "operation in header")
      -- ra aborts it from the status view.
      msgs, restore = capture()
      vim.cmd("normal ra")
      h.wait(function()
        return #msgs > 0
      end, "abort finished")
      restore()
      h.eq("", h.sh(dir, "ls .git | grep rebase || true"))
    end,
  },
  {
    "amend from status edits the HEAD message",
    function()
      local dir = h.repo(HISTORY)
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end)
      vim.cmd("normal ca")
      local buf
      h.wait(function()
        buf = vim.fn.bufnr("COMMIT_EDITMSG$")
        return buf ~= -1
      end, "commit buffer")
      h.eq("c3", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "c3 reworded" })
      vim.api.nvim_set_current_buf(buf)
      local msgs, restore = capture()
      vim.cmd("write")
      h.wait(function()
        return #msgs > 0
      end)
      restore()
      h.eq("c3 reworded\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq(
        ("kiln: amended %s c3 reworded; HEAD was %s"):format(
          vim.trim(h.sh(dir, "git rev-parse --short HEAD")),
          before
        ),
        msgs[1]
      )
    end,
  },
  {
    "fixup works on the commit lines of the diff view",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "diff", kind = "replace", range = "HEAD~2..HEAD" })
      local lnum
      h.wait(function()
        lnum = vim.fn.match(h.lines(), " c2$") + 1
        return lnum > 0
      end, "commit line")
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      local msgs, restore = capture()
      vim.cmd("normal cf")
      h.wait(function()
        return #msgs > 0
      end)
      restore()
      h.eq("fixup! c2\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "ca amends HEAD in the commit buffer even on an older commit line",
    function()
      local dir = h.repo(HISTORY)
      log_at(dir, "c1")
      vim.cmd("normal ca")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$") then
            buf = b
            return true
          end
        end
      end, "commit buffer")
      h.eq("c3", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
      vim.api.nvim_buf_delete(buf, { force = true })
    end,
  },
  {
    "rewrites are refused while a merge or a stopped rebase is in progress",
    function()
      local conflict = HISTORY
        .. " && git switch -qc side HEAD~1 && echo s > f3 && git add f3 && git commit -qm s"
        .. " && git switch -q main"
      for _, case in ipairs({
        { conflict .. " && (git merge -q side || true)", "c2", "rd", "a merge is in progress" },
        { conflict .. " && (git merge -q side || true)", "c3", "u", "a merge is in progress" },
        { conflict .. " && (git rebase -q side || true)", "s", "rw", "a rebase is in progress" },
      }) do
        local dir = h.repo(case[1])
        local head = h.sh(dir, "git rev-parse HEAD")
        log_at(dir, case[2])
        local msgs, restore = capture()
        h.confirming(1, function()
          vim.cmd("normal " .. case[3])
          h.wait(function()
            return vim.iter(msgs):any(function(m)
              return m:find(case[4], 1, true) ~= nil
            end)
          end, case[3] .. " refused")
        end)
        restore()
        h.eq(head, h.sh(dir, "git rev-parse HEAD"), case[3])
      end
    end,
  },
  {
    "refusals name the keys the user mapped, or the action where there is none",
    function()
      require("kiln").setup({ mappings = { common = { rr = false, [">"] = false } } })
      local dir = h.repo(
        HISTORY
          .. " && git switch -qc side HEAD~1 && echo s > f3 && git add f3 && git commit -qm s"
          .. " && git switch -q main && (git merge -q side || true)"
      )
      log_at(dir, "c2")
      local msgs, restore = capture()
      h.confirming(1, function()
        vim.cmd("normal rd")
        h.wait(function()
          return #msgs > 0
        end, "refused")
      end)
      restore()
      local expand = require("kiln.ui").key("expand")
      require("kiln").setup({})
      h.eq("the expand action", expand)
      h.eq(
        "kiln: a merge is in progress; finish it first:"
          .. " continue with :Kiln git merge --continue or abort with ra",
        msgs[1]
      )
    end,
  },
  {
    "messages name the keys of the view they are given in",
    function()
      require("kiln").setup({ mappings = { log = { u = false, U = "unstage" } } })
      local dir = h.repo(HISTORY)
      log_at(dir, "c2")
      local msgs, restore = capture()
      vim.cmd("normal Vk")
      vim.cmd("normal U")
      h.wait(function()
        return #msgs > 0
      end, "refused")
      restore()
      require("kiln").setup({})
      h.eq("kiln: U takes one commit at a time", msgs[1])
      h.eq("c1\nc2\nc3\n", h.sh(dir, "git log --reverse --format=%s"))
    end,
  },
  {
    "the only commit of a branch is neither dropped nor uncommitted",
    function()
      for _, key in ipairs({ "rd", "u", "x" }) do
        local dir = h.repo("echo a > a && git add a && git commit -qm only")
        local head = h.sh(dir, "git rev-parse HEAD")
        log_at(dir, "only")
        local msgs, restore = capture()
        h.confirming(1, function()
          vim.cmd("normal " .. key)
          -- rd and x drop the commit, which is refused before rebasing; u
          -- leaves it to git, which finds no HEAD^ to reset to.
          local want = key == "u" and "ambiguous argument 'HEAD^'"
            or "cannot drop every commit of the branch"
          h.wait(function()
            return vim.iter(msgs):any(function(m)
              return m:find(want, 1, true) ~= nil
            end)
          end, key .. " refused")
        end)
        restore()
        h.eq(head, h.sh(dir, "git rev-parse HEAD"), key)
      end
    end,
  },
  {
    "cs makes a squash! commit for the commit under the cursor",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1")
      log_at(dir, "c1")
      vim.cmd("normal cs")
      h.settle()
      h.eq("squash! c1\n", h.sh(dir, "git log -1 --format=%s"), "squash! commit")
      h.eq("", h.sh(dir, "git diff --cached --name-only"))
      h.eq("squash! c1\nc3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "ce amends HEAD keeping its message, and cw rewords it without the staged changes",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm c1 && echo b >> a && git add a")
      log_at(dir, "c1")
      vim.cmd("normal ce")
      h.settle()
      h.eq("a\nb\n", h.sh(dir, "git show HEAD:a"), "amended")
      h.eq("c1\n", h.sh(dir, "git log --format=%s"))
      h.sh(dir, "echo c >> a && git add a")
      log_at(dir, "c1")
      vim.cmd("normal cw")
      write_edit(edit_buf(), { "c1 reworded" })
      h.settle()
      h.eq("c1 reworded\n", h.sh(dir, "git log --format=%s"), "reworded")
      h.eq("a\nb\n", h.sh(dir, "git show HEAD:a"))
      h.eq("M  a\n", h.sh(dir, "git status --short"))
    end,
  },
  {
    "cq folds staged changes into an older commit, joining the messages in a buffer",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1 && echo wip >> f3")
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal cq")
      local buf = edit_buf()
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      assert(text:find("squash! c1", 1, true), text)
      write_edit(buf, { "c1 joined" })
      h.wait(function()
        return #msgs > 0
      end, "squashed")
      restore()
      assert(msgs[1]:find("^kiln: squashed into %x+ c1 joined"), msgs[1])
      h.eq("c3\nc2\nc1 joined\n", h.sh(dir, "git log --format=%s"))
      h.eq("1\nx\n", h.sh(dir, "git show $(git rev-list --max-parents=0 HEAD):f1"))
      h.eq(" M f3\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "cq closed without writing gives the rebase up and leaves the squash! commit",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1")
      log_at(dir, "c1")
      local msgs, restore = capture()
      vim.cmd("normal cq")
      local buf = edit_buf()
      vim.api.nvim_buf_delete(buf, { force = true })
      h.wait(function()
        return #msgs > 0
      end, "given up")
      restore()
      assert(msgs[1]:find("squash given up", 1, true), msgs[1])
      h.eq("squash! c1\nc3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo stuck || true"))
    end,
  },
}
