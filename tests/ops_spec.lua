local h = require("helpers")

local HISTORY = "for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done"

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

---Answer vim.fn.confirm() with `answers` in turn while `fn` runs.
local function confirming(answers, fn)
  local orig = vim.fn.confirm
  local i = 0
  vim.fn.confirm = function()
    i = i + 1
    return answers[i]
  end
  local ok, err = pcall(fn)
  vim.fn.confirm = orig
  assert(ok, err)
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

local function wait_msg(msgs)
  h.wait(function()
    return #msgs > 0
  end, "git finished")
end

return {
  {
    "oc checks out a commit on a detached HEAD",
    function()
      local dir = h.repo(HISTORY)
      log_at(dir, "c2")
      local msgs, restore = capture()
      vim.cmd("normal oc")
      wait_msg(msgs)
      restore()
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("", h.sh(dir, "git symbolic-ref -q HEAD || true"))
    end,
  },
  {
    "X resets to a commit with the chosen mode",
    function()
      local dir = h.repo(HISTORY)
      log_at(dir, "c2")
      local msgs, restore = capture()
      confirming({ 1 }, function()
        vim.cmd("normal rx")
      end)
      wait_msg(msgs)
      restore()
      assert(msgs[1]:find("reset %(soft%)"), msgs[1])
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("A  f3\n", h.sh(dir, "git status --porcelain"))
      -- A hard reset with changes asks again; answering no keeps everything.
      log_at(dir, "c1")
      msgs, restore = capture()
      local asked = {}
      local answers = { 3, 2 }
      local orig = vim.fn.confirm
      vim.fn.confirm = function(m)
        table.insert(asked, m)
        return answers[#asked]
      end
      local ok, err = pcall(function()
        vim.cmd("normal rx")
        h.wait(function()
          return #asked == 2
        end, "asked twice")
        h.settle()
      end)
      vim.fn.confirm = orig
      restore()
      assert(ok, err)
      h.eq({}, msgs)
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
      -- With confirm_discard off, only the mode is asked.
      require("kiln").setup({ confirm_discard = false })
      log_at(dir, "c1")
      asked = {}
      answers = { 3 }
      vim.fn.confirm = function(m)
        table.insert(asked, m)
        return answers[#asked]
      end
      msgs, restore = capture()
      ok, err = pcall(function()
        vim.cmd("normal rx")
        wait_msg(msgs)
      end)
      restore()
      vim.fn.confirm = orig
      require("kiln").setup({})
      assert(ok, err)
      h.eq(1, #asked)
      h.eq("c1\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "rd drops a commit after asking, without showing the todo list",
    function()
      local dir = h.repo(HISTORY)
      log_at(dir, "c2")
      local msgs, restore = capture()
      local asked, answer = {}, 2
      local orig = vim.fn.confirm
      vim.fn.confirm = function(m)
        table.insert(asked, m)
        return answer
      end
      vim.cmd("normal rd")
      h.wait(function()
        return #asked == 1
      end, "asked")
      h.eq({}, msgs)
      answer = 1
      vim.cmd("normal rd")
      wait_msg(msgs)
      vim.fn.confirm = orig
      restore()
      h.eq(nil, edit_buf())
      assert(asked[1]:find("^Drop %x+ c2%?$"), asked[1])
      assert(msgs[1]:find("^kiln: dropped %x+ c2; HEAD was %x+$"), msgs[1])
      h.eq("c3\nc1\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "rw refuses a merge commit",
    function()
      local dir = h.repo(
        HISTORY
          .. " && git checkout -qb side HEAD~ && echo s > s && git add s && git commit -qm side"
          .. " && git checkout -q main && git merge -q --no-edit side"
      )
      log_at(dir, "Merge branch 'side'")
      local msgs, restore = capture()
      vim.cmd("normal rw")
      wait_msg(msgs)
      restore()
      assert(msgs[1]:find("cannot reword a merge commit"), msgs[1])
      h.eq(nil, edit_buf())
    end,
  },
  {
    "cr reverts selected commits newest first, each message open",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1"
          .. " && echo b >> f && git commit -qam c2 && echo c >> f && git commit -qam c3"
      )
      log_at(dir, "c3")
      local msgs, restore = capture()
      vim.api.nvim_feedkeys("Vjcr", "mx", false)
      -- git opens the message of each revert in turn: c3 first, then c2.
      for _, subject in ipairs({ "c3", "c2" }) do
        local buf
        h.wait(function()
          buf = edit_buf()
          return buf ~= nil
            and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == ('Revert "%s"'):format(subject)
        end, "message of the revert of " .. subject)
        vim.api.nvim_buf_call(buf, function()
          vim.cmd("write")
        end)
        h.wait(function()
          return edit_buf() ~= buf
        end, "message handed back")
      end
      wait_msg(msgs)
      restore()
      h.eq('Revert "c2"\nRevert "c3"\nc3\nc2\nc1\n', h.sh(dir, "git log --format=%s"))
      h.eq("a\n", h.sh(dir, "cat f"))
    end,
  },
  {
    "revert_no_commit reverts the selected commits into the index without committing",
    function()
      require("kiln").setup({ mappings = { common = { zr = "revert_no_commit" } } })
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1"
          .. " && echo b >> f && git commit -qam c2 && echo c >> f && git commit -qam c3"
      )
      log_at(dir, "c3")
      vim.api.nvim_feedkeys("Vjzr", "mx", false)
      h.settle()
      h.eq("M  f\n", h.sh(dir, "git status --porcelain"), "reverted into the index")
      require("kiln").setup({})
      h.eq("a\n", h.sh(dir, "git show :f"))
      h.eq("c3\nc2\nc1\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "commit keys refuse stash entries",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm c1 && echo b >> f && git stash -q"
          .. " && echo c > g && git add g"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), "stash@{0}") + 1
        return l > 0
      end, "stash line")
      for _, key in ipairs({ "oc", "rx", "cf", "cs", "ci", "cq", "cp", "cr" }) do
        vim.api.nvim_win_set_cursor(0, { l, 0 })
        local msgs, restore = capture()
        vim.cmd("normal " .. key)
        wait_msg(msgs)
        restore()
        assert(msgs[1]:find("stash@{0} is a stash entry"), key .. ": " .. msgs[1])
      end
      h.eq("c1\n", h.sh(dir, "git log --format=%s"))
      h.eq("main\n", h.sh(dir, "git symbolic-ref --short HEAD"))
    end,
  },
  {
    "cp cherry-picks selected commits oldest first",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git checkout -qb side"
          .. " && for i in 1 2 3; do echo $i > s$i; git add s$i; git commit -qm s$i; done"
          .. " && git checkout -q main"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln log side kind=replace")
      local l2
      h.wait(function()
        l2 = vim.fn.match(h.lines(), " s2$") + 1
        return l2 > 0
      end, "side log")
      -- Select s3 and s2; they are applied as s2, then s3.
      vim.api.nvim_win_set_cursor(0, { l2 - 1, 0 })
      local msgs, restore = capture()
      vim.api.nvim_feedkeys("Vjcp", "mx", false)
      wait_msg(msgs)
      restore()
      h.eq("s3\ns2\nbase\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "ra aborts git am, not a rebase",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm base && git switch -qc other"
          .. " && echo other > f && git commit -qam other && git switch -q main"
          .. " && echo mine > f && git commit -qam mine"
          .. " && git format-patch -1 other --stdout > .git/p && (git am -q .git/p >/dev/null 2>&1 || true)"
      )
      log_at(dir, "mine")
      local msgs, restore = capture()
      vim.cmd("normal ra")
      wait_msg(msgs)
      restore()
      h.eq("", h.sh(dir, "ls .git | grep rebase-apply || true"))
      assert(msgs[1]:find("git am %-%-abort"), msgs[1])
      h.eq("mine\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "a conflicting cherry-pick is continued or aborted with rr / ra",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git checkout -qb side"
          .. " && echo b > f && git commit -qam side1 && git checkout -q main"
          .. " && echo c > f && git commit -qam main1"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      vim.cmd("Kiln log side kind=replace")
      h.wait(function()
        return vim.fn.match(h.lines(), " side1$") >= 0
      end, "side log")
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " side1$") + 1, 0 })
      local msgs, restore = capture()
      vim.cmd("normal cp")
      wait_msg(msgs)
      restore()
      -- The conflict, not the progress before it, and what to do about it.
      assert(msgs[1]:find("failed: CONFLICT (content): Merge conflict in f", 1, true), msgs[1])
      assert(msgs[1]:find("; f with conflicts: resolve them, then stage them with s"), msgs[1])
      assert(msgs[1]:find("continue with rr or abort with ra", 1, true), msgs[1])
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return vim.fn.match(
          h.lines(),
          [[^In progress: cherry-pick of \x\+ side1  (rr continue, rs skip, ra abort)$]]
        ) >= 0
      end, "operation in header")
      msgs, restore = capture()
      vim.cmd("normal ra")
      wait_msg(msgs)
      restore()
      h.eq("main1\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "a hard rx without anything in the way asks only for the mode",
    function()
      local dir = h.repo(HISTORY .. " && echo scratch > untracked.txt")
      log_at(dir, "c1")
      local asked = h.confirming(3, function()
        local msgs, restore = capture()
        vim.cmd("normal rx")
        wait_msg(msgs)
        restore()
      end)
      h.eq(1, #asked)
      h.eq("c1\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("scratch\n", h.sh(dir, "cat untracked.txt"))
    end,
  },
  {
    "a cherry-pick of several commits stays in progress after one is committed by hand",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git checkout -qb side"
          .. " && echo b > f && git commit -qam side1 && echo g > g && git add g"
          .. " && git commit -qm side2 && git checkout -q main"
          .. " && echo c > f && git commit -qam main1"
          .. " && (git cherry-pick side~1 side || true)"
          .. " && echo b > f && git add f && git -c core.editor=true commit -q --no-edit"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return vim.fn.match(h.lines(), [[^In progress: cherry-pick  (rr continue, ra abort)$]]) >= 0
      end, "operation in header")
      local msgs, restore = capture()
      vim.cmd("normal rr")
      wait_msg(msgs)
      restore()
      h.eq("side2\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
}
