local h = require("helpers")

local function commit_buf()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):find("^kiln://edit/.*COMMIT_EDITMSG$") then
      return b
    end
  end
end

---Wait until git has exited from the commit of the repository at `dir`.
local function over(dir)
  local repo = require("kiln.repo").get(dir)
  h.wait(function()
    return require("kiln.gitcmd").active(repo) == nil
  end, "git commit over")
end

---Reword HEAD of `dir` from a status view, writing `subject` in the message
---opened with `kind`, while no buffer is listed: the status view is the
---only one. Returns the buffer of the status view.
local function reword_from_status(dir, kind, subject)
  vim.cmd.cd(dir)
  vim.bo.buflisted = false
  require("kiln").open({ view = "status", kind = "replace" })
  local status = vim.api.nvim_get_current_buf()
  require("kiln.commit").open(
    require("kiln.repo").get(dir),
    { amend = true, only = true, kind = kind }
  )
  h.wait(commit_buf, "commit buffer")
  local buf = commit_buf()
  vim.api.nvim_set_current_win(vim.fn.win_findbuf(buf)[1])
  vim.api.nvim_buf_set_lines(buf, 0, 1, false, { subject })
  vim.cmd("write")
  over(dir)
  h.wait(function()
    return commit_buf() == nil
  end, "buffer closed")
  h.eq(subject .. "\n", h.sh(dir, "git log -1 --format=%s"))
  return status
end

return {
  {
    "writing the message closes its window, leaving no empty buffer",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a")
      local status = reword_from_status(dir, "split", "reworded")
      h.eq({ status }, vim.tbl_map(vim.api.nvim_win_get_buf, vim.api.nvim_list_wins()))
    end,
  },
  {
    "writing a message opened with replace brings back the view it replaced",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a")
      local status = reword_from_status(dir, "replace", "reworded")
      h.eq({ status }, vim.tbl_map(vim.api.nvim_win_get_buf, vim.api.nvim_list_wins()))
    end,
  },
  {
    "an amend closed without writing says it was aborted",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm a")
      vim.cmd.cd(dir)
      local head = h.sh(dir, "git rev-parse HEAD")
      local msgs, restore = h.capture_notify()
      require("kiln.commit").open(require("kiln.repo").get(dir), { amend = true, kind = "replace" })
      h.wait(commit_buf, "commit buffer")
      vim.api.nvim_buf_delete(commit_buf(), { force = true })
      over(dir)
      restore()
      h.eq(head, h.sh(dir, "git rev-parse HEAD"))
      assert(
        vim.list_contains(
          msgs,
          "kiln: git commit --amend aborted: the buffer was closed without writing"
        ),
        vim.inspect(msgs)
      )
    end,
  },
  {
    "the message opens in a float over a float view instead of under it",
    function()
      local dir = h.repo("echo a > a && git add a")
      vim.cmd.cd(dir)
      for _, kind in ipairs({ "split", "previous" }) do
        require("kiln").open({ view = "status", kind = "float" })
        require("kiln").open({ view = "commit", kind = kind })
        h.wait(commit_buf, "commit buffer")
        local win = vim.fn.win_findbuf(commit_buf())[1]
        assert(require("kiln.ui").is_float(win), kind .. ": not a float")
        vim.api.nvim_buf_delete(commit_buf(), { force = true })
        over(dir)
      end
    end,
  },
  {
    "commits the message written in the buffer",
    function()
      local dir = h.repo("echo a > a && git add a")
      vim.cmd.cd(dir)
      require("kiln").open({ view = "commit", kind = "replace" })
      h.wait(commit_buf, "commit buffer")
      local buf = commit_buf()
      h.eq("gitcommit", vim.bo[buf].filetype)
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "first commit" })
      vim.api.nvim_set_current_buf(buf)
      vim.cmd("write")
      h.settle()
      h.eq("first commit\n", h.sh(dir, "git log --format=%s"), "commit created")
      h.wait(function()
        return commit_buf() == nil
      end, "buffer closed")
    end,
  },
  {
    "closing the buffer aborts the commit, and the message is gone",
    function()
      local dir =
        h.repo("echo a > a && git add a && git commit -qm init && echo b > a && git add a")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(commit_buf, "commit buffer")
      vim.api.nvim_buf_set_lines(commit_buf(), 0, 1, false, { "never" })
      -- An edited message takes a !, as any buffer does.
      local ok, err = pcall(vim.cmd, "quit")
      assert(not ok and err:find("E37"), err)
      h.eq(true, commit_buf() ~= nil)
      vim.cmd("quit!")
      over(dir)
      h.eq("init\n", h.sh(dir, "git log --format=%s"))
      h.eq("M  a\n", h.sh(dir, "git status --short"))
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(commit_buf, "commit buffer")
      h.eq({ "" }, vim.api.nvim_buf_get_lines(commit_buf(), 0, 1, false))
      vim.api.nvim_buf_delete(commit_buf(), { force = true })
      over(dir)
    end,
  },
  {
    "an unedited commit buffer closes with :q",
    function()
      local dir =
        h.repo("echo a > a && git add a && git commit -qm init && echo b > a && git add a")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(commit_buf, "commit buffer")
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        vim.cmd("quit")
        over(dir)
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq({ "kiln: git commit aborted: the buffer was closed without writing" }, msgs)
      h.eq(nil, commit_buf())
      h.eq("init\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "a failing commit-msg hook closes the buffer and says why",
    function()
      local dir = h.repo(
        "echo a > a && git add a && printf '#!/bin/sh\\necho rejected >&2\\nexit 1\\n' > .git/hooks/commit-msg"
          .. " && chmod +x .git/hooks/commit-msg"
      )
      vim.cmd.cd(dir)
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        require("kiln").open({ view = "commit", kind = "replace" })
        h.wait(commit_buf, "commit buffer")
        local buf = commit_buf()
        vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "msg" })
        vim.api.nvim_set_current_buf(buf)
        vim.cmd("write")
        h.wait(function()
          return table.concat(msgs, "\n"):find("rejected") ~= nil
        end, "failure notification")
        h.eq(false, vim.api.nvim_buf_is_valid(buf))
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq("", h.sh(dir, "git rev-list --all"))
      h.eq("A  a\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "a commit written right before Neovim quits finishes first",
    function()
      local dir = h.repo("echo a > a && git add a")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(commit_buf, "commit buffer")
      local buf = commit_buf()
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "before quitting" })
      vim.api.nvim_set_current_buf(buf)
      vim.cmd("write")
      vim.cmd("doautocmd VimLeavePre")
      h.eq("before quitting\n", h.sh(dir, "git log --format=%s"))
    end,
  },
  {
    "cc with nothing staged leaves it to git, which opens no buffer",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init && echo b > a")
      vim.cmd.cd(dir)
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        require("kiln").open({ view = "commit", kind = "replace" })
        h.wait(function()
          return table.concat(msgs, "\n"):find("no changes added to commit", 1, true) ~= nil
        end, "refusal")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(nil, commit_buf())
      h.eq(" M a\n", h.sh(dir, "git status --porcelain"))
    end,
  },
  {
    "cc while a commit buffer is open is refused",
    function()
      local dir = h.repo("echo a > a && git add a")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "commit", kind = "split" })
      h.wait(commit_buf, "commit buffer")
      local buf = commit_buf()
      local msgs, restore = h.capture_notify()
      local ok, err = pcall(function()
        require("kiln").open({ view = "commit", kind = "split" })
        h.wait(function()
          return table.concat(msgs, "\n"):find("waits for a buffer") ~= nil
        end, "refusal")
      end)
      restore()
      assert(ok, tostring(err) .. "\n" .. table.concat(msgs, "\n"))
      h.eq(buf, commit_buf())
      vim.api.nvim_set_current_buf(buf)
      vim.cmd("quit")
      over(dir)
    end,
  },
  {
    "the message buffer of a reword has the keys of the commit buffer",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git commit -q --allow-empty -m c2")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      local l
      h.wait(function()
        l = vim.fn.match(h.lines(), " c1$") + 1
        return l > 0
      end, "log")
      vim.api.nvim_win_set_cursor(0, { l, 0 })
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
      -- The message buffer is the user's to map; kiln maps nothing there.
      vim.api.nvim_buf_call(buf, function()
        h.eq({}, vim.fn.maparg("g?", "n", false, true))
      end)
      vim.api.nvim_set_current_buf(buf)
      vim.cmd("write")
      h.settle()
      h.eq("done\n", h.sh(dir, "test -d .git/rebase-merge || echo done"), "rebase finished")
    end,
  },
  {
    "commits a merge whose result is HEAD, with nothing staged",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm base && git checkout -qb side"
          .. " && echo s > f && git commit -qam side && git checkout -q main"
          .. " && echo m > f && git commit -qam main && (git merge -q side || true)"
          .. " && git checkout --ours f && git add f"
      )
      vim.cmd.cd(dir)
      require("kiln").open({ view = "commit", kind = "replace" })
      h.wait(commit_buf, "commit buffer")
      vim.api.nvim_set_current_buf(commit_buf())
      vim.cmd("write")
      h.settle()
      assert(
        h.sh(dir, "git rev-list --parents -1 HEAD"):match("^%x+ %x+ %x+\n$") ~= nil,
        "merge committed"
      )
    end,
  },
}
