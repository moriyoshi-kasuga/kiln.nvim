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

---Whether the push kiln ran has finished, as its notification tells.
local function pushed(msgs)
  for _, m in ipairs(msgs) do
    if m:find("^kiln: git push ") or m:find("^kiln: deleted [^ ]+/") then
      return true
    end
  end
  return false
end

---Wait until kiln has finished, and has said something.
local function wait_msg(msgs)
  h.settle()
  assert(#msgs > 0, "no message")
end

---Replace vim.ui[name] with a function answering through `pick` while `fn`
---runs, and until it has been asked (kiln asks after reading git), unless
---`never` says it must not be.
local function stub(name, pick, fn, never)
  local orig = vim.ui[name]
  local asked = false
  vim.ui[name] = function(...)
    asked = true
    return pick(...)
  end
  local ok, err = pcall(function()
    fn()
    if not never then
      h.wait(function()
        return asked
      end, "vim.ui." .. name)
    end
  end)
  vim.ui[name] = orig
  assert(ok, err)
end

local function open_status(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "status", kind = "replace" })
  h.wait(function()
    return h.lines()[1]:find("^Head:") ~= nil
  end, "status")
end

local function current(dir)
  return vim.trim(h.sh(dir, "git branch --show-current"))
end

local function open_branch(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "branch", kind = "replace" })
end

---Put the cursor on the first line matching `pat`, once there is one.
local function at(pat)
  local l
  h.wait(function()
    l = vim.fn.match(h.lines(), pat) + 1
    return l > 0
  end, pat)
  vim.api.nvim_win_set_cursor(0, { l, 0 })
  return l
end

---Answer vim.fn.confirm() with `answer` while `fn` runs and until
---`done(asked)` is true.
---The text shown at the right edge of a line, outside the text.
---@param lnum integer
local function virt(lnum)
  local out
  for _, m in
    ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { lnum - 1, 0 }, { lnum - 1, -1 }, {
      details = true,
    }))
  do
    out = m[4].virt_text or out
  end
  return out
end

local function answering(answer, fn, done)
  local asked = {}
  local orig = vim.fn.confirm
  vim.fn.confirm = function(m)
    table.insert(asked, m)
    return answer
  end
  local ok, err = pcall(function()
    fn()
    h.wait(function()
      return done(asked)
    end, "done")
  end)
  vim.fn.confirm = orig
  assert(ok, err)
  return asked
end

return {
  {
    "cob offers other branches, remote ones without a local branch, newest first",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent"
          .. " && GIT_COMMITTER_DATE=2000-01-01T00:00:00 git commit -q --allow-empty -m c1"
          .. " && git branch old && git commit -q --allow-empty -m c2 && git branch new"
          .. " && git update-ref refs/remotes/origin/new HEAD"
          .. " && git update-ref refs/remotes/origin/feature HEAD"
          .. " && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/new"
          .. " && git branch -q -u origin/new new"
      )
      open_status(dir)
      local offered
      local msgs, restore = capture()
      stub("select", function(items, opts, cb)
        offered = vim.tbl_map(opts.format_item, items)
        cb(items[#items])
      end, function()
        vim.cmd("normal oo")
      end)
      wait_msg(msgs)
      restore()
      -- old is on an older commit than the others, which tie on date.
      h.eq("old", offered[3])
      table.sort(offered)
      h.eq({ "new", "old", "origin/feature  (remote)" }, offered)
      h.eq("old", current(dir))
    end,
  },
  {
    "cob on a remote branch creates a tracking branch",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git update-ref refs/remotes/origin/feature HEAD"
      )
      open_status(dir)
      local msgs, restore = capture()
      stub("select", function(items, _, cb)
        cb(items[1])
      end, function()
        vim.cmd("normal oo")
      end)
      wait_msg(msgs)
      restore()
      h.eq("feature", current(dir))
      h.eq("origin/feature\n", h.sh(dir, "git rev-parse --abbrev-ref feature@{upstream}"))
    end,
  },
  {
    "oo on a remote branch fails as git does when a local branch of its name does not track it",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git update-ref refs/remotes/origin/feature HEAD && git branch feature"
      )
      open_status(dir)
      local msgs, restore = capture()
      stub("select", function(items, _, cb)
        for _, i in ipairs(items) do
          if (type(i) == "table" and i.name or i) == "origin/feature" then
            return cb(i)
          end
        end
      end, function()
        vim.cmd("normal oo")
      end)
      wait_msg(msgs)
      restore()
      h.eq("main", current(dir))
      h.eq("", h.sh(dir, "git config --get branch.feature.merge || true"))
      assert(msgs[#msgs]:find("already exists", 1, true), msgs[#msgs])
    end,
  },
  {
    "leaving a commit on no branch names it with its hash",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git checkout -q --detach"
          .. " && git commit -q --allow-empty -m lost"
      )
      local lost = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_status(dir)
      local msgs, restore = capture()
      stub("select", function(items, _, cb)
        cb(items[1])
      end, function()
        vim.cmd("normal oo")
      end)
      h.wait(function()
        return #msgs >= 2
      end, "messages")
      restore()
      h.eq("main", current(dir))
      local want = ("left %s lost on no branch; :Kiln log %s and on there make a branch for it"):format(
        lost,
        lost
      )
      assert(vim.tbl_contains(msgs, "kiln: " .. want), vim.inspect(msgs))
    end,
  },
  {
    "the head of the branch view says that a rebase is going on, and of which branch",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git commit -q --allow-empty -m c2"
          .. " && (git rebase -q --exec false HEAD~1 >/dev/null 2>&1 || true)"
      )
      local short = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_branch(dir)
      at("^Head: (rebasing main) " .. short .. "$")
    end,
  },
  {
    "a commit whose change both sides have is marked in the comparison of a branch",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && git switch -qc topic"
          .. " && echo 2 > g && git add g && git commit -qm picked"
          .. " && echo 3 > k && git add k && git commit -qm only-topic"
          .. " && git switch -q main && echo m > m && git add m && git commit -qm only-main"
          .. " && git cherry-pick topic~ >/dev/null"
      )
      open_branch(dir)
      vim.api.nvim_win_set_cursor(0, { at("^  topic "), 0 })
      vim.cmd("normal >")
      local l = at("^      \\x\\+ picked$")
      h.eq({ { "= also in HEAD", "KilnInfo" } }, virt(l))
      h.eq(nil, virt(at("^      \\x\\+ .*only-topic$")))
      -- The cherry-pick on main is marked the other way.
      h.eq(
        { { "= also in topic", "KilnInfo" } },
        virt(vim.fn.match(h.lines(), "^      \\x\\+ .*picked$", l) + 1)
      )
    end,
  },
  {
    "cbn creates a branch at the commit under the cursor and cm merges",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1 && echo 2 > g && git add g && git commit -qm c2"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return vim.fn.match(h.lines(), " c1$") >= 0
      end, "log")
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), " c1$") + 1, 0 })
      local msgs, restore = capture()
      stub("input", function(_, cb)
        cb("topic")
      end, function()
        vim.cmd("normal on")
      end)
      wait_msg(msgs)
      restore()
      h.eq("topic", current(dir))
      h.eq("c1\n", h.sh(dir, "git log -1 --format=%s"))
      msgs, restore = capture()
      stub("select", function(items, _, cb)
        cb(items[1])
      end, function()
        vim.cmd("normal om")
      end)
      wait_msg(msgs)
      restore()
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "the branch view lists branches, switches with <CR> and compares with >",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git remote add origin "
          .. bare
          .. " && git push -qu origin main"
          .. " && git checkout -qb topic && echo t > t && git add t && git commit -qm t1"
          .. " && git checkout -q main && echo m > m && git add m && git commit -qm m1"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return h.lines()[1]:find("^Head:") ~= nil
      end, "status")
      vim.cmd("normal gb")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "Remote origin (1)")
      end, "branch view")
      local lines = h.lines()
      h.eq("Head: main", lines[1])
      h.eq("Local (2)", lines[3])
      assert(lines[4]:find("^%* main +origin/main %[ahead 1%] +%x+ m1$"), lines[4])
      assert(lines[5]:find("^  topic +%x+ t1$"), lines[5])
      -- The age of the tip is at the right edge, after the subject.
      h.eq("KilnInfo", virt(5)[1][2])
      -- > on topic lists what only it has and what only HEAD has.
      vim.api.nvim_win_set_cursor(0, { 5, 0 })
      vim.cmd("normal >")
      h.wait(function()
        return vim.tbl_contains(h.lines(), "    Only in topic (1)")
      end, "compare")
      lines = h.lines()
      assert(lines[7]:find("^      %x+ %(topic%) t1$"), lines[7])
      h.eq("    Only in HEAD (1)", lines[8])
      -- Commit lines take the commit operations: cherry-pick t1.
      vim.api.nvim_win_set_cursor(0, { 7, 0 })
      local msgs, restore = capture()
      vim.cmd("normal cp")
      wait_msg(msgs)
      h.eq("t1\n", h.sh(dir, "git log -1 --format=%s"))
      -- < on a commit line closes the branch.
      vim.cmd("normal <")
      h.wait(function()
        return not vim.tbl_contains(h.lines(), "    Only in HEAD (1)")
      end, "closed")
      -- <CR> opens the log of the branch, as gl does; oo switches to it.
      for k in pairs(msgs) do
        msgs[k] = nil
      end
      local branch_buf = vim.api.nvim_get_current_buf()
      local l = vim.fn.match(h.lines(), "^  topic") + 1
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
      h.wait(function()
        return h.lines()[1] == "Log: topic"
      end, "log of topic")
      h.eq("main", current(dir))
      vim.api.nvim_set_current_buf(branch_buf)
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^  topic") + 1, 0 })
      vim.cmd("normal oo")
      wait_msg(msgs)
      restore()
      h.eq("topic", current(dir))
      h.wait(function()
        return h.lines()[1] == "Head: topic"
      end, "head updated")
    end,
  },
  {
    "or renames, ou sets the upstream and od deletes branches",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git remote add origin "
          .. bare
          .. " && git push -q origin main && git branch done && git push -q origin done"
          .. " && git checkout -qb wip && git commit -q --allow-empty -m w && git checkout -q main"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "branch", kind = "replace" })
      local function at(pat)
        local l
        h.wait(function()
          l = vim.fn.match(h.lines(), pat) + 1
          return l > 0
        end, pat)
        vim.api.nvim_win_set_cursor(0, { l, 0 })
      end
      local msgs, restore = capture()
      at("^  done ")
      stub("input", function(_, cb)
        cb("finished")
      end, function()
        vim.cmd("normal or")
      end)
      wait_msg(msgs)
      at("^  finished ")
      for k in pairs(msgs) do
        msgs[k] = nil
      end
      stub("select", function(items, _, cb)
        for _, b in ipairs(items) do
          if b.name == "origin/done" then
            cb(b)
          end
        end
      end, function()
        vim.cmd("normal ou")
      end)
      wait_msg(msgs)
      h.eq("origin/done\n", h.sh(dir, "git rev-parse --abbrev-ref finished@{upstream}"))
      -- Refusing the question keeps the branch, merged or not.
      for k in pairs(msgs) do
        msgs[k] = nil
      end
      at("^  wip ")
      local orig = vim.fn.confirm
      local asked
      vim.fn.confirm = function(msg)
        asked = msg
        return 2
      end
      vim.cmd("normal od")
      h.wait(function()
        return asked ~= nil
      end, "asked")
      h.eq("Delete wip?", asked)
      h.settle()
      h.eq("wip\n", h.sh(dir, "git branch --list wip --format='%(refname:short)'"))
      vim.fn.confirm = function()
        return 1
      end
      vim.cmd("normal od")
      h.settle()
      h.eq("", h.sh(dir, "git branch --list wip"), "wip deleted")
      wait_msg(msgs)
      assert(msgs[1]:find("^kiln: deleted wip %(was %x+%)$"), msgs[1])
      -- A remote branch is deleted on the remote.
      for k in pairs(msgs) do
        msgs[k] = nil
      end
      at("^  origin/done ")
      vim.cmd("normal od")
      vim.fn.confirm = orig
      h.settle()
      h.eq("", h.sh(bare, "git branch --list done"), "remote branch deleted")
      h.wait(function()
        return table.concat(msgs, "\n"):find("deleting origin/done %(was %x+%)") ~= nil
      end, "remote deletion notified")
      restore()
    end,
  },
  {
    "away from a branch line, or renames the current branch and od picks the branch to delete",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git branch old")
      open_status(dir)
      local msgs, restore = capture()
      stub("input", function(opts, cb)
        h.eq("main", opts.default)
        cb("trunk")
      end, function()
        vim.cmd("normal or")
      end)
      wait_msg(msgs)
      h.eq("trunk", current(dir))
      local offered
      local orig = vim.fn.confirm
      vim.fn.confirm = function()
        return 1
      end
      stub("select", function(items, opts, cb)
        offered = vim.tbl_map(opts.format_item, items)
        cb(items[1])
      end, function()
        vim.cmd("normal od")
      end)
      h.settle()
      h.eq("", h.sh(dir, "git branch --list old"), "old deleted")
      vim.fn.confirm = orig
      restore()
      h.eq(1, #offered)
      assert(offered[1]:find("old"), offered[1])
    end,
  },
  {
    "oo on a branch line switches to it without asking",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git branch other")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "branch", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), "^  other ") + 1
        return l > 0
      end, "other")
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      local msgs, restore = capture()
      stub("select", function()
        error("should not ask")
      end, function()
        vim.cmd("normal oo")
      end, true)
      h.settle()
      h.eq("other", current(dir), "switched")
      restore()
    end,
  },
  {
    "opening a branch in a split opens its log there and switches nothing",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c && git branch other")
      require("kiln").setup({ mappings = { branch = { ["<C-x>"] = "open_split" } } })
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "branch", kind = "replace" })
      h.wait(function()
        return vim.fn.match(h.lines(), "^  other ") >= 0
      end, "branch listed")
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^  other ") + 1, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<C-x>"), "mx", false)
      h.wait(function()
        return #vim.api.nvim_list_wins() == 2 and h.lines()[1] == "Log: other"
      end, "log of other in a split")
      require("kiln").setup({})
      h.eq("main\n", h.sh(dir, "git branch --show-current"))
    end,
  },
  {
    "the current branch leads, merged branches are marked and sections fold",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git branch done && git commit -q --allow-empty -m c2 && git branch same"
          .. " && git update-ref refs/remotes/origin/x HEAD"
      )
      open_branch(dir)
      local l = at("^Local (3)$")
      local lines = h.lines()
      assert(lines[l + 1]:find("^%* main "), lines[l + 1])
      at("^  done \\+merged \\+\\x\\+ c1$")
      -- A branch at HEAD has nothing to clean up yet: no mark.
      at("^  same \\+\\x\\+ c2$")
      at("^Remote origin (1)$")
      vim.cmd("normal <")
      h.wait(function()
        return vim.fn.match(h.lines(), "origin/x") < 0
      end, "folded")
      h.eq("Remote origin (1)", h.lines()[vim.fn.line(".")])
      vim.cmd("normal >")
      at("^  origin/x ")
    end,
  },
  {
    "x deletes the selected branches after one question, and git keeps the current one",
    function()
      -- Dated, so that the branches are listed newest first: main, wip, old.
      local dir = h.repo(
        "export GIT_COMMITTER_DATE=2024-01-01T00:00:00Z"
          .. " && git commit -q --allow-empty -m c1 && git branch old && git checkout -qb wip"
          .. " && GIT_COMMITTER_DATE=2024-01-02T00:00:00Z git commit -q --allow-empty -m w"
          .. " && git checkout -q main"
          .. " && GIT_COMMITTER_DATE=2024-01-03T00:00:00Z git commit -q --allow-empty -m c2"
      )
      open_branch(dir)
      local l = at("^Local (3)$")
      vim.api.nvim_win_set_cursor(0, { l + 1, 0 })
      local msgs, restore = capture()
      local asked = answering(1, function()
        vim.cmd("normal V2jx")
      end, function()
        return table.concat(msgs, "\n"):find("deleted wip") ~= nil
      end)
      restore()
      h.eq({ "Delete main, wip and old?" }, asked)
      local all = table.concat(msgs, "\n")
      assert(all:find("delete failed: "), all)
      assert(all:find("deleted old %(was %x+%)"), all)
      assert(all:find("deleted wip %(was %x+%)"), all)
      h.eq("main\n", h.sh(dir, "git branch --format='%(refname:short)'"))
    end,
  },
  {
    "when some branches cannot be deleted, the others are still reported with their tips",
    function()
      local wt = vim.fs.normalize(vim.fn.tempname())
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git branch feat && git branch wt"
          .. " && git worktree add -q "
          .. wt
          .. " wt"
      )
      open_branch(dir)
      local msgs, restore = capture()
      local first = at("^  feat ")
      -- Marked as git branch marks it, with where it is checked out.
      local last = at("^+ wt ")
      h.eq(("  (in %s)"):format(vim.fn.fnamemodify(wt, ":~")), virt(last)[2][1])
      local ok, err = pcall(answering, 1, function()
        vim.api.nvim_win_set_cursor(0, { first, 0 })
        vim.cmd(("normal V%dGx"):format(last))
      end, function()
        return h.sh(dir, "git branch --list feat") == "" and #msgs > 0
      end)
      h.settle()
      restore()
      assert(ok, err)
      local all = table.concat(msgs, "\n")
      assert(all:find("deleted feat %(was %x+%)"), all)
      assert(all:find("wt"), all)
      assert(not all:find("deleted wt"), all)
      h.eq("wt\n", h.sh(dir, "git branch --list wt --format='%(refname:short)'"))
    end,
  },
  {
    "x on merged, unmerged and remote branches asks once and deletes them all",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      -- One date for every commit: the view lists branches newest first, and
      -- wip, committed a second later, would come before old.
      local dir = h.repo(
        "export GIT_COMMITTER_DATE=2000-01-01T00:00:00"
          .. " && git commit -q --allow-empty -m c1 && git remote add origin "
          .. bare
          .. " && git branch done && git push -q origin main done && git branch -q -D done"
          .. " && git branch old && git checkout -qb wip"
          .. " && git commit -q --allow-empty -m w && git checkout -q main"
      )
      h.sh(dir, "git fetch -q origin")
      open_branch(dir)
      local msgs, restore = capture()
      local asked = answering(1, function()
        local first = at("^  old ")
        local last = at("^  origin/done ")
        vim.api.nvim_win_set_cursor(0, { first, 0 })
        vim.cmd(("normal V%dGx"):format(last))
      end, function()
        return h.sh(bare, "git branch --list done") == ""
      end)
      h.wait(function()
        return pushed(msgs)
      end, "deleted on the remote")
      restore()
      h.eq({ "Delete old, wip and origin/done? origin/done is deleted on its remote." }, asked)
      h.eq("main\n", h.sh(dir, "git branch --format='%(refname:short)'"))
      local all = table.concat(msgs, "\n")
      for _, name in ipairs({ "old", "wip", "origin/done" }) do
        assert(all:find(name:gsub("%p", "%%%0") .. " %(was %x+%)"), all)
      end
      -- The push with its leases is in :Kiln output, not in the notification.
      assert(all:find("kiln: deleted origin/done %(was %x+%)"), all)
      assert(not all:find("force-with-lease", 1, true), all)
    end,
  },
  {
    "with confirm_discard off, local branches go without asking and remote ones still ask",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git remote add origin "
          .. bare
          .. " && git branch done && git push -q origin main done && git branch -q -D done"
          .. " && git checkout -qb wip && git commit -q --allow-empty -m w && git checkout -q main"
      )
      h.sh(dir, "git fetch -q origin")
      open_branch(dir)
      require("kiln").setup({ confirm_discard = false })
      local ok, err = pcall(function()
        local asked = answering(2, function()
          at("^  wip ")
          vim.cmd("normal x")
        end, function()
          return h.sh(dir, "git branch --list wip") == ""
        end)
        h.eq({}, asked)
        asked = answering(2, function()
          at("^  origin/done ")
          vim.cmd("normal x")
        end, function(a)
          return #a > 0
        end)
        h.eq({ "Delete origin/done? It is deleted on its remote." }, asked)
        h.settle()
        h.eq("done\n", h.sh(bare, "git branch --list done --format='%(refname:short)'"))
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "deleting a remote branch leaves it when it moved since the fetch",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git remote add origin "
          .. bare
          .. " && git branch done && git push -q origin main done && git fetch -q origin"
          .. " && git branch -q -D done"
      )
      -- Someone else pushes to done after our fetch.
      local other = vim.fs.normalize(vim.fn.tempname())
      h.sh(vim.fs.dirname(other), "git clone -q " .. bare .. " " .. other)
      h.sh(
        other,
        "git -c user.name=o -c user.email=o@example.invalid commit -q --allow-empty -m theirs"
          .. " && git push -q origin HEAD:done"
      )
      local theirs = h.sh(other, "git rev-parse HEAD")
      open_branch(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        answering(1, function()
          at("^  origin/done ")
          vim.cmd("normal x")
        end, function()
          return pushed(msgs)
        end)
        h.settle()
      end)
      restore()
      assert(ok, err)
      h.eq(theirs, h.sh(bare, "git rev-parse done"))
    end,
  },
  {
    "rb rebases the current branch onto the branch under the cursor, pushed or not",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git remote add origin "
          .. bare
          .. " && git checkout -qb topic && echo t > t && git add t && git commit -qm t1"
          .. " && git push -qu origin topic"
          .. " && git checkout -q main && echo m > m && git add m && git commit -qm m1"
          .. " && git checkout -q topic"
      )
      open_branch(dir)
      at("^  main ")
      local msgs, restore = capture()
      local asked
      local ok, err = pcall(function()
        asked = answering(2, function()
          vim.cmd("normal rb")
        end, function()
          for _, m in ipairs(msgs) do
            if m:find("rebased onto main; HEAD was %x+") then
              return true
            end
          end
        end)
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq({}, asked)
      h.eq("t1\nm1\nbase\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "of fast-forwards a branch to its upstream, the current one away from a branch line",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git commit -q --allow-empty -m c2 && git update-ref refs/remotes/origin/main HEAD"
          .. " && git reset -q --hard HEAD~ && git branch old && git branch div"
          .. " && git branch -q -u origin/main && git branch -q -u origin/main old"
          .. " && git checkout -q div && git commit -q --allow-empty -m d"
          .. " && git branch -q -u origin/main && git checkout -q main"
      )
      local c2 = h.sh(dir, "git rev-parse origin/main")
      open_branch(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        at("^  old ")
        vim.cmd("normal of")
        h.settle()
        h.eq(c2, h.sh(dir, "git rev-parse old"), "old fast-forwarded")
        at("^  div ")
        vim.cmd("normal of")
        h.wait(function()
          return table.concat(msgs, "\n"):find("fast-forward failed", 1, true) ~= nil
        end, "div refused")
        at("^Head:")
        vim.cmd("normal of")
        h.settle()
        h.eq(c2, h.sh(dir, "git rev-parse main"), "main fast-forwarded")
        -- Once the view shows where old is now.
        h.wait(function()
          return vim.iter(h.lines()):any(function(l)
            return l:find("^  old ") and l:find(c2:sub(1, 7), 1, true)
          end)
        end, "old redrawn")
        at("^  old ")
        vim.cmd("normal of")
        h.wait(function()
          return table
            .concat(msgs, "\n")
            :find("old is already up to date with origin/main", 1, true) ~= nil
        end, "old up to date")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      assert(table.concat(msgs, "\n"):find("fast%-forwarded old from %x+ to %x+"))
      h.eq("", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "oo offers the branch HEAD was on before first",
    function()
      local dir = h.repo(
        "git commit -q --allow-empty -m c1 && git branch a"
          .. " && git commit -q --allow-empty -m c2 && git branch b"
          .. " && git checkout -q a && git checkout -q main"
      )
      open_status(dir)
      local offered, kind, prompt
      stub("select", function(items, opts, cb)
        offered = vim.tbl_map(opts.format_item, items)
        kind, prompt = opts.kind, opts.prompt
        cb(nil)
      end, function()
        vim.cmd("normal oo")
      end)
      h.eq({ "a", "b" }, offered)
      -- A picker that replaces vim.ui.select can tell kiln's branches apart,
      -- and pickers that turn a final ":" into their own prompt do.
      h.eq("kiln.branch", kind)
      h.eq("Switch to: ", prompt)
    end,
  },
  {
    "u takes a commit of the compare section out of the history, as in the log",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git branch topic"
          .. " && echo m > m && git add m && git commit -qm m1"
      )
      open_branch(dir)
      at("^  topic")
      vim.cmd("normal >")
      at("^      \\x\\+ .*m1$")
      local msgs, restore = capture()
      vim.cmd("normal u")
      wait_msg(msgs)
      restore()
      h.eq("base\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("?? m\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "on a branch line, rx and oc take its tip, pp pushes it and cp points to >",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git remote add origin "
          .. bare
          .. " && git push -qu origin main"
          .. " && git checkout -qb topic && git push -qu origin topic"
          .. " && echo t > t && git add t && git commit -qm t1"
          .. " && git checkout -q main && echo m > m && git add m && git commit -qm m1"
      )
      -- pp on topic pushes topic, not the current branch.
      open_branch(dir)
      at("^  topic")
      local msgs, restore = capture()
      vim.cmd("normal pp")
      h.wait(function()
        return #msgs > 1
      end, "pushed")
      restore()
      h.eq("t1\n", h.sh(bare, "git log -1 --format=%s topic"), vim.inspect(msgs))
      h.eq("base\n", h.sh(bare, "git log -1 --format=%s main"))
      -- A remote branch is not pushed.
      open_branch(dir)
      at("^  origin/main")
      msgs, restore = capture()
      vim.cmd("normal pp")
      restore()
      assert(msgs[1]:find("origin/main is a remote branch"), msgs[1])
      -- cp has no commit to take there.
      at("^  topic")
      msgs, restore = capture()
      vim.cmd("normal cp")
      restore()
      assert(msgs[1]:find("> lists the commits only topic has"), msgs[1])
      -- rx resets to the tip of origin/main.
      open_branch(dir)
      at("^  origin/main")
      msgs, restore = capture()
      answering(1, function()
        vim.cmd("normal rx")
      end, function()
        return #msgs > 0
      end)
      restore()
      assert(msgs[1]:find("reset %(soft%) to origin/main"), msgs[1])
      h.eq("base\n", h.sh(dir, "git log -1 --format=%s"))
      -- oc checks out the tip of topic, detached.
      open_branch(dir)
      at("^  topic")
      msgs, restore = capture()
      vim.cmd("normal oc")
      wait_msg(msgs)
      restore()
      h.eq("t1\n", h.sh(dir, "git log -1 --format=%s"))
      h.eq("", h.sh(dir, "git symbolic-ref -q HEAD || true"))
    end,
  },
  {
    "branches named like a tag are shown by their name and used instead of the tag",
    function()
      local bare = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(bare, "p")
      h.sh(bare, "git init -q --bare -b main")
      -- The tags x and origin/y are at base; the branches x and origin/y are
      -- a commit ahead.
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git tag x && git tag origin/y"
          .. " && git remote add origin "
          .. bare
          .. " && git switch -qc x && echo x > f && git commit -qam x1"
          .. " && git switch -qc y refs/tags/x && echo y > f && git commit -qam y1"
          .. " && git push -q origin y && git switch -q main && git branch -qD y"
          .. " && echo m > m && git add m && git commit -qm m1"
      )
      local repo = require("kiln.repo").get(dir)
      local branch = require("kiln.branch")
      local function find(name)
        local list
        require("kiln.async").run(function()
          list = branch.list(repo)
        end)
        h.wait(function()
          return list ~= nil
        end, "branches")
        for _, b in ipairs(list) do
          if b.name == name then
            return b
          end
        end
        error("no branch " .. name .. " in " .. vim.inspect(list))
      end
      local function rev(r)
        return vim.trim(h.sh(dir, "git rev-parse " .. r))
      end
      local msgs, restore = capture()
      local ok, err = pcall(function()
        open_branch(dir)
        at("^  x ")
        at("^  origin/y ")
        -- Merging and rebasing take the branch, a commit ahead of the tag.
        branch.merge(repo, find("x"))
        h.settle()
        assert(h.sh(dir, "git log -1 --format=%s") ~= "m1\n", "main merged x")
        h.settle()
        h.eq("Merge branch 'heads/x'\n", h.sh(dir, "git log -1 --format=%s"))
        h.eq(rev("refs/heads/x"), rev("main^2"))
        h.sh(dir, "git reset -q --hard refs/tags/x")
        branch.rebase(repo, find("x"))
        h.settle()
        h.eq(rev("refs/heads/x"), rev("main"), "main rebased onto x")
        h.settle()
        -- Switching to the remote branch creates y, tracking it.
        branch.switch(repo, find("origin/y"))
        h.settle()
        h.eq("y", current(dir), "switched to y")
        h.settle()
        h.eq("refs/remotes/origin/y\n", h.sh(dir, "git rev-parse --symbolic-full-name y@{u}"))
        branch.switch(repo, find("x"))
        h.settle()
        h.eq("x", current(dir), "switched to x")
        h.settle()
        open_branch(dir)
        h.wait(function()
          return h.lines()[1] == "Head: x"
        end, "Head: x")
        -- Pushing sends the branch, not the tag, and sets its upstream.
        require("kiln.ops").push(repo, false, find("x"))
        h.settle()
        h.eq("refs/heads/x\n", h.sh(dir, "git config branch.x.merge"))
        h.eq("refs/heads/x\nrefs/heads/y\n", h.sh(bare, "git for-each-ref --format='%(refname)'"))
        h.eq("refs/remotes/origin/x\n", h.sh(dir, "git rev-parse --symbolic-full-name x@{u}"))
        stub("input", function(_, cb)
          cb("z")
        end, function()
          branch.rename(repo, find("x"))
        end)
        h.settle()
        h.eq("z", current(dir), "renamed to z")
        -- A remote branch is neither renamed nor fast-forwarded.
        branch.rename(repo, find("origin/y"))
        branch.fast_forward(repo, find("origin/y"))
        h.wait(function()
          local all = table.concat(msgs, "\n")
          return all:find("only local branches can be renamed", 1, true)
            and all:find("only local branches are fast-forwarded", 1, true)
        end, "remote branch refused")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
    end,
  },
  {
    "oN branches off HEAD whatever commit is under the cursor",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git commit -q --allow-empty -m c2")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      at(" c1$")
      local msgs, restore = capture()
      stub("input", function(_, cb)
        cb("topic")
      end, function()
        vim.cmd("normal oN")
      end)
      wait_msg(msgs)
      restore()
      h.eq("topic", current(dir))
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "oR, oF and oU act on the current branch on another branch line",
    function()
      local dir = h.repo(
        "git remote add origin /nonexistent && git commit -q --allow-empty -m c1"
          .. " && git commit -q --allow-empty -m c2 && git update-ref refs/remotes/origin/main HEAD"
          .. " && git update-ref refs/remotes/origin/other HEAD"
          .. " && git reset -q --hard HEAD~ && git branch other && git branch -q -u origin/main"
      )
      local c1 = h.sh(dir, "git rev-parse HEAD")
      local c2 = h.sh(dir, "git rev-parse origin/main")
      open_branch(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        at("^  other ")
        vim.cmd("normal oF")
        h.settle()
        h.eq(c2, h.sh(dir, "git rev-parse main"), "main fast-forwarded")
        h.eq(c1, h.sh(dir, "git rev-parse other"))
        at("^  other ")
        stub("select", function(items, _, cb)
          for _, b in ipairs(items) do
            if b.name == "origin/other" then
              cb(b)
            end
          end
        end, function()
          vim.cmd("normal oU")
        end)
        h.settle()
        h.eq("origin/other\n", h.sh(dir, "git rev-parse --abbrev-ref main@{upstream}"))
        at("^  other ")
        stub("input", function(_, cb)
          cb("renamed")
        end, function()
          vim.cmd("normal oR")
        end)
        h.settle()
        h.eq("renamed", current(dir), "main renamed")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("other\nrenamed\n", h.sh(dir, "git branch --format='%(refname:short)'"))
      h.eq("", h.sh(dir, "git config branch.other.merge || true"))
    end,
  },
  {
    "oO, oM, oD and rB pick a branch even on a branch line",
    function()
      local dir = h.repo(
        "echo 0 > f && git add f && git commit -qm base && git branch a"
          .. " && git switch -q -c b && echo 1 > g && git add g && git commit -qm b1"
          .. " && git switch -q main && echo 2 > h && git add h && git commit -qm m1"
      )
      open_branch(dir)
      local msgs, restore = capture()
      local calls = 0
      local function pick_b(items, _, cb)
        calls = calls + 1
        for _, b in ipairs(items) do
          if b.name == "b" then
            cb(b)
          end
        end
      end
      local ok, err = pcall(function()
        at("^  a ")
        stub("select", pick_b, function()
          vim.cmd("normal oO")
        end)
        h.settle()
        h.eq("b", current(dir), "switched to b")
        h.sh(dir, "git switch -q main")
        at("^  a ")
        answering(2, function()
          stub("select", pick_b, function()
            vim.cmd("normal rB")
          end)
        end, function()
          return h.sh(dir, "git log -1 --format=%s HEAD~") == "b1\n"
        end)
        h.sh(dir, "git reset -q --hard HEAD~2 && git commit -q --allow-empty -m m2")
        at("^  a ")
        stub("select", pick_b, function()
          vim.cmd("normal oM")
        end)
        h.settle()
        h.eq(
          "yes\n",
          h.sh(dir, "git merge-base --is-ancestor b HEAD && echo yes || true"),
          "b merged"
        )
        at("^  a ")
        answering(1, function()
          stub("select", pick_b, function()
            vim.cmd("normal oD")
          end)
        end, function()
          return h.sh(dir, "git branch --list b") == ""
        end)
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(4, calls)
      h.eq("a\nmain\n", h.sh(dir, "git branch --format='%(refname:short)'"))
    end,
  },
}
