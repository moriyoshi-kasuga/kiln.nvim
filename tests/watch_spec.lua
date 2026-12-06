local h = require("helpers")

local function open_status(dir)
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = "status", kind = "replace" })
  h.wait(function()
    return h.lines()[1]:find("^Head:") ~= nil
  end)
end

local function has_line(pattern)
  for _, l in ipairs(h.lines(vim.fn.bufnr("^kiln://status/"))) do
    if l:find(pattern) then
      return true
    end
  end
  return false
end

return {
  {
    "refreshes when git changes the index from outside",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init && echo b >> a")
      open_status(dir)
      assert(require("kiln.watch").is_watching(vim.fs.normalize(dir)))
      h.sh(dir, "git add a")
      h.wait(function()
        return has_line("^Staged")
      end, "staged after external git add")
      h.sh(dir, "git commit -qm second")
      h.wait(function()
        return not has_line("^Staged")
      end, "clean after external commit")
    end,
  },
  {
    "refreshes the log when HEAD moves",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm first")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[3] or ""):find(" first$") ~= nil
      end)
      h.sh(dir, "git commit -q --allow-empty -m second")
      h.wait(function()
        return (h.lines()[3] or ""):find(" second$") ~= nil
      end, "new commit shown")
    end,
  },
  {
    "refreshes the log when a tag or a remote branch moves",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm first"
          .. " && git update-ref refs/remotes/origin/main HEAD && git commit -q --allow-empty -m second"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[4] or ""):find("%(origin/main%) first$") ~= nil
      end)
      h.sh(dir, "git tag v1")
      h.wait(function()
        return (h.lines()[3] or ""):find("tag: v1") ~= nil
      end, "tag shown")
      h.sh(dir, "git update-ref refs/remotes/origin/main HEAD")
      h.wait(function()
        return (h.lines()[3] or ""):find("origin/main") ~= nil
      end, "remote branch moved")
    end,
  },
  {
    "refreshes the log when a branch in a directory or of a new remote moves",
    function()
      local dir = h.repo(
        "echo a > a && git add a && git commit -qm first"
          .. " && git branch feature/x && git commit -q --allow-empty -m second"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      ---Whether the line of commit `subject` shows `ref`.
      local function on(subject, ref)
        for _, l in ipairs(h.lines()) do
          if l:find(" " .. subject .. "$") and l:find(ref, 1, true) then
            return true
          end
        end
        return false
      end
      h.wait(function()
        return on("first", "(feature/x)")
      end, "branch in a directory shown")
      h.sh(dir, "git branch -f feature/x HEAD")
      h.wait(function()
        return on("second", "feature/x")
      end, "branch in a directory moved")
      -- A remote added after the view opened: its directory is new.
      h.sh(dir, "git update-ref refs/remotes/up/main HEAD~")
      h.wait(function()
        return on("first", "up/main")
      end, "branch of a new remote shown")
      h.sh(dir, "git update-ref refs/remotes/up/main HEAD")
      h.wait(function()
        return on("second", "up/main")
      end, "branch of a new remote moved")
    end,
  },
  {
    "refreshes the status when a file of the repository is written",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      open_status(dir)
      local status_buf = vim.api.nvim_get_current_buf()
      vim.cmd("split a")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
      vim.cmd("silent write")
      h.wait(function()
        for _, l in ipairs(h.lines(status_buf)) do
          if l == "M a" then
            return true
          end
        end
      end, "status shows the written file")
    end,
  },
  {
    "a closed view does not refresh until it is shown again",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm first")
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "log", kind = "replace" })
      h.wait(function()
        return (h.lines()[3] or ""):find(" first$") ~= nil
      end)
      local view = require("kiln.repo").get(vim.fs.normalize(dir)).views.log
      local buf = view.buf
      vim.cmd("enew")
      local gen = view.generation
      h.sh(dir, "git commit -q --allow-empty -m second")
      vim.wait(600)
      h.eq(gen, view.generation, "refreshed while closed")
      vim.api.nvim_set_current_buf(buf)
      h.wait(function()
        return (h.lines()[3] or ""):find(" second$") ~= nil
      end, "refreshed when shown")
    end,
  },
  {
    "an unloaded view does not refresh and stops the watch",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      open_status(dir)
      local root = vim.fs.normalize(dir)
      local view = require("kiln.repo").get(root).views.status
      vim.cmd("bdelete")
      h.wait(function()
        return not require("kiln.watch").is_watching(root)
      end, "watch stopped")
      local gen = view.generation
      require("kiln.repo").get(root):refresh_views()
      h.eq(gen, view.generation)
    end,
  },
  {
    "a pending refresh of a stopped watch leaves the new watch alone",
    function()
      local dir = h.repo("echo a > a && git add a && git commit -qm init")
      local function fs_events()
        local n = 0
        vim.uv.walk(function(handle)
          if handle:get_type() == "fs_event" and handle:is_active() then
            n = n + 1
          end
        end)
        return n
      end
      local before = fs_events()
      open_status(dir)
      local root = vim.fs.normalize(dir)
      -- Hold back what the debounce timer schedules, as if the view closed
      -- and opened again before it ran.
      local held = {}
      local schedule = vim.schedule
      vim.schedule = function(fn)
        table.insert(held, fn)
      end
      local ok, err = pcall(function()
        h.sh(dir, "git branch feature/x")
        h.wait(function()
          return #held > 0
        end, "debounced refresh")
      end)
      vim.schedule = schedule
      assert(ok, err)
      vim.cmd("bwipeout!")
      h.wait(function()
        return not require("kiln.watch").is_watching(root)
      end, "watch stopped")
      open_status(dir)
      local watching = fs_events() - before
      for _, fn in ipairs(held) do
        fn()
      end
      h.eq(watching, fs_events() - before)
    end,
  },
  {
    "stops watching when the views are gone",
    function()
      local dir = h.repo("echo a > a")
      open_status(dir)
      local root = vim.fs.normalize(dir)
      vim.cmd("bwipeout!")
      h.wait(function()
        return not require("kiln.watch").is_watching(root)
      end)
    end,
  },
}
