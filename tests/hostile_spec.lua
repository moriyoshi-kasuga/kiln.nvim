-- Configuration that changes the shape of git's output must not change what
-- kiln shows or does (docs/requirements.md, "Stable parsing, respected
-- behavior"). Each view is drawn with such a configuration and compared with
-- the snapshot drawn without it.
local h = require("helpers")
local views = require("views")

-- Settings that only change how output looks. Settings that change what git
-- does (diff.algorithm, status.renames and so on) are respected instead and
-- do not belong here.
local HOSTILE = {
  ["color.ui"] = "always",
  ["color.diff"] = "always",
  ["color.status"] = "always",
  ["color.branch"] = "always",
  ["color.decorate"] = "always",
  ["column.ui"] = "always",
  ["core.quotepath"] = "true",
  ["diff.noprefix"] = "true",
  ["diff.mnemonicPrefix"] = "true",
  ["diff.srcPrefix"] = "src/",
  ["diff.dstPrefix"] = "dst/",
  ["diff.submodule"] = "log",
  ["diff.relative"] = "true",
  ["diff.context"] = "10",
  ["diff.interHunkContext"] = "10",
  ["diff.external"] = "false",
  ["diff.colorMoved"] = "zebra",
  ["diff.suppressBlankEmpty"] = "true",
  ["diff.statGraphWidth"] = "10",
  ["format.pretty"] = "oneline",
  ["log.abbrevCommit"] = "true",
  ["log.date"] = "relative",
  ["log.follow"] = "true",
  ["log.decorate"] = "full",
  ["log.showRoot"] = "false",
  ["log.showSignature"] = "true",
  ["status.short"] = "true",
  ["status.branch"] = "true",
  ["status.showStash"] = "true",
  ["stash.showPatch"] = "true",
  ["stash.showStat"] = "false",
  ["branch.sort"] = "refname",
}

---@param dir string
local function make_hostile(dir)
  for key, value in vim.spairs(HOSTILE) do
    h.sh(dir, ("git config %s %s"):format(key, h.quote(value)))
  end
end

local cases = {}
for _, s in ipairs(views.scenarios) do
  table.insert(cases, {
    s.name .. " view looks the same",
    function()
      local dir = h.fixture()
      make_hostile(dir)
      s.run(dir)
      h.snapshot(s.name, h.dump(), { compare_only = true })
    end,
  })
end

table.insert(cases, {
  "lines are staged, unstaged and discarded as without the configuration",
  function()
    local dir = h.fixture()
    make_hostile(dir)
    vim.cmd.cd(dir)
    vim.cmd("enew")
    require("kiln").open({ view = "status", kind = "replace" })
    h.wait(function()
      return vim.tbl_contains(h.lines(), "M lines.txt")
    end)
    ---Put the cursor on `text`, the first one after the line `after` if given.
    local function at(text, after)
      local lines = h.lines()
      local start = after and vim.fn.index(lines, after) or 0
      local i = vim.fn.index(lines, text, start)
      assert(start >= 0 and i >= 0, text)
      vim.api.nvim_win_set_cursor(0, { i + 1, 0 })
    end
    local function cached()
      return h.sh(dir, "git diff --cached --no-color --no-ext-diff -U0 -- lines.txt")
    end
    at("M lines.txt")
    vim.cmd("normal >")
    h.wait(function()
      return vim.tbl_contains(h.lines(), "  +ten")
    end)
    at("  +ten")
    vim.cmd("normal Vs")
    h.settle()
    assert(cached():find("\n%+ten\n") ~= nil, "line staged")
    assert(not cached():find("three"), "only the selected line is staged")

    at("M lines.txt", "Staged (3)")
    vim.cmd("normal u")
    h.settle()
    h.eq("", cached(), "file unstaged")

    at("M lines.txt")
    vim.cmd("normal >")
    h.wait(function()
      return vim.tbl_contains(h.lines(), "  +three")
    end)
    at("  -3")
    h.confirming(1, function()
      vim.cmd("normal Vjx")
    end)
    h.settle()
    h.eq("3", vim.fn.readfile(dir .. "/lines.txt")[3], "line discarded")
    h.eq("ten", vim.fn.readfile(dir .. "/lines.txt")[10])
  end,
})

table.insert(cases, {
  "blank context lines, hunks and submodule commits are read as without the configuration",
  function()
    -- diff.suppressBlankEmpty drops the space of blank context lines,
    -- diff.interHunkContext joins hunks and diff.submodule=log replaces the
    -- "Subproject commit" lines.
    local dir = h.repo(
      "printf 'a\\n\\nb\\n' > f && seq 1 20 > g && git add f g && git commit -qm c"
        .. " && printf 'a\\n\\nB\\n' > f && perl -pi -e 's/^2$/two/; s/^12$/twelve/' g"
        .. " && git update-index --add --cacheinfo 160000,"
        .. string.rep("1", 40)
        .. ",sub"
    )
    make_hostile(dir)
    vim.cmd.cd(dir)
    vim.cmd("enew")
    require("kiln").open({ view = "status", kind = "replace" })
    h.wait(function()
      return vim.tbl_contains(h.lines(), "M f")
    end)
    local function at(text)
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), text) + 1, 0 })
    end
    at("M f")
    vim.cmd("normal >")
    h.wait(function()
      return vim.tbl_contains(h.lines(), "  +B")
    end, "diff")
    local first = vim.fn.index(h.lines(), "M f") + 2
    h.eq({ "  @@ -1,3 +1,3 @@", "   a", "   ", "  -b", "  +B" }, {
      unpack(h.lines(), first, first + 4),
    })
    at("  -b")
    vim.cmd("normal Vjs")
    h.settle()
    h.eq("a\n\nB\n", h.sh(dir, "git cat-file blob :f"), "lines staged")
    h.settle()

    at("M g")
    vim.cmd("normal >")
    h.wait(function()
      return vim.tbl_contains(h.lines(), "  +twelve")
    end, "diff of g")
    local headers = vim.tbl_filter(function(l)
      return vim.startswith(l, "  @@ ")
    end, h.lines())
    h.eq({ "  @@ -1,5 +1,5 @@", "  @@ -9,7 +9,7 @@" }, headers)

    at("A sub")
    vim.cmd("normal >")
    h.wait(function()
      return vim.tbl_contains(h.lines(), "  Submodule commit 000000000000.." .. string.rep("1", 12))
    end, "submodule commit")
  end,
})

return cases
