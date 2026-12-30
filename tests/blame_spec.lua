local h = require("helpers")

-- Commits with fixed dates, so that hashes and relative dates do not change:
-- f gets lines 1-5, then line 3 changes, then f is renamed to g and line 5
-- changes.
local HISTORY = [[
c() { d="$1"; shift; GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d git commit -q "$@"; }
printf '1\n2\n3\n4\n5\n' > f && git add f && c 2024-01-01T12:00:00Z -m 'Add f'
printf '1\n2\nthree\n4\n5\n' > f && c 2024-01-02T12:00:00Z -am 'Spell out three'
git mv f g && printf '1\n2\nthree\n4\nfive\n' > g && c 2024-01-03T12:00:00Z -am 'Rename f to g'
]]

---One window in `dir`, as a case starts.
local function fresh(dir)
  vim.cmd.cd(dir)
  vim.cmd("silent! only")
  -- A blame of the case before closes once its window is gone; the window
  -- left may be the one the blame was in.
  h.settle()
  vim.wo.scrollbind = false
end

---Open the blame of `path` in `dir`, from the file itself.
---@return integer file_win, integer blame_win
local function blame(dir, path, args)
  fresh(dir)
  if vim.fn.expand("%") ~= path then
    vim.cmd.edit(path)
  end
  local file_win = vim.api.nvim_get_current_win()
  vim.cmd("Kiln blame" .. (args and (" " .. args) or ""))
  local blame_win
  h.wait(function()
    blame_win = vim.api.nvim_get_current_win()
    return blame_win ~= file_win
      and vim.bo.filetype == "kilnblame"
      and not vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]:find("^Loading")
  end, "the blame")
  h.settle()
  return file_win, blame_win
end

local function buf_of(win)
  return vim.api.nvim_win_get_buf(win)
end

local function short(dir, rev)
  return vim.trim(h.sh(dir, "git rev-parse --short " .. rev))
end

return {
  {
    "parses the porcelain format, with details given once per commit",
    function()
      local a = ("a"):rep(40)
      local b = ("b"):rep(40)
      local zero = ("0"):rep(40)
      local out = table.concat({
        a .. " 1 1 1",
        "author t",
        "summary one",
        "boundary",
        "filename old",
        "\tx",
        b .. " 2 2 1",
        "summary two",
        "previous " .. a .. ' "s p\\303\\251c"',
        "filename new",
        "\ty",
        a .. " 3 3 1",
        "\tz",
        zero .. " 4 4 1",
        "author External file (--contents)",
        "previous " .. b .. " new",
        "filename new",
        "\tw",
        "",
      }, "\n")
      h.eq({
        { hash = a, orig = 1, path = "old", boundary = true },
        { hash = b, orig = 2, path = "new", previous = { hash = a, path = "s péc" } },
        { hash = a, orig = 3, path = "old", boundary = true },
        { hash = zero, orig = 4, path = "new", previous = { hash = b, path = "new" } },
      }, require("kiln.parse").blame(out))
    end,
  },
  {
    "opens beside the file, with the commit, its date and author on every line",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      local wins = vim.api.nvim_tabpage_list_wins(0)
      h.eq({ blame_win, file_win }, wins, "the blame is to the left of the file")
      h.snapshot("blame", h.dump())
      assert(vim.wo[blame_win].scrollbind and vim.wo[file_win].scrollbind)
      h.eq(vim.api.nvim_buf_line_count(buf_of(file_win)), #h.lines())
    end,
  },
  {
    "each commit has a color of its own, made as fugitive makes it",
    function()
      local ui = require("kiln.ui")
      -- fugitive: 1f3a9c -> 1e 3c 96 -> *3/4+32 -> 36 4d 90; cube 16+0*36+1*6+3.
      h.eq({ 0x364d90, 25 }, { ui.hash_colors("1f3a9c") })
      -- The cube's black and white are moved off the background.
      h.eq(235, select(2, ui.hash_colors("000000")))
      h.eq(255, select(2, ui.hash_colors("fafafa")))
      local group = ui.hash_group(("1f3a9c"):rep(7))
      h.eq("KilnBlameHash1f3a9c", group)
      vim.cmd("highlight clear")
      ui.setup_highlights()
      h.eq(0x364d90, vim.api.nvim_get_hl(0, { name = group }).fg, "kept after a colorscheme")
    end,
  },
  {
    "the cursor follows the line in both windows",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_win_set_cursor(blame_win, { 4, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", {})
      h.eq(4, vim.api.nvim_win_get_cursor(file_win)[1])
      vim.api.nvim_set_current_win(file_win)
      vim.api.nvim_win_set_cursor(file_win, { 2, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", {})
      h.eq(2, vim.api.nvim_win_get_cursor(blame_win)[1])
    end,
  },
  {
    "the cursor of the blame follows the file in Insert mode too",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_set_current_win(file_win)
      vim.api.nvim_win_set_cursor(file_win, { 3, 0 })
      vim.api.nvim_exec_autocmds("CursorMovedI", {})
      h.eq(3, vim.api.nvim_win_get_cursor(blame_win)[1])
    end,
  },
  {
    "the file stays at the lines it showed, as the blame opens beside it",
    function()
      local dir = h.repo("seq 1 300 > f && git add f && git commit -qm 'Add f'")
      fresh(dir)
      vim.cmd.edit("f")
      local file_win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_cursor(file_win, { 150, 0 })
      vim.cmd("normal! zt")
      vim.cmd("Kiln blame")
      -- The cursor moves into the blame before git has blamed the file, and
      -- a winbar comes above the file.
      vim.api.nvim_exec_autocmds("CursorMoved", {})
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame")
      h.settle()
      local blame_win = vim.api.nvim_get_current_win()
      for _, win in ipairs({ file_win, blame_win }) do
        local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
        h.eq({ 150, 150 }, { view.lnum, view.topline })
      end
    end,
  },
  {
    "the winbars say what is blamed and the subject of the commit of the cursor line",
    function()
      local dir = h.repo(HISTORY)
      vim.cmd.cd(dir)
      vim.cmd("silent! only")
      vim.go.winbar = "global"
      local file_win, blame_win = blame(dir, "g")
      local function bar(win)
        return vim.api.nvim_get_option_value("winbar", { win = win, scope = "local" })
      end
      h.eq("%<worktree g", bar(blame_win))
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", {})
      local hash = short(dir, "HEAD~1")
      assert(bar(file_win):find(hash .. "%* Spell out three", 1, true), bar(file_win))
      -- The diff on the right does not scroll with the blame, and the file
      -- window takes the global winbar again.
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      h.wait(function()
        return vim.bo[buf_of(file_win)].filetype == "kilndiff"
      end, "the diff view")
      h.settle()
      h.eq("", bar(file_win))
      vim.api.nvim_set_current_win(blame_win)
      vim.cmd("normal gq")
      h.eq("", bar(file_win))
      vim.go.winbar = ""
    end,
  },
  {
    "]c and [c move between the lines of one commit in a row",
    function()
      local dir = h.repo(HISTORY)
      local _, blame_win = blame(dir, "g")
      -- Lines 1-2 Add f, 3 Spell out three, 4 Add f, 5 the rename.
      vim.api.nvim_set_current_win(blame_win)
      vim.api.nvim_win_set_cursor(blame_win, { 1, 0 })
      local seen = {}
      for _ = 1, 4 do
        vim.cmd("normal ]c")
        table.insert(seen, vim.api.nvim_win_get_cursor(blame_win)[1])
      end
      h.eq({ 3, 4, 5, 5 }, seen, "the last stays")
      vim.cmd("normal [c")
      h.eq(4, vim.api.nvim_win_get_cursor(blame_win)[1])
      vim.api.nvim_win_set_cursor(blame_win, { 2, 0 })
      vim.cmd("normal [c")
      h.eq(1, vim.api.nvim_win_get_cursor(blame_win)[1], "the start of its own run")
    end,
  },
  {
    "lines not written yet are not committed",
    function()
      local dir = h.repo(HISTORY)
      fresh(dir)
      vim.cmd.edit("g")
      vim.api.nvim_buf_set_lines(0, 1, 1, false, { "new" })
      local file_win, blame_win = blame(dir, "g")
      h.eq("Not committed yet", h.lines()[2])
      h.eq(6, #h.lines())
      assert(vim.bo[buf_of(file_win)].modified, "the buffer is left as it was")
      h.eq("", h.sh(dir, "git status --porcelain"), "and nothing is written")
      h.eq(2, vim.api.nvim_win_get_cursor(blame_win)[1] and 2)
    end,
  },
  {
    "a buffer is blamed as Vim would write it, in its encoding and with its BOM",
    function()
      -- "a" in Shift_JIS, and "a" after a BOM in UTF-8.
      local dir = h.repo(
        [[printf '\202\240\n' > sjis && printf '\357\273\277a\n' > bom && git add . && git commit -qm 'Add files']]
      )
      for _, case in ipairs({ { "sjis", "++enc=cp932" }, { "bom", "" } }) do
        fresh(dir)
        vim.cmd("edit " .. case[2] .. " " .. case[1])
        local _, blame_win = blame(dir, case[1])
        h.eq(short(dir, "HEAD"), h.lines(buf_of(blame_win))[1]:match("^%x+"), case[1])
      end
    end,
  },
  {
    "- blames the file before the change of the line, and CTRL-O goes back",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      local first = buf_of(blame_win)
      local worktree = buf_of(file_win)
      -- Line 5 was changed by the rename; before it, the file was f.
      vim.api.nvim_win_set_cursor(blame_win, { 5, 0 })
      vim.cmd("normal -")
      local parent = short(dir, "HEAD~1")
      h.wait(function()
        return buf_of(blame_win) ~= first and not h.lines(buf_of(blame_win))[1]:find("^Loading")
      end, "the blame before the change")
      h.settle()
      h.eq(
        require("kiln.ui").show_name(dir, parent, "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq({ "1", "2", "three", "4", "5" }, h.lines(buf_of(file_win)))
      h.eq(
        "%<" .. parent .. " f",
        vim.api.nvim_get_option_value("winbar", { win = blame_win, scope = "local" })
      )
      h.eq(5, vim.api.nvim_win_get_cursor(file_win)[1])
      h.eq(5, vim.api.nvim_win_get_cursor(blame_win)[1])
      h.eq(short(dir, "HEAD~2"), h.lines(buf_of(blame_win))[4]:match("^%x+"))
      h.eq(short(dir, "HEAD~2"), h.lines(buf_of(blame_win))[5]:match("^%x+"))
      -- Line 3 there was changed by HEAD~1, whose parent has "3".
      vim.api.nvim_set_current_win(blame_win)
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      local second = buf_of(blame_win)
      vim.cmd("normal -")
      h.wait(function()
        return buf_of(blame_win) ~= second and not h.lines(buf_of(blame_win))[1]:find("^Loading")
      end, "the blame before the second change")
      h.settle()
      h.eq({ "1", "2", "3", "4", "5" }, h.lines(buf_of(file_win)))
      h.eq(3, vim.api.nvim_win_get_cursor(file_win)[1])
      -- Back twice, the file of the worktree comes back with the first blame.
      vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
      vim.wait(50)
      h.eq(second, buf_of(blame_win))
      vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
      vim.wait(50)
      h.eq(first, buf_of(blame_win))
      h.wait(function()
        return buf_of(file_win) == worktree
      end, "the file of the worktree on the right")
      assert(vim.wo[file_win].scrollbind)
    end,
  },
  {
    "- on a line of the commit that added the file says so",
    function()
      local dir = h.repo(HISTORY)
      local _, blame_win = blame(dir, "g")
      local first = buf_of(blame_win)
      vim.api.nvim_win_set_cursor(blame_win, { 1, 0 })
      local msgs, restore = h.capture_notify()
      vim.cmd("normal -")
      h.settle()
      restore()
      h.eq({ ("kiln: %s added f; there is nothing before it"):format(short(dir, "HEAD~2")) }, msgs)
      h.eq(first, buf_of(blame_win))
    end,
  },
  {
    "- where git blamed no further back, in a shallow clone or with --since, says so",
    function()
      local dir = h.repo(HISTORY)
      local clone = vim.fs.normalize(vim.fn.tempname())
      h.sh(dir, ("git clone -q --depth 1 file://%s %s"):format(dir, clone))
      for _, case in ipairs({ { clone, nil }, { dir, "--since=2024-01-03T00:00:00Z" } }) do
        local _, blame_win = blame(case[1], "g", case[2])
        local first = buf_of(blame_win)
        vim.api.nvim_win_set_cursor(blame_win, { 1, 0 })
        local hash = h.lines(first)[1]:match("^%x+")
        local msgs, restore = h.capture_notify()
        vim.cmd("normal -")
        h.settle()
        restore()
        h.eq({
          ("kiln: git blamed no further back than %s, as in a shallow clone or with --since"):format(
            hash
          ),
        }, msgs, case[1])
        h.eq(first, buf_of(blame_win))
      end
    end,
  },
  {
    "<CR> opens the diff of the commit on the right, at the line, and CTRL-O goes back",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      local worktree = buf_of(file_win)
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      h.wait(function()
        return vim.bo[buf_of(file_win)].filetype == "kilndiff" and #h.lines(buf_of(file_win)) > 5
      end, "the diff view")
      h.settle()
      h.eq(file_win, vim.api.nvim_get_current_win())
      h.eq(blame_win, vim.api.nvim_tabpage_list_wins(0)[1], "the blame stays")
      h.eq("kilnblame", vim.bo[buf_of(blame_win)].filetype)
      assert(not vim.wo[file_win].scrollbind, "the diff does not scroll with the blame")
      h.eq("    +three", "  " .. vim.api.nvim_get_current_line())
      local header = h.lines()[1]
      assert(header:find(short(dir, "HEAD~1") .. "^.." .. short(dir, "HEAD~1"), 1, true), header)
      vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
      h.wait(function()
        return buf_of(file_win) == worktree
      end, "the file again")
      h.wait(function()
        return vim.wo[file_win].scrollbind
      end, "bound again")
    end,
  },
  {
    "<CR> opens the diff on the right also when another window shows the diff view",
    function()
      local dir = h.repo(HISTORY)
      fresh(dir)
      vim.cmd("tabnew")
      require("kiln").open({ view = "diff", range = "HEAD~1..HEAD", kind = "replace" })
      h.wait(function()
        return vim.bo.filetype == "kilndiff"
      end, "the diff view in another tab page")
      h.settle()
      local other = vim.api.nvim_get_current_win()
      vim.cmd("tabfirst")
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      h.wait(function()
        return vim.bo[buf_of(file_win)].filetype == "kilndiff"
      end, "the diff view on the right")
      h.settle()
      h.eq(file_win, vim.api.nvim_get_current_win())
      h.eq("    +three", "  " .. vim.api.nvim_get_current_line())
      assert(vim.api.nvim_win_is_valid(other))
      vim.cmd("tabonly")
    end,
  },
  {
    "<CR> and dv on a line not committed yet go to its change in the status view",
    function()
      -- Line 2 is staged and line 6 is not; a line added at the top, not
      -- staged, puts the lines of the index one above those of the worktree.
      -- The file has another name in HEAD.
      local dir = h.repo([[
seq 9 > old && git add old && git commit -qm c && git mv old f
perl -pi -e 's/^2$/two/' f && git add f && perl -pi -e 's/^6$/six/; s/^1$/0\n1/' f]])
      local function press(lnum, keys)
        local file_win = blame(dir, "f")
        vim.api.nvim_win_set_cursor(0, { lnum, 0 })
        h.eq("Not committed yet", vim.api.nvim_get_current_line())
        vim.cmd("normal " .. vim.keycode(keys))
        h.settle()
        return file_win
      end
      local function section()
        local view = require("kiln.view").of_buf(vim.api.nvim_get_current_buf())
        return view.nodes[vim.fn.line(".")].section
      end
      for lnum, expected in pairs({ [7] = { "  +six", "unstaged" }, [3] = { "  +two", "staged" } }) do
        local file_win = press(lnum, "<CR>")
        h.eq(file_win, vim.api.nvim_get_current_win())
        h.eq("kilnstatus", vim.bo.filetype)
        h.eq(expected, { vim.api.nvim_get_current_line(), section() })
        vim.cmd([[execute "normal \<C-o>"]])
        h.eq("f", vim.fn.expand("%:t"))
      end
      local function sides()
        return vim.tbl_map(function(w)
          return vim.api.nvim_buf_get_name(buf_of(w)):match("[^/]*$")
        end, vim.api.nvim_tabpage_list_wins(0))
      end
      press(7, "dv")
      h.eq({ "index:f", "f" }, sides())
      h.eq({ "six", 7 }, { vim.api.nvim_get_current_line(), vim.fn.line(".") })
      vim.cmd("tabclose")
      press(3, "dv")
      h.eq({ "HEAD:old", "index:f" }, sides())
      h.eq({ "two", 2 }, { vim.api.nvim_get_current_line(), vim.fn.line(".") })
      vim.cmd("tabclose")
      -- The status has nothing of what is not written, which dv shows.
      fresh(dir)
      vim.cmd.edit("f")
      vim.api.nvim_buf_set_lines(0, -1, -1, false, { "10" })
      local msgs, restore = h.capture_notify()
      press(11, "<CR>")
      restore()
      h.eq("kilnblame", vim.bo.filetype)
      h.eq({ "kiln: write f first: the status shows the file as written" }, msgs)
      vim.cmd("normal dv")
      h.settle()
      h.eq({ "index:f", "f" }, sides())
      h.eq("10", vim.api.nvim_get_current_line())
      vim.cmd("tabclose")
    end,
  },
  {
    "<CR> and dv on a line of a file with conflicts go to its conflict",
    function()
      local dir = h.repo([[
seq 5 > f && git add f && git commit -qm base && git switch -qc other
perl -pi -e 's/^3$/theirs/' f && git commit -qam other && git switch -q main
perl -pi -e 's/^3$/ours/' f && git commit -qam ours
git merge -q other >/dev/null 2>&1 || true]])
      blame(dir, "f")
      local l = 0
      for i, text in ipairs(h.lines()) do
        l = l == 0 and text == "Not committed yet" and i or l
      end
      vim.api.nvim_win_set_cursor(0, { l, 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", {})
      vim.cmd("normal dv")
      h.settle()
      h.eq(3, #vim.api.nvim_tabpage_list_wins(0))
      vim.cmd("tabclose")
      vim.cmd("normal " .. vim.keycode("<CR>"))
      h.settle()
      h.eq("kilnstatus", vim.bo.filetype)
      h.eq("U f", vim.api.nvim_get_current_line())
    end,
  },
  {
    "gl opens the log of the file up to the commit of the line, on the right",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      vim.cmd("normal gl")
      h.wait(function()
        return vim.bo[buf_of(file_win)].filetype == "kilnlog"
      end, "the log view")
      h.settle()
      local text = table.concat(h.lines(buf_of(file_win)), "\n")
      assert(text:find("-- f", 1, true), text)
      assert(text:find("Spell out three", 1, true) and not text:find("Rename", 1, true), text)
    end,
  },
  {
    "gq closes the blame and brings back the file as it was",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      local worktree = buf_of(file_win)
      vim.api.nvim_win_set_cursor(blame_win, { 5, 0 })
      vim.cmd("normal -")
      h.wait(function()
        return buf_of(file_win) ~= worktree
      end, "the file before the change")
      h.settle()
      vim.cmd("normal gq")
      h.eq({ file_win }, vim.api.nvim_tabpage_list_wins(0))
      h.eq(worktree, buf_of(file_win))
      assert(not vim.wo[file_win].scrollbind)
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local name = vim.api.nvim_buf_get_name(buf)
        assert(not name:find("^kiln://blame/"), name)
      end
    end,
  },
  {
    "blames at a revision, and a file of a commit at its commit",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g", "HEAD")
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD"), "g"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(5, #h.lines(buf_of(blame_win)))
      vim.cmd("normal gq")
      require("kiln.commits").show_file(
        { repo = require("kiln.repo").get(dir) },
        short(dir, "HEAD~2"),
        "f",
        nil,
        "replace"
      )
      h.wait(function()
        return vim.b.kiln_path == "f"
      end, "the file of the commit")
      local shown = vim.api.nvim_get_current_win()
      local shown_buf = vim.api.nvim_get_current_buf()
      vim.cmd("Kiln blame")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame of the commit")
      h.settle()
      for _, l in ipairs(h.lines()) do
        assert(l:find("^" .. short(dir, "HEAD~2") .. " "), l)
      end
      h.eq(shown_buf, buf_of(shown), "the file itself stays on the right")
      vim.cmd("normal gq")
      h.eq(shown_buf, buf_of(shown))
    end,
  },
  {
    "a file kiln shows at a revision named by a ref is blamed in place",
    function()
      local dir = h.repo(HISTORY .. "echo six >> g\n")
      fresh(dir)
      vim.cmd.edit("g")
      vim.cmd("Kiln diffsplit HEAD")
      local side
      h.wait(function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.b[buf_of(w)].kiln_rev == "HEAD" then
            side = w
          end
        end
        return side ~= nil
      end, "the side of HEAD")
      h.settle()
      local side_buf = buf_of(side)
      vim.api.nvim_set_current_win(side)
      vim.cmd("Kiln blame")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame")
      h.settle()
      h.eq(side_buf, buf_of(side), "the side itself stays on the right")
      vim.cmd("normal gq")
      h.settle()
      h.eq(side_buf, buf_of(side))
      assert(vim.wo[side].diff, "the side is still in the diff")
      vim.cmd("silent! tabonly")
    end,
  },
  {
    "ga on a line removed from a file renamed in the index blames it in HEAD",
    function()
      local dir = h.repo(
        "seq 1 20 > a && git add a && git commit -qm c1 && git mv a b"
          .. " && perl -ni -e 'print unless /^15$/' b"
      )
      vim.cmd.cd(dir)
      vim.cmd("enew")
      require("kiln").open({ view = "status", kind = "replace" })
      h.settle()
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^M b$") + 1, 0 })
      vim.cmd("normal >")
      h.settle()
      vim.api.nvim_win_set_cursor(0, { vim.fn.match(h.lines(), "^  -15$") + 1, 0 })
      vim.cmd("normal ga")
      h.settle()
      h.eq({ "kilnblame", 15 }, { vim.bo.filetype, vim.fn.line(".") })
    end,
  },
  {
    "options that change what git blame prints are refused",
    function()
      local dir = h.repo(HISTORY)
      vim.cmd.cd(dir)
      vim.cmd.edit("g")
      for _, opt in ipairs({ "-L1,2", "--no-porcelain", "--no-line-porcelain" }) do
        local msgs, restore = h.capture_notify()
        vim.cmd("Kiln blame " .. opt)
        restore()
        h.eq({
          ("kiln: the blame view does not take %s, which changes what git blame prints"):format(
            opt
          ),
        }, msgs)
      end
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
    end,
  },
  {
    "a file git cannot blame opens no blame",
    function()
      local dir = h.repo(HISTORY .. "echo u > untracked")
      fresh(dir)
      vim.cmd.edit("untracked")
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln blame")
      h.wait(function()
        return #msgs > 0
      end, "the error")
      h.settle()
      vim.wait(20)
      restore()
      assert(msgs[1]:find("no such path 'untracked' in HEAD", 1, true), msgs[1])
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
      assert(not vim.wo.scrollbind)
    end,
  },
  {
    ":Kiln blame again beside the blame goes to it, and in the blame does nothing",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_set_current_win(file_win)
      vim.cmd("Kiln blame")
      h.settle()
      h.eq(blame_win, vim.api.nvim_get_current_win())
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      local first = buf_of(blame_win)
      local msgs, restore = h.capture_notify()
      vim.cmd("Kiln blame HEAD~1")
      h.settle()
      restore()
      h.eq({}, msgs)
      h.eq(blame_win, vim.api.nvim_get_current_win())
      h.eq(first, buf_of(blame_win))
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
    end,
  },
  {
    "a file written from Neovim is blamed again",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_set_current_win(file_win)
      vim.api.nvim_buf_set_lines(0, 0, 0, false, { "zero" })
      vim.cmd("silent write")
      h.wait(function()
        return h.lines(buf_of(blame_win))[1] == "Not committed yet"
      end, "the new line")
      h.eq(6, #h.lines(buf_of(blame_win)))
    end,
  },
  {
    "changes not written are blamed by R, not as they are made",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      vim.api.nvim_set_current_win(file_win)
      vim.api.nvim_buf_set_lines(0, 0, 0, false, { "zero" })
      h.settle()
      h.eq(5, #h.lines(buf_of(blame_win)), "not as they are made")
      vim.api.nvim_set_current_win(blame_win)
      vim.cmd("normal R")
      h.wait(function()
        return h.lines(buf_of(blame_win))[1] == "Not committed yet"
      end, "the new line")
      h.eq(6, #h.lines(buf_of(blame_win)))
      assert(vim.bo[buf_of(file_win)].modified, "and nothing is written")
    end,
  },
  {
    "ga in the diff view blames the file on the side of the line under the cursor",
    function()
      local dir = h.repo(HISTORY)
      fresh(dir)
      vim.cmd("Kiln diff HEAD~2..HEAD~ kind=replace")
      local view_win = vim.api.nvim_get_current_win()
      local function ga(text)
        vim.api.nvim_set_current_win(view_win)
        h.wait(function()
          return vim.tbl_contains(h.lines(), text)
        end, text)
        vim.fn.search("^\\V" .. text .. "\\$")
        vim.cmd("normal ga")
        h.wait(function()
          return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
        end, "the blame")
        h.settle()
        local blame_win = vim.api.nvim_get_current_win()
        local file_win = vim.fn.win_getid(vim.fn.winnr("l"))
        return blame_win, file_win
      end
      h.wait(function()
        return vim.fn.search("^M f", "n") > 0
      end, "the diff view")
      vim.fn.search("^M f")
      vim.cmd("normal >")
      -- An added line: the right side, at that line.
      local blame_win, file_win = ga("  +three")
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD~"), "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(3, vim.api.nvim_win_get_cursor(file_win)[1])
      h.eq(3, vim.api.nvim_win_get_cursor(blame_win)[1])
      assert(h.lines()[3]:find("^" .. short(dir, "HEAD~") .. " "), h.lines()[3])
      -- Opened in place of the view, as view_switch.kind says, which gq
      -- brings back.
      h.eq(view_win, file_win)
      vim.cmd("normal gq")
      h.eq({ view_win }, vim.api.nvim_tabpage_list_wins(0))
      h.eq("kilndiff", vim.bo[buf_of(view_win)].filetype)
      -- A removed line: the left side, where the line was.
      blame_win, file_win = ga("  -3")
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD~2"), "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(3, vim.api.nvim_win_get_cursor(file_win)[1])
      h.eq("3", vim.api.nvim_buf_get_lines(buf_of(file_win), 2, 3, false)[1])
      for _, l in ipairs(h.lines()) do
        assert(l:find("^" .. short(dir, "HEAD~2") .. " "), l)
      end
    end,
  },
  {
    "ga on a file of a commit blames it at the commit, and a removed line at its parent",
    function()
      local dir = h.repo(HISTORY)
      fresh(dir)
      require("kiln").open({ view = "log", kind = "replace" })
      local view_win = vim.api.nvim_get_current_win()
      h.wait(function()
        return vim.fn.search("Spell out three", "n") > 0
      end, "the log")
      vim.fn.search("Spell out three")
      vim.cmd("normal >")
      h.wait(function()
        return vim.fn.search("^  M f$", "n") > 0
      end, "the files of the commit")
      vim.fn.search("^  M f$")
      vim.cmd("normal >")
      h.wait(function()
        return vim.fn.search("^    -3$", "n") > 0
      end, "the diff of the file")
      vim.fn.search("^    -3$")
      vim.cmd("normal ga")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame")
      h.settle()
      local file_win = vim.fn.win_getid(vim.fn.winnr("l"))
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD~2"), "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(3, vim.api.nvim_win_get_cursor(file_win)[1])
      vim.cmd("normal gq")
      h.eq({ view_win }, vim.api.nvim_tabpage_list_wins(0))
      vim.fn.search("^  M f$", "b")
      vim.cmd("normal ga")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame")
      h.settle()
      file_win = vim.fn.win_getid(vim.fn.winnr("l"))
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD~"), "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      -- A line without a file says so.
      vim.cmd("normal gq")
      vim.fn.search("Spell out three", "b")
      local msgs, restore = h.capture_notify()
      vim.cmd("normal ga")
      restore()
      h.eq({ "kiln: no file under the cursor" }, msgs)
    end,
  },
  {
    "ga in the status view blames the file in the worktree, at the line",
    function()
      local dir = h.repo(HISTORY .. "printf '1\\n2\\nthree\\n4\\n5\\n' > g\n")
      fresh(dir)
      require("kiln").open({ view = "status", kind = "replace" })
      h.wait(function()
        return vim.fn.search("^M g$", "n") > 0
      end, "the status")
      vim.fn.search("^M g$")
      vim.cmd("normal >")
      h.wait(function()
        return vim.fn.search("^  +5$", "n") > 0
      end, "the diff of the file")
      local view_win = vim.api.nvim_get_current_win()
      vim.fn.search("^  +5$")
      vim.cmd("normal ga")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame")
      h.settle()
      local file_win = vim.fn.win_getid(vim.fn.winnr("l"))
      h.eq(vim.fs.joinpath(dir, "g"), vim.api.nvim_buf_get_name(buf_of(file_win)))
      h.eq(5, vim.api.nvim_win_get_cursor(file_win)[1])
      h.eq("Not committed yet", h.lines()[5])
      -- A removed line: HEAD, where the line was.
      vim.cmd("normal gq")
      h.eq("kilnstatus", vim.bo[buf_of(view_win)].filetype)
      vim.fn.search("^  -five$")
      vim.cmd("normal ga")
      h.wait(function()
        return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame of HEAD")
      h.settle()
      file_win = vim.fn.win_getid(vim.fn.winnr("l"))
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD"), "g"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(5, vim.api.nvim_win_get_cursor(file_win)[1])
      h.eq("five", vim.api.nvim_buf_get_lines(buf_of(file_win), 4, 5, false)[1])
      -- :q in the blame brings back the view as gq does.
      vim.cmd("quit")
      h.settle()
      h.eq({ view_win }, vim.api.nvim_tabpage_list_wins(0))
      h.eq("kilnstatus", vim.bo[buf_of(view_win)].filetype)
    end,
  },
  {
    "ga in a tab page closes it with the blame, from either window",
    function()
      local dir = h.repo(HISTORY)
      fresh(dir)
      require("kiln").setup({ view_switch = { kind = "tab" } })
      vim.cmd("Kiln diff HEAD~2..HEAD~ kind=replace")
      local tab = vim.api.nvim_get_current_tabpage()
      h.wait(function()
        return vim.fn.search("^M f", "n") > 0
      end, "the diff view")
      local function ga()
        vim.fn.search("^M f")
        vim.cmd("normal ga")
        h.wait(function()
          return vim.bo.filetype == "kilnblame" and h.lines()[1]:find("^%x+ ") ~= nil
        end, "the blame")
        h.settle()
      end
      ga()
      assert(vim.api.nvim_get_current_tabpage() ~= tab, "a tab page of its own")
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      vim.cmd("normal gq")
      h.settle()
      h.eq({ tab }, vim.api.nvim_list_tabpages())
      -- :q in the window of the file closes the blame and the tab page too.
      ga()
      vim.cmd("wincmd l")
      vim.cmd("quit")
      h.settle()
      h.eq({ tab }, vim.api.nvim_list_tabpages())
      h.eq(tab, vim.api.nvim_get_current_tabpage())
      -- A split opened for the blame closes with it.
      require("kiln").setup({ view_switch = { kind = "split" } })
      ga()
      h.eq(3, #vim.api.nvim_tabpage_list_wins(0))
      vim.cmd("quit")
      h.settle()
      h.eq(1, #vim.api.nvim_tabpage_list_wins(0))
      h.eq("kilndiff", vim.bo.filetype)
      require("kiln").setup({})
    end,
  },
  {
    "ga in a view the blame opened on its right blames in that blame",
    function()
      local dir = h.repo(HISTORY)
      local file_win, blame_win = blame(dir, "g")
      local first = buf_of(blame_win)
      vim.api.nvim_win_set_cursor(blame_win, { 3, 0 })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      h.wait(function()
        return vim.bo[buf_of(file_win)].filetype == "kilndiff"
          and vim.fn.search("^  +three", "n") > 0
      end, "the diff view on the right")
      h.settle()
      vim.api.nvim_set_current_win(file_win)
      vim.fn.search("^  -3$")
      vim.cmd("normal ga")
      h.wait(function()
        return vim.api.nvim_get_current_win() == blame_win
          and buf_of(blame_win) ~= first
          and h.lines()[1]:find("^%x+ ") ~= nil
      end, "the blame of the parent")
      h.settle()
      h.eq(2, #vim.api.nvim_tabpage_list_wins(0))
      h.eq(
        require("kiln.ui").show_name(dir, short(dir, "HEAD~2"), "f"),
        vim.api.nvim_buf_get_name(buf_of(file_win))
      )
      h.eq(3, vim.api.nvim_win_get_cursor(file_win)[1])
      -- CTRL-O goes back to the blame before, its file with it.
      vim.api.nvim_feedkeys(vim.keycode("<C-o>"), "x", false)
      h.settle()
      h.eq(first, buf_of(blame_win))
      h.eq(vim.fs.joinpath(dir, "g"), vim.api.nvim_buf_get_name(buf_of(file_win)))
    end,
  },
  {
    ":Kiln blame and :Kiln diffsplit in a view act on the file under the cursor",
    function()
      local dir = h.repo(
        "seq 1 9 > f && git add f && git commit -qm c1"
          .. " && perl -pi -e 's/^5$/  5/' f && git commit -qam c2 && echo 10 >> f"
      )
      vim.cmd.cd(dir)
      ---Run `cmd` in `view` on the line matching the last of `pats`, after
      ---expanding the lines matching the others. Returns what the windows
      ---show, and the line of the cursor.
      local function run(view, pats, cmd)
        vim.cmd("silent! tabonly | silent! only | silent! %bwipeout!")
        vim.cmd("Kiln " .. view .. " kind=replace")
        h.settle()
        for i, pat in ipairs(pats) do
          local l = vim.fn.match(h.lines(), pat) + 1
          assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
          vim.api.nvim_win_set_cursor(0, { l, 0 })
          vim.cmd(i < #pats and "normal >" or cmd)
          h.settle()
        end
        local shown = vim.tbl_map(function(win)
          local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
          return { name, h.lines(vim.api.nvim_win_get_buf(win)) }
        end, vim.api.nvim_tabpage_list_wins(0))
        return { shown, vim.fn.line(".") }
      end
      for _, case in ipairs({
        { "log", { " c2$", "^  M f$", "^    +  5$" } },
        { "log", { " c2$", "^  M f$", "^    -5$" } },
        { "diff HEAD~..HEAD", { "^M f ", "^  +  5$" } },
        { "status", { "^M f$", "^  +10$" } },
      }) do
        local key = run(case[1], case[2], "normal ga")
        h.eq(2, #key[1])
        h.eq(key, run(case[1], case[2], "Kiln blame"), case[1])
        key = run(case[1], case[2], "normal dv")
        h.eq(2, #key[1])
        h.eq(key, run(case[1], case[2], "Kiln diffsplit"), case[1])
      end
      -- The options go to git.
      local pats = { " c2$", "^  M f$", "^    +  5$" }
      local plain = run("log", pats, "Kiln blame")[1][1][2][5]
      local spaces = run("log", pats, "Kiln blame -w")[1][1][2][5]
      h.eq({ short(dir, "HEAD"), short(dir, "HEAD~") }, {
        plain:match("^%x+"),
        spaces:match("^%x+"),
      })
      local msgs, restore = h.capture_notify()
      run("log", { " c2$" }, "Kiln blame")
      run("log", pats, "Kiln blame HEAD~")
      run("log", pats, "Kiln diffsplit HEAD~")
      restore()
      h.eq({
        "kiln: no file under the cursor",
        "kiln: in a view, blame takes no revision: it acts on the line under the cursor",
        "kiln: in a view, diffsplit takes no revision: it acts on the line under the cursor",
      }, msgs)
      vim.cmd("silent! tabonly | silent! only")
    end,
  },
}
