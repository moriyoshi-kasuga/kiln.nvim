-- gi and gI: ignoring untracked files.
local h = require("helpers")

---Open the status of `dir`, with the files in the window below it.
local function status(dir)
  vim.cmd("silent! only | silent! %bwipeout!")
  vim.cmd.cd(dir)
  vim.cmd("Kiln status kind=split")
  h.settle()
  return vim.api.nvim_get_current_win()
end

local function at(pat)
  local l = vim.fn.match(h.lines(), pat) + 1
  assert(l > 0, pat .. " in\n" .. table.concat(h.lines(), "\n"))
  vim.api.nvim_win_set_cursor(0, { l, 0 })
end

local function press(keys)
  vim.cmd("normal " .. keys)
  h.settle()
end

local function untracked(dir)
  local out = h.sh(dir, "git ls-files -z --others --exclude-standard")
  return vim.split(out, "\0", { trimempty = true })
end

return {
  {
    "gi adds the untracked file to the exclude file, which the user writes",
    function()
      local dir = h.repo("echo x > f && git add f && git commit -qm c1 && echo a > a && echo b > b")
      local win = status(dir)
      at("^? a$")
      press("gi")
      h.eq(dir .. "/.git/info/exclude", vim.api.nvim_buf_get_name(0))
      h.eq("/a", vim.api.nvim_get_current_line())
      h.eq(true, vim.bo.modified)
      h.eq({ "a", "b" }, untracked(dir), "nothing is written yet")
      -- What the file held is still there.
      assert(h.lines()[1]:find("^#"), h.lines()[1])
      -- Once more adds nothing.
      local n = #h.lines()
      vim.api.nvim_set_current_win(win)
      press("gi")
      h.eq({ n, "/a" }, { #h.lines(), vim.api.nvim_get_current_line() })
      vim.cmd("silent write")
      h.eq({ "b" }, untracked(dir))
      vim.api.nvim_set_current_win(win)
      h.wait(function()
        return not vim.list_contains(h.lines(), "? a")
      end, "a left the status")
      -- A count: the .gitignore, which is not there yet.
      at("^? b$")
      press("1gi")
      h.eq(dir .. "/.gitignore", vim.api.nvim_buf_get_name(0))
      h.eq({ "/b" }, h.lines())
      vim.cmd("silent write")
      h.eq({ ".gitignore" }, untracked(dir))
    end,
  },
  {
    "gi ignores files with special names, and only those",
    function()
      local names =
        { "a*b", "q?", "[x]", "back\\slash", "#hash", "!bang", "end  ", "in side", "日本" }
      local others =
        { "aab", "qq", "x", "backslash", "d/#hash", "bang", "end", "end ", "in", "日" }
      local dir = h.repo("git commit -q --allow-empty -m c1 && mkdir d")
      for _, name in ipairs(vim.list_extend(vim.list_extend({}, names), others)) do
        h.sh(dir, "echo x > " .. h.quote(name))
      end
      h.sh(dir, "git add d && git commit -qm d")
      table.remove(others, vim.fn.index(others, "d/#hash") + 1)
      status(dir)
      local want = {}
      for _, name in ipairs(names) do
        local l
        for i, n in pairs(require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).nodes) do
          l = n.file and n.file.path == name and i or l
        end
        assert(l, name)
        vim.api.nvim_win_set_cursor(0, { l, 0 })
        press("gi")
        table.insert(want, name)
        vim.cmd("silent write | wincmd p")
        h.eq("kilnstatus", vim.bo.filetype)
        h.settle()
        -- Drawn again without the file.
        h.wait(function()
          for _, n in pairs(require("kiln.view").of_buf(vim.api.nvim_get_current_buf()).nodes) do
            if n.file and n.file.path == name then
              return false
            end
          end
          return true
        end, name .. " left the status")
      end
      local left = untracked(dir)
      table.sort(left)
      table.sort(others)
      h.eq(others, left)
      h.eq(nil, require("kiln.ignore").pattern("a\nb"))
      h.eq(nil, require("kiln.ignore").pattern("a\r"))
    end,
  },
  {
    "gi takes a selection and directories, and says when there is nothing to ignore",
    function()
      local dir = h.repo(
        "echo x > f && git add f && git commit -qm c1 && echo y > f"
          .. " && mkdir d && echo 1 > d/a && echo 2 > d/b && echo z > z"
      )
      local win = status(dir)
      at("^? d/$")
      press(">")
      local n = vim.fn.match(h.lines(), "^? z$") - vim.fn.match(h.lines(), "^? d/$")
      assert(n > 1, "the files of d are listed")
      at("^? d/$")
      press(("V%djgi"):format(n))
      local lines = h.lines()
      h.eq({ "/d/", "/z" }, vim.list_slice(lines, #lines - 1))
      vim.cmd("silent write")
      h.eq({}, untracked(dir))
      vim.api.nvim_set_current_win(win)
      h.settle()
      at("^M f$")
      local msgs, restore = h.capture_notify()
      press("gi")
      vim.cmd("Kiln log")
      h.settle()
      press("gi")
      restore()
      h.eq({
        "kiln: no untracked file under the cursor",
        "kiln: no untracked file under the cursor",
      }, msgs)
      -- gI opens the file from any view, and adds nothing.
      press("gI")
      h.eq(dir .. "/.git/info/exclude", vim.api.nvim_buf_get_name(0))
      h.eq({ false, lines }, { vim.bo.modified, h.lines() })
    end,
  },
  {
    "gi in a linked worktree writes the exclude file git reads, and the status follows",
    function()
      local main = h.repo("git commit -q --allow-empty -m c1")
      local dir = main .. "-linked"
      -- info/ may be missing, as with a template that has none.
      h.sh(main, "git worktree add -q " .. h.quote(dir) .. " && rm -r .git/info")
      h.sh(dir, "echo a > a")
      local win = status(dir)
      at("^? a$")
      press("gi")
      h.eq(main .. "/.git/info/exclude", vim.api.nvim_buf_get_name(0))
      h.eq({ "/a" }, h.lines())
      vim.cmd("silent write")
      h.eq({}, untracked(dir))
      vim.api.nvim_set_current_win(win)
      h.wait(function()
        return not vim.list_contains(h.lines(), "? a")
      end, "a left the status")
      vim.cmd("silent! only")
    end,
  },
}
