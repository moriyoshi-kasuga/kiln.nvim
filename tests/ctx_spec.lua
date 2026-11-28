-- The public fields of the ctx given to custom mappings.
local h = require("helpers")

local HISTORY = "for i in 1 2 3; do echo $i > f$i; git add f$i; git commit -qm c$i; done"

---Open `view` in `dir` with `gx` mapped to a function that keeps its ctx.
---@return fun(): kiln.Ctx got the ctx of the last `gx`
local function open_with_probe(dir, view)
  local got
  require("kiln").setup({
    mappings = {
      [view] = {
        gx = function(ctx)
          got = ctx
        end,
      },
    },
  })
  vim.cmd.cd(dir)
  vim.cmd("enew")
  require("kiln").open({ view = view, kind = "replace" })
  return function()
    return got
  end
end

---Put the cursor on the first line matching `pat` (a vim regex), once there is one.
local function at(pat)
  local l
  h.wait(function()
    l = vim.fn.match(h.lines(), pat) + 1
    return l > 0
  end, pat)
  vim.api.nvim_win_set_cursor(0, { l, 0 })
  return l
end

---@param list table[]
---@param field string
local function pluck(list, field)
  return vim.tbl_map(function(x)
    return x[field]
  end, list)
end

return {
  {
    "ctx lists the selected commits oldest first, with the root of the repository",
    function()
      local dir = h.repo(HISTORY)
      local got = open_with_probe(dir, "log")
      at(" c3$")
      vim.cmd("normal Vjgx")
      require("kiln.config").setup({})
      local ctx = got()
      h.eq({ "c2", "c3" }, pluck(ctx.commits, "subject"))
      h.eq(40, #ctx.commits[1].hash)
      h.eq(vim.uv.fs_realpath(dir), ctx.root)
      h.eq("v", ctx.mode)
      h.eq("log", ctx.view.name)
      -- The view of ctx is its documented part only.
      h.eq({ "name", "refresh" }, vim.fn.sort(vim.tbl_keys(ctx.view)))
      ctx.view:refresh()
      ctx.view.refresh()
      h.eq({}, ctx.files)
      h.eq({}, ctx.branches)
    end,
  },
  {
    "ctx lists the files of the status with the section they are in",
    function()
      local dir =
        h.repo(HISTORY .. " && echo x >> f1 && echo y >> f2 && git add f2 && echo n > new")
      local got = open_with_probe(dir, "status")
      local first = at("^Untracked")
      local last = at("^M f2$")
      vim.cmd(("normal %dGV%dGgx"):format(first, last))
      require("kiln.config").setup({})
      local files = got().files
      h.eq({ "new", "f1", "f2" }, pluck(files, "path"))
      h.eq({ "untracked", "unstaged", "staged" }, pluck(files, "source"))
      h.eq({ "?", "M", "M" }, pluck(files, "status"))
    end,
  },
  {
    "ctx lists a file of a commit with the hash of the commit",
    function()
      local dir = h.repo(HISTORY)
      local got = open_with_probe(dir, "log")
      at(" c2$")
      vim.cmd("normal >")
      at("^  A f2$")
      vim.cmd("normal gx")
      require("kiln.config").setup({})
      local ctx = got()
      h.eq(1, #ctx.files)
      h.eq("f2", ctx.files[1].path)
      h.eq("commit", ctx.files[1].source)
      h.eq(vim.trim(h.sh(dir, "git rev-parse HEAD~")), ctx.files[1].commit)
      h.eq({ "c2" }, pluck(ctx.commits, "subject"))
    end,
  },
  {
    "ctx lists the selected branches",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1 && git branch other && git tag other")
      local got = open_with_probe(dir, "branch")
      local l = at("^Local (2)$")
      vim.cmd(("normal %dGV%dGgx"):format(l + 1, l + 2))
      require("kiln.config").setup({})
      local branches = got().branches
      h.eq({ "main", "other" }, pluck(branches, "name"))
      h.eq({ "refs/heads/main", "refs/heads/other" }, pluck(branches, "ref"))
      h.eq({ true, false }, pluck(branches, "current"))
    end,
  },
}
