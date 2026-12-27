-- <S-CR>: from a line of a view to the same line of the file as it is now.
local h = require("helpers")

local function press(pat, keys)
  local l = vim.fn.match(h.lines(), pat) + 1
  assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
  vim.api.nvim_win_set_cursor(0, { l, 0 })
  vim.cmd(('execute "normal %s"'):format(keys))
  h.settle()
end

---Open the view `cmd` names in the only window, and press <S-CR> on the line
---matching the last of `pats`, after expanding the lines matching the others.
---Returns the path of the file it opened and the text of the cursor line.
local function now(dir, cmd, pats)
  vim.cmd("silent! only | enew")
  vim.cmd("Kiln " .. cmd .. " kind=replace")
  h.settle()
  for i, pat in ipairs(pats) do
    press(pat, i < #pats and ">" or "\\<S-CR>")
  end
  local name = vim.api.nvim_buf_get_name(0)
  return name:sub(#dir + 2), vim.api.nvim_get_current_line(), vim.fn.line(".")
end

local NUMBERS = "seq -f 'line %g' 1 20 > f && git add f && git commit -qm c1"

return {
  {
    "<S-CR> goes from a line of a commit to where it is now",
    function()
      local dir = h.repo(
        NUMBERS
          .. " && perl -pi -e 's/^line 10$/ten/; s/^line 18$/eighteen/' f && git commit -qam c2"
          -- Later commits and a change not committed move, change and remove
          -- lines.
          .. " && perl -pi -e 's/^/new\\n/ if $. == 1; s/^eighteen$/18 again/' f && git commit -qam c3"
          .. " && perl -ni -e 'print qq(x\\ny\\n) if $. == 1; print unless /^line 9$/' f"
      )
      vim.cmd.cd(dir)
      local c2 = { " c2$", "^  M f$" }
      local function at(pat)
        return { now(dir, "log", vim.list_extend(vim.deepcopy(c2), { pat })) }
      end
      h.eq({ "f", "ten", 12 }, at("^    +ten$"))
      h.eq({ "f", "line 8", 11 }, at("^     line 8$"))
      -- Changed since: what replaced it. Removed: what follows it.
      h.eq({ "f", "18 again", 20 }, at("^    +eighteen$"))
      h.eq({ "f", "ten", 12 }, at("^     line 9$"))
      -- A line the commit removed: where it was.
      h.eq({ "f", "ten", 12 }, at("^    -line 10$"))
      -- The root commit.
      h.eq({ "f", "line 5", 8 }, { now(dir, "log", { " c1$", "^  A f$", "^    +line 5$" }) })
      -- The file itself, and the file of a range that does not end at HEAD.
      h.eq("f", (now(dir, "log", { " c2$", "^  M f$" })))
      h.eq({ "f", "ten", 12 }, { now(dir, "diff HEAD~2..HEAD~1", { "^M f ", "^  +ten$" }) })
      h.eq({ "f", "ten", 12 }, { now(dir, "diff HEAD~2..HEAD", { "^M f ", "^  +ten$" }) })
    end,
  },
  {
    "<S-CR> follows a file renamed since, and says when it is gone",
    function()
      local dir = h.repo(
        NUMBERS
          .. " && cp f gone && perl -pi -e 's/^/other /' gone && git add gone && git commit -qm c2"
          .. " && mkdir d && git mv f 'd/new name' && git rm -q gone && git commit -qm c3"
          .. " && perl -pi -e 's/^/x\\n/ if $. == 1' 'd/new name' && git commit -qam c4"
          .. " && git rm -q 'd/new name' --cached && git commit -qm c5"
          .. " && git add . && git commit -qm c6"
      )
      vim.cmd.cd(dir)
      h.eq(
        { "d/new name", "line 5", 6 },
        { now(dir, "log", { " c1$", "^  A f$", "^    +line 5$" }) }
      )
      -- Deleted in the commit, and there again.
      h.eq(
        { "d/new name", "line 5", 6 },
        { now(dir, "log", { " c5$", "^  D d/new name$", "^    -line 5$" }) }
      )
      local msgs, restore = h.capture_notify()
      now(dir, "log", { " c2$", "^  A gone$" })
      now(dir, "log", { " c2$" })
      restore()
      h.eq({ "kiln: gone is not in the worktree", "kiln: no file under the cursor" }, msgs)
      h.eq("kilnlog", vim.bo.filetype)
    end,
  },
  {
    "<S-CR> goes to the line of a file with CRLF line endings",
    function()
      local dir = h.repo(
        "printf 'a\\r\\nb\\r\\nc\\r\\n' > f && git add f && git commit -qm c1"
          .. " && printf 'x\\r\\na\\r\\nb\\r\\nc\\r\\n' > f && git commit -qam c2"
      )
      vim.cmd.cd(dir)
      h.eq({ "f", "b", 3 }, { now(dir, "log", { " c1$", "^  A f$", "^    +b" }) })
    end,
  },
  {
    "<S-CR> in the status opens the worktree, from the staged lines too",
    function()
      local dir = h.repo(
        NUMBERS
          .. " && perl -pi -e 's/^line 10$/ten/' f && git add f"
          .. " && perl -pi -e 's/^/x\\n/ if $. == 1' f && echo u > untracked"
      )
      vim.cmd.cd(dir)
      h.eq("untracked", (now(dir, "status", { "^? untracked$" })))
      vim.cmd("silent! only | enew")
      vim.cmd("Kiln status kind=replace")
      h.settle()
      vim.cmd("normal gsi")
      h.settle()
      press("^  +ten$", "\\<S-CR>")
      h.eq({ "ten", 11 }, { vim.api.nvim_get_current_line(), vim.fn.line(".") })
    end,
  },
  {
    "<S-CR> in a blame opens the file on the right, at the line beside it",
    function()
      local dir =
        h.repo(NUMBERS .. " && perl -pi -e 's/^/x\\n/ if $. == 1' f && git commit -qam c2")
      vim.cmd.cd(dir)
      vim.cmd("silent! only | edit f")
      vim.cmd("Kiln blame HEAD~")
      h.settle()
      h.eq("kilnblame", vim.bo.filetype)
      local wins = #vim.api.nvim_tabpage_list_wins(0)
      vim.api.nvim_win_set_cursor(0, { 7, 0 })
      vim.cmd([[execute "normal \<S-CR>"]])
      h.settle()
      h.eq(dir .. "/f", vim.api.nvim_buf_get_name(0))
      h.eq({ "line 7", 8 }, { vim.api.nvim_get_current_line(), vim.fn.line(".") })
      h.eq(wins, #vim.api.nvim_tabpage_list_wins(0))
      vim.cmd("silent! only")
    end,
  },
}
