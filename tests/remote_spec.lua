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

---Wait for a notification matching `pat` and return it.
local function wait_for(msgs, pat)
  local found
  h.wait(function()
    for _, m in ipairs(msgs) do
      if m:find(pat) then
        found = m
        return true
      end
    end
  end, pat)
  return found
end

---A repository with a commit and a bare remote "origin" that has not seen it.
local function with_remote()
  local bare = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(bare, "p")
  h.sh(bare, "git init -q --bare -b main")
  local dir =
    h.repo("echo 1 > f && git add f && git commit -qm c1 && git remote add origin " .. bare)
  return dir, bare
end

---Press `keys` on the line of local branch `name` in the branch view.
local function in_branch_view(dir, name, keys)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "branch", kind = "replace" })
  local l
  h.wait(function()
    l = vim.fn.match(h.lines(), "\\<" .. name .. "\\>") + 1
    return l > 0
  end, name)
  vim.api.nvim_win_set_cursor(0, { l, 0 })
  vim.cmd("normal " .. keys)
end

---A second bare remote "fork" for `dir`.
local function add_fork(dir)
  local fork = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(fork, "p")
  h.sh(fork, "git init -q --bare -b main")
  h.sh(dir, "git remote add fork " .. fork)
  return fork
end

local function open_status(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "status", kind = "replace" })
  h.wait(function()
    return h.lines()[1]:find("^Head:") ~= nil
  end, "status")
end

return {
  {
    "pp pushes and sets the upstream when there is none",
    function()
      local dir, bare = with_remote()
      open_status(dir)
      local msgs, restore = capture()
      vim.cmd("normal pp")
      local m = wait_for(msgs, "git push %-%-set%-upstream origin refs/heads/main")
      restore()
      assert(not m:find("failed"), m)
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s main"))
      h.eq("origin/main\n", h.sh(dir, "git rev-parse --abbrev-ref @{upstream}"))
    end,
  },
  {
    "pp on another branch does not push it over the upstream it was started from",
    function()
      local dir, bare = with_remote()
      h.sh(
        dir,
        "git push -qu origin main && git branch -q --track feat origin/main"
          .. " && git switch -q feat && git commit -q --allow-empty -m f1 && git switch -q main"
      )
      local msgs, restore = capture()
      local ok, err = pcall(function()
        in_branch_view(dir, "feat", "pp")
        wait_for(msgs, "different names")
      end)
      restore()
      assert(ok, err)
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s main"))
      h.eq("", h.sh(bare, "git branch --list feat"))
    end,
  },
  {
    "pp and px on another branch push it to its upstream of the same name",
    function()
      local dir, bare = with_remote()
      h.sh(
        dir,
        "git push -qu origin main && git switch -q -c feat && git push -qu origin feat"
          .. " && git commit -q --allow-empty -m f1 && git switch -q main"
      )
      local msgs, restore = capture()
      -- px asks first.
      local confirm = vim.fn.confirm
      vim.fn.confirm = function()
        return 1
      end
      local ok, err = pcall(function()
        in_branch_view(dir, "feat", "pp")
        local m = wait_for(msgs, "git push origin")
        assert(not m:find("failed"), m)
        h.eq("f1\n", h.sh(bare, "git log -1 --format=%s feat"))
        h.sh(dir, "git branch -q -f feat feat~")
        vim.cmd("normal px")
        m = wait_for(msgs, "git push %-%-force%-with%-lease origin")
        assert(not m:find("failed"), m)
      end)
      restore()
      vim.fn.confirm = confirm
      assert(ok, err)
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s feat"))
    end,
  },
  {
    "push.default decides where another branch goes",
    function()
      local d = require("kiln.ops").push_destination
      local up = { remote = "origin", ref = "refs/heads/main", name = "origin/main" }
      local function with(mode)
        return vim.tbl_extend("force", up, { mode = mode })
      end
      h.eq("refs/heads/feat", d("feat", "origin", with("current")))
      h.eq("refs/heads/main", d("feat", "origin", with("upstream")))
      h.eq(nil, (d("feat", "fork", with("upstream"))))
      h.eq(nil, (d("feat", "origin", with("nothing"))))
      h.eq(nil, (d("feat", "origin", with("simple"))))
      h.eq("refs/heads/main", d("main", "origin", with("simple")))
      h.eq("refs/heads/feat", d("feat", "fork", with("simple")))
      local none = { mode = "simple", remote = "", ref = "", name = "" }
      h.eq("refs/heads/feat", d("feat", "fork", none))
      h.eq(nil, (d("feat", "fork", vim.tbl_extend("force", none, { mode = "upstream" }))))
    end,
  },
  {
    "pp on another branch goes to its pushRemote",
    function()
      local dir, bare = with_remote()
      local fork = add_fork(dir)
      h.sh(
        dir,
        "git push -qu origin main && git branch -q --track feat origin/main"
          .. " && git config branch.feat.pushRemote fork"
      )
      local msgs, restore = capture()
      local ok, err = pcall(function()
        in_branch_view(dir, "feat", "pp")
        local m = wait_for(msgs, "git push")
        assert(not m:find("failed"), m)
      end)
      restore()
      assert(ok, err)
      h.eq("c1\n", h.sh(fork, "git log -1 --format=%s feat"))
      h.eq("", h.sh(bare, "git branch --list feat"))
    end,
  },
  {
    "pp on a branch without an upstream goes to remote.pushDefault and leaves the upstream alone",
    function()
      local dir, bare = with_remote()
      local fork = add_fork(dir)
      h.sh(dir, "git config remote.pushDefault fork")
      open_status(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal pp")
        local m = wait_for(msgs, "git push")
        assert(not m:find("failed"), m)
      end)
      restore()
      assert(ok, err)
      h.eq("c1\n", h.sh(fork, "git log -1 --format=%s main"))
      h.eq("", h.sh(bare, "git branch --list main"))
      h.eq("", h.sh(dir, "git config --get branch.main.merge || true"))
    end,
  },
  {
    "pp on a branch without an upstream whose pushDefault is its own remote sets the upstream",
    function()
      -- git push refuses here with push.default simple: it wants an upstream.
      local dir, bare = with_remote()
      h.sh(dir, "git config remote.pushDefault origin && git branch topic")
      local msgs, restore = capture()
      local ok, err = pcall(function()
        in_branch_view(dir, "topic", "pp")
        local m = wait_for(msgs, "git push")
        assert(not m:find("failed"), m)
      end)
      restore()
      assert(ok, err)
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s topic"))
      h.eq("refs/heads/topic\n", h.sh(dir, "git config --get branch.topic.merge"))
    end,
  },
  {
    "pp on another branch refuses when push.default is nothing",
    function()
      local dir, bare = with_remote()
      h.sh(
        dir,
        "git push -qu origin main && git branch -q --track feat origin/main"
          .. " && git config push.default nothing"
      )
      local msgs, restore = capture()
      local ok, err = pcall(function()
        in_branch_view(dir, "feat", "pp")
        wait_for(msgs, "push.default")
      end)
      restore()
      assert(ok, err)
      h.eq("", h.sh(bare, "git branch --list feat"))
    end,
  },
  {
    "pf fetches and pl pulls",
    function()
      local dir, bare = with_remote()
      h.sh(dir, "git push -qu origin main")
      local other = vim.fs.normalize(vim.fn.tempname())
      h.sh(vim.fs.dirname(other), "git clone -q " .. bare .. " " .. other)
      h.sh(
        other,
        "git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m c2 && git push -q"
      )
      open_status(dir)
      local msgs, restore = capture()
      vim.cmd("normal pf")
      wait_for(msgs, "git fetch")
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s origin/main"))
      h.wait(function()
        return vim.tbl_contains(h.lines(), "Unpulled from origin/main (1)")
      end, "unpulled section")
      vim.cmd("normal pl")
      wait_for(msgs, "git pull")
      restore()
      h.eq("c2\n", h.sh(dir, "git log -1 --format=%s"))
    end,
  },
  {
    "pl that rebases local commits reports the previous HEAD",
    function()
      local dir, bare = with_remote()
      h.sh(dir, "git push -qu origin main && git config pull.rebase true")
      local other = vim.fs.normalize(vim.fn.tempname())
      h.sh(vim.fs.dirname(other), "git clone -q " .. bare .. " " .. other)
      h.sh(
        other,
        "git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m theirs"
          .. " && git push -q"
      )
      h.sh(dir, "echo 2 > g && git add g && git commit -qm mine")
      local before = vim.trim(h.sh(dir, "git rev-parse --short HEAD"))
      open_status(dir)
      local msgs, restore = capture()
      local m
      local ok, err = pcall(function()
        vim.cmd("normal pl")
        m = wait_for(msgs, "git pull")
      end)
      restore()
      assert(ok, err)
      assert(m:find("HEAD was " .. before, 1, true), m)
      h.eq("mine\ntheirs\nc1\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "pl that merges keeps the index as git leaves it",
    function()
      local dir, bare = with_remote()
      h.sh(dir, "git push -qu origin main && git config pull.rebase false")
      local other = vim.fs.normalize(vim.fn.tempname())
      h.sh(vim.fs.dirname(other), "git clone -q " .. bare .. " " .. other)
      h.sh(
        other,
        "echo t > t && git add t"
          .. " && git -c user.name=t -c user.email=t@example.invalid commit -qm theirs"
          .. " && git push -q"
      )
      h.sh(dir, "echo s >> f && git add f")
      open_status(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal pl")
        wait_for(msgs, "git pull")
      end)
      restore()
      assert(ok, err)
      h.settle()
      h.eq("theirs\nc1\n", h.sh(dir, "git log --format=%s"))
      h.eq("M  f\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "px asks first, even with confirm_discard off, and force pushes with lease",
    function()
      require("kiln").setup({ confirm_discard = false })
      local dir, bare = with_remote()
      h.sh(dir, "git push -qu origin main && git commit -q --amend -m c1b")
      local old = vim.trim(h.sh(bare, "git rev-parse main"))
      open_status(dir)
      local orig = vim.fn.confirm
      local answer, asked = 2, {}
      vim.fn.confirm = function(q)
        table.insert(asked, q)
        return answer
      end
      local msgs, restore = capture()
      local m
      local ok, err = pcall(function()
        -- No: nothing is pushed.
        vim.cmd("normal px")
        h.wait(function()
          return #asked == 1
        end, "asked")
        h.settle()
        h.eq(old .. "\n", h.sh(bare, "git rev-parse main"))
        answer = 1
        vim.cmd("normal px")
        m = wait_for(msgs, "git push %-%-force%-with%-lease")
      end)
      vim.fn.confirm = orig
      restore()
      require("kiln").setup({})
      assert(ok, err)
      h.eq({ "Force push main?", "Force push main?" }, asked)
      -- The tip the push replaced, the way back.
      local was = m:match("forced update of main; it was (%x+)")
      assert(was and vim.startswith(old, was), m)
      h.eq("c1b\n", h.sh(bare, "git log -1 --format=%s main"))
    end,
  },
  {
    "px with push.default matching pushes the current branch only",
    function()
      local dir, bare = with_remote()
      -- old is behind what origin has: a bare git push --force-with-lease
      -- with matching would rewind it there.
      h.sh(
        dir,
        "git push -qu origin main && git branch old && git commit -q --allow-empty -m c2"
          .. " && git push -q origin main:old && git fetch -q"
          .. " && git commit -q --amend --allow-empty -m c2b && git config push.default matching"
      )
      open_status(dir)
      local msgs, restore = capture()
      -- px asks first.
      local confirm = vim.fn.confirm
      vim.fn.confirm = function()
        return 1
      end
      local ok, err = pcall(function()
        vim.cmd("normal px")
        wait_for(msgs, "git push")
      end)
      restore()
      vim.fn.confirm = confirm
      assert(ok, err)
      h.eq("c2b\n", h.sh(bare, "git log -1 --format=%s main"))
      h.eq("c2\n", h.sh(bare, "git log -1 --format=%s old"))
    end,
  },
  {
    "pp pushes the current branch where remote.<name>.push maps it",
    function()
      local dir, bare = with_remote()
      h.sh(
        dir,
        "git push -qu origin main && git commit -q --allow-empty -m c2"
          .. " && git config remote.origin.push 'refs/heads/*:refs/for/*'"
      )
      open_status(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal pp")
        wait_for(msgs, "git push")
      end)
      restore()
      assert(ok, err)
      h.eq("c2\n", h.sh(bare, "git log -1 --format=%s refs/for/main"))
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s main"))
    end,
  },
  {
    "pp on the current branch refuses when push.default is nothing",
    function()
      local dir, bare = with_remote()
      h.sh(dir, "git config push.default nothing")
      open_status(dir)
      local msgs, restore = capture()
      local ok, err = pcall(function()
        vim.cmd("normal pp")
        wait_for(msgs, "push.default is nothing")
      end)
      restore()
      assert(ok, err)
      h.eq("", h.sh(bare, "git branch --list"))
    end,
  },
  {
    "a credential failure points at credential setup",
    function()
      local dir = h.repo(
        "echo 1 > f && git add f && git commit -qm c1"
          .. " && git remote add origin https://127.0.0.1:9/nothing.git"
      )
      open_status(dir)
      local msgs, restore = capture()
      vim.cmd("normal pf")
      local m = wait_for(msgs, "failed")
      restore()
      -- Connection refused is not an auth failure: no hint.
      assert(not m:find("credential helper"), m)
    end,
  },
  {
    "pP and pX push the current branch on another branch line",
    function()
      local dir, bare = with_remote()
      h.sh(
        dir,
        "git push -qu origin main && git switch -q -c feat && git push -qu origin feat"
          .. " && git commit -q --allow-empty -m f1 && git switch -q main"
          .. " && git commit -q --allow-empty -m m1"
      )
      local msgs, restore = capture()
      -- px asks first.
      local confirm = vim.fn.confirm
      vim.fn.confirm = function()
        return 1
      end
      local ok, err = pcall(function()
        in_branch_view(dir, "feat", "pP")
        local m = wait_for(msgs, "git push origin")
        assert(not m:find("failed"), m)
        h.eq("m1\n", h.sh(bare, "git log -1 --format=%s main"))
        h.sh(dir, "git commit -q --amend --allow-empty -m m2")
        vim.cmd("normal pX")
        m = wait_for(msgs, "git push %-%-force%-with%-lease origin")
        assert(not m:find("failed"), m)
      end)
      restore()
      vim.fn.confirm = confirm
      assert(ok, err)
      h.eq("m2\n", h.sh(bare, "git log -1 --format=%s main"))
      h.eq("c1\n", h.sh(bare, "git log -1 --format=%s feat"))
    end,
  },
}
