-- Editing commits from the log: taking changes out of a commit, dropping,
-- rewording, editing and moving commits.
local h = require("helpers")

local HISTORY = "for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done"

-- "change" edits two places of f (two hunks) and g; "later" adds h.
local CHANGE = "seq 1 20 > f && echo g > g && git add . && git commit -qm base"
  .. " && perl -pi -e 's/^2$/two/; s/^18$/eighteen/' f && echo g2 >> g && git commit -qam change"
  .. " && echo h > h && git add h && git commit -qm later"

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

---Answer vim.fn.confirm() with `answer` until the returned function is called.
local function answering(answer)
  local asked = {}
  local orig = vim.fn.confirm
  vim.fn.confirm = function(m)
    table.insert(asked, m)
    return answer
  end
  return asked, function()
    vim.fn.confirm = orig
  end
end

local function find(pattern)
  for i, l in ipairs(h.lines()) do
    if l:find(pattern) then
      return i
    end
  end
end

local function at(pattern)
  local lnum
  h.wait(function()
    lnum = find(pattern)
    return lnum ~= nil
  end, pattern)
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  return lnum
end

local function open_log(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "log", kind = "replace" })
end

local function subjects(dir)
  return h.sh(dir, "git log --format=%s")
end

local function wait_msg(msgs, pattern)
  h.wait(function()
    for _, m in ipairs(msgs) do
      if m:find(pattern) then
        return true
      end
    end
  end, pattern)
end

---Wait until no rewrite runs in the repository at `dir`: one pressed before
---is refused.
---@param dir string
local function settled(dir)
  local repo = require("kiln.repo").get(dir)
  h.wait(function()
    return repo.busy == 0
  end, "the rewrite to finish")
end

---Run `fn` with notifications captured, until one matches `pattern`.
local function expecting(pattern, fn)
  local msgs, restore = capture()
  local ok, err = pcall(function()
    fn()
    wait_msg(msgs, pattern)
  end)
  restore()
  assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
  return msgs
end

---Wait until the commit line matching `pattern` is shown expanded, or
---closed with `open` false.
local function wait_expanded(pattern, open)
  h.wait(
    function()
      local l = find(pattern)
      local next_line = l and h.lines()[l + 1] or ""
      return l ~= nil and (next_line:find("^  Author:") ~= nil) == (open ~= false)
    end,
    pattern .. (open == false and " closed" or " expanded") .. "\n" .. table.concat(h.lines(), "\n")
  )
end

return {
  {
    "u on a hunk of an older commit moves it to the worktree",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+two$")
      expecting("moved f of %x+ change to the worktree; HEAD was %x+", function()
        vim.cmd("normal u")
      end)
      h.eq("later\nchange\nbase\n", subjects(dir))
      -- The commit keeps the other hunk and file; the worktree has the hunk.
      h.eq("2\neighteen\n", h.sh(dir, "git show HEAD~:f | sed -n '2p;18p'"))
      h.eq("g\ng2\n", h.sh(dir, "git show HEAD~:g"))
      h.eq("-2\n+two\n", h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"))
      h.eq(" M f\n", h.sh(dir, "git status --porcelain"))
      -- The cursor goes to the rewritten commit.
      h.wait(function()
        return (h.lines()[vim.fn.line(".")] or ""):find("%x change$") ~= nil
      end, "cursor on the commit")
    end,
  },
  {
    "taking a hunk out of an older commit whose rebase does not start says so",
    function()
      local dir = h.repo(
        CHANGE
          .. " && printf '#!/bin/sh\\nexit 1\\n' > .git/hooks/pre-rebase"
          .. " && chmod +x .git/hooks/pre-rebase"
      )
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+two$")
      local before = h.sh(dir, "git rev-parse HEAD:f")
      expecting("the rebase did not start", function()
        vim.cmd("normal u")
      end)
      h.settle()
      -- The commit is as it was; the fixup commit made for it stays at HEAD.
      h.eq("fixup! change\nlater\nchange\nbase\n", subjects(dir))
      h.eq(before, h.sh(dir, "git rev-parse HEAD~:f"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "x on selected lines of HEAD discards them from the commit after asking",
    function()
      local dir = h.repo(CHANGE .. " && git reset -q --hard HEAD~ && echo wip >> g")
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+eighteen$")
      local asked, restore = answering(1)
      local ok, err = pcall(expecting, "discarded f of %x+ change", function()
        vim.cmd("normal Vx")
      end)
      restore()
      assert(ok, err)
      assert(asked[1]:find("^Discard f from %x+ change%?$"), asked[1])
      -- Only the added line went: the removed "18" stays removed.
      h.eq("two\n17\n19\n", h.sh(dir, "git show HEAD:f | sed -n '2p;17,18p'"))
      h.eq(" M g\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "taking lines out of an older commit drops a later commit it leaves empty",
    function()
      -- c3 removes X, which c2 added, and c4 adds it again.
      local dir = h.repo(
        "printf 'a\\nb\\nc\\n' > f && git add f && git commit -qm c1"
          .. " && printf 'a\\nX\\nY\\nb\\nc\\n' > f && git commit -qam c2"
          .. " && printf 'a\\nY\\nb\\nc\\n' > f && git commit -qam c3"
          .. " && printf 'a\\nX\\nY\\nb\\nc\\n' > f && git commit -qam c4"
      )
      open_log(dir)
      at(" c2$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+X$")
      local _, restore = answering(1)
      local ok, err = pcall(expecting, "discarded f of %x+ c2", function()
        vim.cmd("normal Vx")
      end)
      restore()
      assert(ok, err)
      h.eq("c4\nc2\nc1\n", subjects(dir))
      h.eq("a\nY\nb\nc\n", h.sh(dir, "git show HEAD~:f"))
      h.eq("a\nX\nY\nb\nc\n", h.sh(dir, "git show HEAD:f"))
      h.eq("", h.sh(dir, "git status --porcelain; test -d .git/rebase-merge && echo stuck || true"))
    end,
  },
  {
    "u on a commit line uncommits it: HEAD by a reset, an older one by a drop",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      at(" later$")
      expecting("moved the commit of %x+ later", function()
        vim.cmd("normal u")
      end)
      h.eq("change\nbase\n", subjects(dir))
      h.eq("?? h\n", h.sh(dir, "git status --porcelain"))
      h.sh(dir, "git add h && git commit -qm later")
      at(" change$")
      expecting("moved the commit of %x+ change", function()
        vim.cmd("normal u")
      end)
      h.eq("later\nbase\n", subjects(dir))
      h.eq(" M f\n M g\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "x on a commit line drops it after asking",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c2$")
      local asked, restore = answering(1)
      local ok, err = pcall(expecting, "dropped %x+ c2", function()
        vim.cmd("normal x")
      end)
      restore()
      assert(ok, err)
      assert(asked[1]:find("^Drop %x+ c2%?$"), asked[1])
      h.eq("c3\nc1\n", subjects(dir))
    end,
  },
  {
    "u on an empty commit uncommits it, at HEAD or below",
    function()
      local two = "for i in 1 2; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
      for _, setup in ipairs({
        -- At HEAD, then below it.
        two
          .. " && echo 3 > f3 && git add f3 && git commit -qm c3"
          .. " && git commit -q --allow-empty -m empty",
        two
          .. " && git commit -q --allow-empty -m empty"
          .. " && echo 3 > f3 && git add f3 && git commit -qm c3",
      }) do
        local dir = h.repo(setup)
        open_log(dir)
        at(" empty$")
        expecting("moved the commit of %x+ empty to the worktree", function()
          vim.cmd("normal u")
        end)
        h.eq("c3\nc2\nc1\n", subjects(dir))
        h.eq("", h.sh(dir, "git status --porcelain"))
      end
    end,
  },
  {
    "a drop puts uncommitted changes back unstaged, as git does",
    function()
      local dir = h.repo(HISTORY .. " && echo s >> f3 && git add f3 && echo u >> f1")
      open_log(dir)
      at(" c2$")
      local _, restore = answering(1)
      local ok, err = pcall(expecting, "dropped %x+ c2", function()
        vim.cmd("normal x")
      end)
      restore()
      assert(ok, err)
      h.settle()
      h.eq("c3\nc1\n", subjects(dir))
      h.eq(" M f1\n M f3\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "a rebase that does not start changes no commit and keeps the changes",
    function()
      local dir = h.repo(
        HISTORY
          .. " && echo s >> f3 && git add f3 && echo u >> f1"
          .. " && printf '#!/bin/sh\\nexit 1\\n' > .git/hooks/pre-rebase"
          .. " && chmod +x .git/hooks/pre-rebase"
      )
      open_log(dir)
      at(" c2$")
      local _, restore = answering(1)
      local ok, err = pcall(expecting, "the rebase did not start", function()
        vim.cmd("normal x")
      end)
      restore()
      assert(ok, err)
      h.settle()
      h.eq("c3\nc2\nc1\n", subjects(dir))
      h.eq("f1\nf3\n", h.sh(dir, "git diff HEAD --name-only"))
    end,
  },
  {
    "a drop whose changes put back conflict leaves them in the stash, as git does",
    function()
      local dir = h.repo(HISTORY .. " && echo wip > f2")
      open_log(dir)
      at(" c2$")
      local asked, restore = answering(1)
      local ok, err = pcall(expecting, "dropped %x+ c2", function()
        vim.cmd("normal x")
      end)
      restore()
      assert(ok, err)
      h.eq(1, #asked)
      h.eq("c3\nc1\n", subjects(dir))
      h.eq("stash@{0}: autostash\n", h.sh(dir, "git stash list"))
    end,
  },
  {
    "taking changes out refuses when later commits change them or changes are staged",
    function()
      local dir = h.repo(CHANGE .. " && perl -pi -e 's/^two$/TWO/' f && git commit -qam again")
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+two$")
      local head = h.sh(dir, "git rev-parse HEAD")
      expecting("later commits change the same lines, nothing was changed", function()
        vim.cmd("normal u")
      end)
      h.sh(dir, "echo s > s && git add s")
      expecting("unstage the staged changes first", function()
        vim.cmd("normal u")
      end)
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      h.eq("A  s\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "u on a whole commit that a later commit depends on stops on the conflict, as rd does",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c0 && echo b > f && git commit -qam c1"
          .. " && echo c > f && git commit -qam c2"
      )
      open_log(dir)
      at(" c1$")
      expecting("the rebase stopped", function()
        vim.cmd("normal u")
      end)
      h.settle()
      h.eq(true, vim.uv.fs_stat(dir .. "/.git/rebase-merge") ~= nil)
      h.sh(dir, "git rebase --abort")
    end,
  },
  {
    "hunks of a type change or a symlink are not taken out of a commit, the file is",
    function()
      local dir = h.repo(
        "seq 1 3 > tc && ln -s target link && git add -A && git commit -qm base"
          .. " && rm tc && ln -s base tc && ln -sfn other link && git add -A"
          .. " && git commit -qm change"
      )
      local head = h.sh(dir, "git rev-parse HEAD")
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  T tc$")
      vim.cmd("normal >")
      -- Both sides of the type change are shown.
      at("^    %-3$")
      at("^    %+base$")
      expecting(
        "tc: hunks and lines of a type change cannot be taken; use its file line",
        function()
          vim.cmd("normal u")
        end
      )
      at("^  M link$")
      vim.cmd("normal >")
      at("^    %+other$")
      expecting("link: hunks and lines of a symlink cannot be taken; use its file line", function()
        vim.cmd("normal u")
      end)
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      at("^  T tc$")
      expecting("moved tc of %x+ change to the worktree", function()
        vim.cmd("normal u")
      end)
      h.eq("120000 link\n100644 tc\n", h.sh(dir, "git ls-tree HEAD | awk '{print $1, $4}'"))
    end,
  },
  {
    "rewriting a pushed commit does not ask, and x on it asks only to drop it",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir =
        h.repo(HISTORY .. " && git remote add origin " .. bare .. " && git push -qu origin main")
      open_log(dir)
      at(" c3$")
      local asked, restore = answering(2)
      local ok, err = pcall(expecting, "moved the commit of %x+ c3", function()
        vim.cmd("normal u")
      end)
      restore()
      assert(ok, err)
      h.eq({}, asked)
      h.eq("c2\nc1\n", subjects(dir))
      at(" c2$")
      asked, restore = answering(1)
      ok, err = pcall(expecting, "dropped %x+ c2", function()
        vim.cmd("normal x")
      end)
      restore()
      assert(ok, err)
      h.eq(1, #asked)
      assert(asked[1]:find("^Drop %x+ c2%?$"), asked[1])
      h.eq("c1\n", subjects(dir))
    end,
  },
  {
    "with confirm_discard off, x drops commits and changes of a commit without asking",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      require("kiln").setup({ confirm_discard = false })
      local asked, restore = answering(2)
      local ok, err = pcall(function()
        at(" later$")
        expecting("dropped %x+ later", function()
          vim.cmd("normal x")
        end)
        at(" change$")
        vim.cmd("normal >")
        at("^  M g$")
        expecting("discarded g of %x+ change", function()
          vim.cmd("normal x")
        end)
      end)
      restore()
      require("kiln").setup({})
      assert(ok, err)
      h.eq({}, asked)
      h.eq("change\nbase\n", subjects(dir))
      h.eq("g\n", h.sh(dir, "git show HEAD:g"))
    end,
  },
  {
    "rj and rk move commits and the cursor follows",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c3$")
      expecting("moved %x+ c3 down", function()
        vim.cmd("normal rj")
      end)
      h.eq("c2\nc3\nc1\n", subjects(dir))
      h.wait(function()
        return vim.fn.line(".") == 4 and h.lines()[4]:find(" c3$") ~= nil
      end, "cursor on c3")
      expecting("moved %x+ c3 up", function()
        vim.cmd("normal rk")
      end)
      h.eq("c3\nc2\nc1\n", subjects(dir))
      h.wait(function()
        return vim.fn.line(".") == 3 and h.lines()[3]:find(" c3$") ~= nil
      end, "cursor back on c3")
      expecting("already the latest commit", function()
        vim.cmd("normal rk")
      end)
      -- A selection moves as a block.
      at(" c3$")
      expecting("moved 2 commits down", function()
        vim.cmd("normal Vjrj")
      end)
      h.eq("c1\nc3\nc2\n", subjects(dir))
    end,
  },
  {
    "rj and rk leave the window where it was",
    function()
      local dir =
        h.repo('for i in $(seq 1 60); do git commit -q --allow-empty -m "commit $i"; done')
      open_log(dir)
      -- At the top of the log, its first line stays in sight.
      at(" commit 60$")
      expecting("moved %x+ commit 60 down", function()
        vim.cmd("normal rj")
      end)
      h.wait(function()
        return h.lines()[4]:find(" commit 60$") ~= nil and vim.fn.line(".") == 4
      end, "cursor on the moved commit")
      vim.cmd("redraw")
      h.eq(1, vim.fn.winsaveview().topline)
      -- Scrolled down, the lines on the screen stay where they are.
      settled(dir)
      vim.fn.winrestview({ lnum = 30, topline = 20 })
      expecting("moved %x+ commit %d+ down", function()
        vim.cmd("normal rj")
      end)
      h.wait(function()
        return vim.fn.line(".") == 31
      end, "cursor on the moved commit")
      vim.cmd("redraw")
      h.eq(20, vim.fn.winsaveview().topline)
      settled(dir)
      expecting("moved %x+ commit %d+ up", function()
        vim.cmd("normal rk")
      end)
      h.wait(function()
        return vim.fn.line(".") == 30
      end, "cursor back on the moved commit")
      vim.cmd("redraw")
      h.eq(20, vim.fn.winsaveview().topline)
    end,
  },
  {
    "rk pressed before the log is redrawn after rj moves the same commit back",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c2$")
      local msgs, restore = capture()
      vim.cmd("normal rj")
      vim.cmd("normal rk")
      wait_msg(msgs, "moved %x+ c2 up")
      restore()
      assert(msgs[1]:find("moved %x+ c2 down"), msgs[1])
      h.eq("c3\nc2\nc1\n", subjects(dir))
    end,
  },
  {
    "rw opens the message of the commit and re stops at it",
    function()
      local dir = h.repo(HISTORY)
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_log(dir)
      at(" c2$")
      vim.cmd("normal rw")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$") then
            buf = b
            return true
          end
        end
      end, "message buffer")
      h.eq("c2", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "c2 reworded" })
      vim.api.nvim_set_current_buf(buf)
      expecting(
        "^kiln: reworded %x+ c2 reworded %(was %x+%); HEAD was " .. before .. "$",
        function()
          vim.cmd("write")
        end
      )
      h.eq("c3\nc2 reworded\nc1\n", subjects(dir))
      -- The cursor of the log stays on the commit, which has a new hash.
      h.wait(function()
        return vim.api.nvim_get_current_line():find(" c2 reworded$") ~= nil
      end, "cursor on the reworded commit")
      before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      vim.cmd("enew")
      open_log(dir)
      at(" c2 reworded$")
      expecting(
        "^kiln: stopped at %x+ c2 reworded; amend it, then continue with rr or abort with ra; HEAD was "
          .. before
          .. "$",
        function()
          vim.cmd("normal rm")
        end
      )
      h.eq("c2 reworded\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("1\n", h.sh(dir, "test -d .git/rebase-merge && echo 1"))
    end,
  },
  {
    "while rw waits for its message, other operations are refused",
    function()
      local dir = h.repo(HISTORY)
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_log(dir)
      local log_win = vim.api.nvim_get_current_win()
      at(" c2$")
      vim.cmd("normal rw")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$") then
            buf = b
            return true
          end
        end
      end, "message buffer")
      -- The rebase stands at c2 meanwhile: amending or dropping it there
      -- would break the reword.
      vim.api.nvim_set_current_win(log_win)
      for _, key in ipairs({ "ci", "rd", "ca" }) do
        at(" c1$")
        expecting("^kiln: git rebase .* waits for a buffer; write or close it first$", function()
          h.confirming(1, function()
            vim.cmd("normal " .. key)
          end)
        end)
      end
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "c2 reworded" })
      vim.api.nvim_set_current_buf(buf)
      expecting(
        "^kiln: reworded %x+ c2 reworded %(was %x+%); HEAD was " .. before .. "$",
        function()
          vim.cmd("write")
        end
      )
      h.eq("c3\nc2 reworded\nc1\n", subjects(dir))
    end,
  },
  {
    "ri reports HEAD before the rebase, when it finishes and when it stops",
    function()
      local dir = h.repo(HISTORY)
      ---Run ri on c2 with `edit` applied to the todo list, until a message
      ---matching `pattern` comes.
      local function ri(edit, pattern)
        open_log(dir)
        at(" c2$")
        vim.cmd("normal ri")
        local buf
        h.wait(function()
          for _, b in ipairs(vim.api.nvim_list_bufs()) do
            if vim.api.nvim_buf_get_name(b):find("git%-rebase%-todo$") then
              buf = b
              return true
            end
          end
        end, "todo list")
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        for i, l in ipairs(lines) do
          lines[i] = edit(l)
        end
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.api.nvim_set_current_buf(buf)
        expecting(pattern, function()
          vim.cmd("write")
        end)
      end
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      ri(function(l)
        return (l:gsub("^pick (%x+ .*c2)$", "drop %1"))
      end, "^kiln: rebased from %x+ c2; HEAD was " .. before .. "$")
      h.eq("c3\nc1\n", subjects(dir))
      vim.cmd("enew")
      h.sh(dir, "echo 2 > f2 && git add f2 && git commit -qm c2")
      before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      ri(
        function(l)
          return (l:gsub("^pick (%x+ .*c2)$", "edit %1"))
        end,
        "^kiln: the rebase stopped; continue with rr or abort with ra; HEAD was " .. before .. "$"
      )
      h.eq("1\n", h.sh(dir, "test -d .git/rebase-merge && echo 1"))
    end,
  },
  {
    "ri lists fixup commits after their commit, whatever rebase.autoSquash says",
    function()
      local dir = h.repo(
        HISTORY
          .. " && echo x >> f2 && git commit -qam 'fixup! c2' && git config rebase.autoSquash false"
      )
      open_log(dir)
      at("^%x+ c2$")
      vim.cmd("normal ri")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("git%-rebase%-todo$") then
            buf = b
            return true
          end
        end
      end, "todo list")
      local todo = vim.tbl_filter(function(l)
        return l ~= "" and not l:find("^#")
      end, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      h.eq(3, #todo, vim.inspect(todo))
      assert(todo[1]:find("^pick %x+ .*c2$"), todo[1])
      assert(todo[2]:find("^fixup %x+ .*fixup! c2$"), todo[2])
      assert(todo[3]:find("^pick %x+ .*c3$"), todo[3])
      expecting("rebase cancelled", function()
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
    end,
  },
  {
    "ri closed without writing says the rebase was cancelled",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c2$")
      vim.cmd("normal ri")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("git%-rebase%-todo$") then
            buf = b
            return true
          end
        end
      end, "todo list")
      expecting("^kiln: rebase cancelled: the todo list was closed without writing$", function()
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
      h.eq("c3\nc2\nc1\n", subjects(dir))
    end,
  },
  {
    "cp and cr on parts of a commit apply them or their reverse to the worktree",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      -- Revert one hunk of the commit in the worktree.
      at("^    %+two$")
      expecting("reverted f of %x+ change to the worktree", function()
        vim.cmd("normal cr")
      end)
      h.eq("-two\n+2\n", h.sh(dir, "git diff -U0 | grep '^[-+][^-+]' || true"))
      h.eq("later\nchange\nbase\n", subjects(dir))
      -- Applying it again brings the worktree back.
      expecting("applied f of %x+ change to the worktree", function()
        vim.cmd("normal cp")
      end)
      h.eq("", h.sh(dir, "git status --porcelain"))
      -- What does not apply is refused.
      expecting("does not apply cleanly, nothing was changed", function()
        vim.cmd("normal cp")
      end)
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "cp on lines of a file a commit added creates the file with those lines",
    function()
      local dir = h.repo(
        "echo base > base && git add base && git commit -qm base"
          .. " && printf 'a\\nb\\nc\\n' > n && git add n && git commit -qm add"
          .. " && git rm -q n && git commit -qm remove"
      )
      open_log(dir)
      at(" add$")
      vim.cmd("normal >")
      at("^  A n$")
      vim.cmd("normal >")
      at("^    %+b$")
      expecting("applied n of %x+ add to the worktree", function()
        vim.cmd("normal Vcp")
      end)
      h.eq("b\n", h.sh(dir, "cat n"))
    end,
  },
  {
    "closing the message buffer of rw without writing aborts the rebase",
    function()
      local dir = h.repo(HISTORY .. " && echo x >> f1 && git add f1")
      open_log(dir)
      at(" c2$")
      local head = h.sh(dir, "git rev-parse HEAD")
      vim.cmd("normal rw")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$") then
            buf = b
            return true
          end
        end
      end, "message buffer")
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "never" })
      expecting("reword aborted: the message buffer was closed without writing", function()
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
      h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo stuck || true"))
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      h.eq("c3\nc2\nc1\n", subjects(dir))
      -- The staged change, set aside by --autostash, is staged again.
      h.eq("M  f1\n", h.sh(dir, "git status --short"))
    end,
  },
  {
    "move_todo keeps update-ref lines with the commit the selection trades places with",
    function()
      local move_todo = require("kiln.rewrite").move_todo
      local c = function(x)
        return { hash = x .. string.rep("0", 39) }
      end
      local todo = function()
        return {
          "pick a c1",
          "pick b c2",
          "update-ref refs/heads/topic",
          "pick c c3",
          "pick d c4",
        }
      end
      -- c3 down: it joins topic, which still ends at c2.
      h.eq({
        "pick a c1",
        "pick c c3",
        "pick b c2",
        "update-ref refs/heads/topic",
        "pick d c4",
      }, move_todo(todo(), { c("c") }, c("b"), 1))
      -- c2 up: it leaves topic, which now ends at c1.
      h.eq({
        "pick a c1",
        "update-ref refs/heads/topic",
        "pick c c3",
        "pick b c2",
        "pick d c4",
      }, move_todo(todo(), { c("b") }, c("c"), -1))
      -- Blank lines and comments are skipped.
      h.eq(
        { "pick a c1", "pick c c3", "pick b c2", "update-ref refs/heads/topic", "" },
        move_todo(
          { "pick a c1", "pick b c2", "update-ref refs/heads/topic", "", "pick c c3" },
          { c("c") },
          c("b"),
          1
        )
      )
      -- Abbreviated commands are understood.
      h.eq(
        { "p a c1", "p c c3", "p b c2", "u refs/heads/topic" },
        move_todo({ "p a c1", "p b c2", "u refs/heads/topic", "p c c3" }, { c("c") }, c("b"), 1)
      )
      local _, reason = move_todo(todo(), { c("c"), c("b") }, c("a"), 1)
      h.eq("the branch topic ends inside the selection; use ri to move across it", reason)
      _, reason = move_todo(
        { "pick a c1", "pick b c2", "pick c c3", "pick d c4" },
        { c("d"), c("b") },
        c("a"),
        1
      )
      h.eq("only consecutive commits can be moved", reason)
      _, reason = move_todo({
        "pick a c1",
        "label onto",
        "pick b c2",
      }, { c("b") }, c("a"), 1)
      h.eq("cannot move across a merge", reason)
    end,
  },
  {
    "fold_todo folds commits into the one before them and moves branches after the fold",
    function()
      local fold_todo = require("kiln.rewrite").fold_todo
      local c = function(x)
        return { hash = x .. string.rep("0", 39) }
      end
      h.eq(
        { "pick a c1", "fixup b c2", "p c c3" },
        fold_todo({ "pick a c1", "pick b c2", "p c c3" }, { c("b") }, c("a"), "fixup")
      )
      -- topic ends on c2, which is folded into c1: it ends on the fold.
      h.eq(
        { "pick a c1", "squash b c2", "squash c c3", "update-ref refs/heads/topic", "pick d c4" },
        fold_todo({
          "pick a c1",
          "pick b c2",
          "update-ref refs/heads/topic",
          "pick c c3",
          "pick d c4",
        }, { c("c"), c("b") }, c("a"), "squash")
      )
      local _, reason = fold_todo(
        { "pick a c1", "pick b c2", "pick c c3" },
        { c("c") },
        c("a"),
        "fixup"
      )
      h.eq("only commits that follow each other can be folded", reason)
      _, reason = fold_todo({ "pick a c1", "label x", "pick b c2" }, { c("b") }, c("a"), "fixup")
      h.eq("only commits that follow each other can be folded", reason)
    end,
  },
  {
    "marked_for picks the commits that --autosquash folds into the first one",
    function()
      local marked_for = require("kiln.rewrite").marked_for
      local function c(hash, subject)
        return { hash = hash .. string.rep("0", 36), subject = subject }
      end
      local list = {
        c("aaaa", "add parser"),
        c("bbbb", "fixup! add parser"),
        c("cccc", "add printer"),
        c("dddd", "fixup! fixup! add parser"),
        c("eeee", "squash! add parser"),
        c("ffff", "fixup! add printer"),
        c("1111", "fixup! aaaa"),
        c("2222", "fixup! add pa"),
        c("3333", "amend! add parser"),
      }
      local function hashes(l)
        return vim.tbl_map(function(x)
          return x.hash:sub(1, 4)
        end, l)
      end
      h.eq({ "bbbb", "dddd", "1111", "2222" }, hashes(marked_for(list, "fixup")))
      h.eq({ "eeee" }, hashes(marked_for(list, "squash")))
      -- A fixup! commit is no squash! commit, and a commit whose subject is
      -- the whole name wins over one whose subject starts with it.
      h.eq({}, hashes(marked_for({ c("aaaa", "x y"), c("bbbb", "fixup! x") }, "squash")))
      h.eq(
        {},
        hashes(
          marked_for(
            { c("aaaa", "add"), c("bbbb", "add parser"), c("cccc", "fixup! add parser") },
            "fixup"
          )
        )
      )
    end,
  },
  {
    "gather_todo moves the commits right after the target, as --autosquash does",
    function()
      local gather_todo = require("kiln.rewrite").gather_todo
      local c = function(x)
        return { hash = x .. string.rep("0", 39) }
      end
      h.eq(
        {
          "pick a c1",
          "fixup c f1",
          "fixup e f1",
          "update-ref refs/heads/topic",
          "pick b c2",
          "pick d c3",
        },
        gather_todo({
          "pick a c1",
          "update-ref refs/heads/topic",
          "pick b c2",
          "pick c f1",
          "pick d c3",
          "pick e f1",
        }, { c("c"), c("e") }, c("a"), "fixup")
      )
    end,
  },
  {
    "rf folds the fixup! commits for the commit, or the selected commits into the oldest",
    function()
      -- fixup! c1, fixup! c2 and fixup! c1 again after c3.
      local dir = h.repo(
        HISTORY
          .. " && echo x >> f1 && git commit -qa --fixup=HEAD~2"
          .. " && echo y >> f2 && git commit -qa --fixup=HEAD~2"
          .. " && echo z >> f1 && git commit -qa --fixup=HEAD~4 && echo w >> f3"
      )
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_log(dir)
      at("%x c1$")
      expecting("^kiln: folded 2 commits into %x+ c1; HEAD was " .. before .. "$", function()
        vim.cmd("normal rf")
      end)
      -- The fixup! commit of c2 stays.
      h.eq("fixup! c2\nc3\nc2\nc1\n", subjects(dir))
      h.eq("1\nx\nz\n", h.sh(dir, "git show HEAD~3:f1"))
      h.eq(" M f3\n", h.sh(dir, "git status --porcelain"))
      -- The cursor stays on c1, which has moved up.
      h.wait(function()
        return find("fixup! c1") == nil and h.lines()[vim.fn.line(".")]:find(" c1$") ~= nil
      end, "cursor on c1")
      settled(dir)
      -- c3 has none, so nothing is folded.
      at("%x c3$")
      expecting("no fixup! commit for %x+ c3 after it", function()
        vim.cmd("normal rf")
      end)
      settled(dir)
      -- A selection of c3 and c2 folds c3 into c2, and leaves fixup! c2.
      local l3 = at("%x c3$")
      local l2 = at("%x c2$")
      vim.api.nvim_win_set_cursor(0, { l3, 0 })
      expecting("^kiln: folded %x+ c3 into %x+ c2; HEAD was %x+$", function()
        vim.cmd("normal V" .. (l2 - l3) .. "jrf")
      end)
      h.eq("fixup! c2\nc2\nc1\n", subjects(dir))
      h.eq("f1\nf2\nf3\n", h.sh(dir, "git ls-tree --name-only HEAD~"))
      settled(dir)
      h.wait(function()
        return find("%x c3$") == nil
      end, "log redrawn")
      at("%x c2$")
      expecting("^kiln: folded %x+ fixup! c2 into %x+ c2; HEAD was %x+$", function()
        vim.cmd("normal rf")
      end)
      h.eq("c2\nc1\n", subjects(dir))
      h.wait(function()
        return find("fixup! c2") == nil and h.lines()[vim.fn.line(".")]:find(" c2$") ~= nil
      end, "cursor on c2")
    end,
  },
  {
    "rq joins the messages in a buffer, and closing it gives the fold up",
    function()
      local function message_buf()
        local buf
        h.wait(function()
          for _, b in ipairs(vim.api.nvim_list_bufs()) do
            if vim.api.nvim_buf_get_name(b):find("COMMIT_EDITMSG$") then
              buf = b
              return true
            end
          end
        end, "message buffer")
        return buf
      end
      local dir = h.repo(HISTORY .. " && echo x >> f2 && git commit -qa --squash=HEAD~ -m more")
      open_log(dir)
      at("%x c2$")
      vim.cmd("normal rq")
      local buf = message_buf()
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      assert(text:find("c2") and text:find("more"), text)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "c2 and more" })
      vim.api.nvim_set_current_buf(buf)
      expecting("^kiln: squashed %x+ squash! c2 into %x+ c2; HEAD was %x+$", function()
        vim.cmd("write")
      end)
      h.eq("c3\nc2 and more\nc1\n", subjects(dir))
      h.wait(function()
        return (h.lines()[vim.fn.line(".")] or ""):find(" c2 and more$") ~= nil
      end, "cursor on c2")
      h.eq("2\nx\n", h.sh(dir, "git show HEAD~:f2"))
      -- A selection, closed without writing: nothing changes.
      dir = h.repo(HISTORY)
      local head = h.sh(dir, "git rev-parse HEAD")
      vim.cmd("enew")
      open_log(dir)
      local l3 = at(" c3$")
      local l2 = at(" c2$")
      vim.api.nvim_win_set_cursor(0, { l3, 0 })
      vim.cmd("normal V" .. (l2 - l3) .. "jrq")
      buf = message_buf()
      expecting("squash aborted", function()
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo stuck || true"))
    end,
  },
  {
    "with rebase.updateRefs, rj and rk move commits across the tip of a stacked branch",
    function()
      local dir = h.repo(
        "for i in 1 2 3 4; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
          .. " && git config rebase.updateRefs true && git branch topic HEAD~2"
      )
      open_log(dir)
      at(" c3$")
      expecting("moved %x+ c3 down", function()
        vim.cmd("normal rj")
      end)
      h.eq("c4\nc2\nc3\nc1\n", subjects(dir))
      h.eq("c2\nc3\nc1\n", h.sh(dir, "git log --format=%s topic"))
      -- Wait for the redrawn log, with the new hash of c2.
      at("^" .. vim.trim(h.sh(dir, "git rev-parse --short topic")) .. " ")
      expecting("moved %x+ c2 up", function()
        vim.cmd("normal rk")
      end)
      -- c2 leaves topic, which now ends at c3.
      h.eq("c2\nc4\nc3\nc1\n", subjects(dir))
      h.eq("c3\nc1\n", h.sh(dir, "git log --format=%s topic"))
    end,
  },
  {
    "a move refused for a branch tip inside the selection leaves staged changes staged",
    function()
      local dir = h.repo(
        "for i in 1 2 3 4; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
          .. " && git config rebase.updateRefs true && git branch topic HEAD~"
          .. " && echo x >> f1 && git add f1 && echo y >> f2"
      )
      local head = h.sh(dir, "git rev-parse HEAD")
      open_log(dir)
      local l4 = at(" c4$")
      local l3 = at(" c3$")
      vim.api.nvim_win_set_cursor(0, { l4, 0 })
      expecting("the branch topic ends inside the selection", function()
        vim.cmd("normal V" .. (l3 - l4) .. "jrj")
      end)
      settled(dir)
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      h.eq("M  f1\n M f2\n", h.sh(dir, "git status --short"))
    end,
  },
  {
    "with rebase.autoSquash, rd and rj leave fixup commits alone",
    function()
      local dir = h.repo(
        "for i in 1 2 3 4; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
          .. " && echo x >> f3 && git commit -qam 'fixup! c3' && git config rebase.autoSquash true"
      )
      open_log(dir)
      at(" c4$")
      expecting("moved %x+ c4 down", function()
        vim.cmd("normal rj")
      end)
      h.eq("fixup! c3\nc3\nc4\nc2\nc1\n", subjects(dir))
      settled(dir)
      at(" c2$")
      local _, restore = answering(1)
      expecting("dropped %x+ c2", function()
        vim.cmd("normal rd")
      end)
      restore()
      h.eq("fixup! c3\nc3\nc4\nc1\n", subjects(dir))
    end,
  },
  {
    "a rewrite pressed on another commit while one runs is refused",
    function()
      local dir = h.repo(
        "for i in 1 2 3 4 5; do echo $i > f$i; git add f$i; git commit -qm c$i; done"
          .. " && printf '#!/bin/sh\nsleep 1\n' > .git/hooks/pre-rebase"
          .. " && chmod +x .git/hooks/pre-rebase"
      )
      open_log(dir)
      local _, restore = answering(1)
      local msgs, restore_msgs = capture()
      local ok, err = pcall(function()
        at(" c4$")
        vim.cmd("normal rd")
        at(" c2$")
        vim.cmd("normal rd")
        wait_msg(msgs, "kiln is rewriting the history; wait for it to finish")
        wait_msg(msgs, "dropped %x+ c4")
      end)
      restore()
      restore_msgs()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("c5\nc3\nc2\nc1\n", subjects(dir))
      h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo 1 || true"))
    end,
  },
  {
    "while a rebase stops, rd is refused and changes nothing",
    function()
      local dir = h.repo(CHANGE .. " && echo i > i && git add i && git commit -qm last")
      open_log(dir)
      at(" later$")
      expecting("stopped at %x+ later", function()
        vim.cmd("normal rm")
      end)
      local head = h.sh(dir, "git rev-parse HEAD")
      vim.cmd("enew")
      open_log(dir)
      at(" change$")
      local _, restore = answering(1)
      expecting("a rebase is in progress; finish it first", function()
        vim.cmd("normal rd")
      end)
      restore()
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "re edits the todo list of the rebase in progress",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c2$")
      expecting("stopped at %x+ c2", function()
        vim.cmd("normal rm")
      end)
      vim.cmd("normal re")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("git%-rebase%-todo$") then
            buf = b
            return true
          end
        end
      end, "todo buffer")
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      for i, l in ipairs(lines) do
        lines[i] = l:gsub("^pick (%x+ #? ?c3)$", "drop %1")
      end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.api.nvim_set_current_buf(buf)
      vim.cmd("write")
      local repo = require("kiln.repo").get(dir)
      h.wait(function()
        return require("kiln.gitcmd").active(repo) == nil
      end, "git rebase --edit-todo over")
      h.sh(dir, "GIT_EDITOR=true git rebase --continue")
      h.eq("c2\nc1\n", subjects(dir))
    end,
  },
  {
    "ru opens the todo list of a rebase onto the upstream, and says when there is none",
    function()
      local dir = h.repo(HISTORY)
      open_log(dir)
      at(" c3$")
      expecting("the current branch has no @{upstream}", function()
        vim.cmd("normal ru")
      end)
      h.sh(dir, "git branch -q base HEAD~2 && git branch -q --set-upstream-to=base")
      vim.cmd("normal ru")
      local buf
      h.wait(function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(b):find("git%-rebase%-todo$") then
            buf = b
            return true
          end
        end
      end, "todo buffer")
      local picks = vim.tbl_filter(function(l)
        return l:find("^pick ") ~= nil
      end, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      h.eq(2, #picks)
      assert(picks[1]:find(" c2$") and picks[2]:find(" c3$"), vim.inspect(picks))
      expecting("rebase cancelled", function()
        vim.api.nvim_buf_delete(buf, { force = true })
      end)
      h.eq("c3\nc2\nc1\n", subjects(dir))
    end,
  },
  {
    "a commit replaced by a rewrite stays expanded, with its files",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      -- u on part of a commit: the commit and its open file stay open.
      at(" change$")
      vim.cmd("normal >")
      at("^  M f$")
      vim.cmd("normal >")
      at("^    %+two$")
      expecting("moved f of %x+ change to the worktree", function()
        vim.cmd("normal u")
      end)
      wait_expanded("%x change$")
      h.wait(function()
        return find("^    %+eighteen$") ~= nil and find("^    %+two$") == nil
      end, "the diff of f in the new commit")
      h.sh(dir, "git checkout -q -- f")
      settled(dir)
      -- rk: the moved commit and the newer one it passes stay open.
      at(" later$")
      vim.cmd("normal >")
      wait_expanded(" later$")
      expecting("moved %x+ change up", function()
        at("%x change$")
        vim.cmd("normal rk")
      end)
      h.eq("change\nlater\nbase\n", subjects(dir))
      wait_expanded("%x change$")
      wait_expanded(" later$")
      -- An amend of HEAD (ce).
      settled(dir)
      h.sh(dir, "echo more >> h && git add h")
      at(" change$")
      vim.cmd("normal ce")
      h.settle()
      h.eq("h\nmore\n", h.sh(dir, "git show HEAD:h"), "amended")
      wait_expanded(" change$")
      h.wait(function()
        return find("^  M h$") ~= nil
      end, "the files of the amended commit")
    end,
  },
  {
    "a commit stays expanded across a rebase that stops and is continued",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      at(" later$")
      vim.cmd("normal >")
      wait_expanded(" later$")
      at("%x change$")
      expecting("stopped at %x+ change", function()
        vim.cmd("normal rm")
      end)
      h.sh(dir, "git commit -q --amend -m changed")
      vim.cmd("normal rr")
      h.settle()
      h.eq("later\nchanged\nbase\n", subjects(dir), "rebase continued")
      wait_expanded(" later$")
    end,
  },
  {
    "a rewrite whose replaced commits cannot be recorded still runs",
    function()
      local dir = h.repo(CHANGE)
      open_log(dir)
      at(" later$")
      vim.cmd("normal >")
      wait_expanded(" later$")
      require("kiln.repo").get(dir).rewrites_path = "/nonexistent/kiln/rewritten"
      at("%x change$")
      local msgs = expecting("moved %x+ change up", function()
        vim.cmd("normal rk")
      end)
      h.eq("change\nlater\nbase\n", subjects(dir))
      h.eq("", h.sh(dir, "test -d .git/rebase-merge && echo stuck || true"))
      -- Shown closed, as the commit it was is gone, and nothing else is said.
      wait_expanded(" later$", false)
      h.eq(1, #msgs, table.concat(msgs, "\n"))
    end,
  },
}
