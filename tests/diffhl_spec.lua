local diffhl = require("kiln.diffhl")
local parse = require("kiln.parse")
local h = require("helpers")

local function hunk(header, lines)
  local hk = parse.hunk_header(header)
  hk.lines = lines
  return hk
end

local function groups(marks)
  local out = {}
  for _, m in ipairs(marks) do
    out[m[3]] = true
  end
  return out
end

return {
  {
    "word diff finds the changed words",
    function()
      local a, b = diffhl.word_diff("local x = compute(a)", "local x = compute(b)")
      h.eq({ { 18, 19 } }, a)
      h.eq({ { 18, 19 } }, b)
      -- Completely different lines get no emphasis.
      h.eq(nil, (diffhl.word_diff("foo", "bar")))
    end,
  },
  {
    "hunks get syntax and word highlights",
    function()
      local hk = hunk("@@ -1,2 +1,2 @@", { " local x = 1", "-return x", "+return x + 1" })
      local hl = diffhl.hunk("a.lua", hk)
      assert(groups(hl[1].marks)["@keyword.lua"], vim.inspect(hl[1]))
      h.eq(nil, hl[1].line_hl)
      h.eq("KilnDiffDeleteLine", hl[2].line_hl)
      h.eq("KilnDiffAddLine", hl[3].line_hl)
      assert(groups(hl[3].marks)["@keyword.return.lua"], vim.inspect(hl[3]))
      assert(groups(hl[3].marks)["KilnDiffAddWord"], vim.inspect(hl[3]))
    end,
  },
  {
    "files without a parser keep plain diff colors",
    function()
      local hk = hunk("@@ -1 +1 @@", { "-hello world", "+hello there" })
      local hl = diffhl.hunk("notes.unknownext", hk)
      h.eq(nil, hl[2].line_hl)
      h.eq({ { 6, 11, "KilnDiffDeleteWord", 150 } }, hl[1].marks)
      local chunks = diffhl.line("notes.unknownext", hk, 2, "  ")
      h.eq({ { "  " }, { "+hello there", "KilnDiffAdd" } }, chunks)
    end,
  },
  {
    "options turn highlighting off",
    function()
      require("kiln").setup({ diff = { syntax = false, word_diff = false } })
      local hk = hunk("@@ -1 +1 @@", { "-return 1", "+return 2" })
      local hl = diffhl.hunk("a.lua", hk)
      h.eq({}, hl[1].marks)
      h.eq(nil, hl[2].line_hl)
      require("kiln").setup({})
    end,
  },
  {
    "hunks longer than max_highlight_lines are drawn plain",
    function()
      require("kiln").setup({ diff = { max_highlight_lines = 2 } })
      local long = hunk("@@ -1,2 +1,2 @@", { "-hello world", "-b", "+hello there", "+b2" })
      local hl = diffhl.hunk("notes.unknownext", long)
      h.eq({}, hl[1].marks)
      local short = hunk("@@ -1 +1 @@", { "-hello world", "+hello there" })
      h.eq(1, #diffhl.hunk("notes.unknownext", short)[1].marks)
      require("kiln").setup({})
    end,
  },
  {
    "the status view applies the highlights",
    function()
      local dir = h.repo(
        "echo 'return 1' > a.lua && git add a.lua && git commit -qm i && echo 'return 2' > a.lua"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return vim.fn.index(h.lines(), "M a.lua") >= 0
      end, "file listed")
      vim.api.nvim_win_set_cursor(0, { vim.fn.index(h.lines(), "M a.lua") + 1, 0 })
      vim.cmd("normal >")
      local lnum
      h.wait(function()
        lnum = vim.fn.index(h.lines(), "  +return 2") + 1
        return lnum > 0
      end, "diff shown")
      local ns = vim.api.nvim_get_namespaces()["kiln.view"]
      local found = {}
      for _, m in
        ipairs(
          vim.api.nvim_buf_get_extmarks(
            0,
            ns,
            { lnum - 1, 0 },
            { lnum - 1, -1 },
            { details = true }
          )
        )
      do
        found[m[4].hl_group or m[4].line_hl_group] = true
      end
      assert(
        found["KilnDiffAddLine"] and found["@keyword.return.lua"] and found["KilnDiffAddWord"],
        vim.inspect(found)
      )
    end,
  },
}
