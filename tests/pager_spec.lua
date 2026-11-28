local h = require("helpers")
local gitcmd = require("kiln.gitcmd")

---The buffers :Kiln git opened for output.
---@return integer[]
local function pager_bufs()
  return vim.tbl_filter(function(b)
    return vim.api.nvim_buf_get_name(b):find("^kiln://git/") ~= nil
  end, vim.api.nvim_list_bufs())
end

---Run `:Kiln git {cmd}` in `dir` and wait for a buffer or a notification.
---@return integer? buf, string[] msgs
local function run(dir, cmd)
  vim.cmd.cd(dir)
  local before = #pager_bufs()
  local msgs, restore = h.capture_notify()
  local ok, err = pcall(function()
    vim.cmd("Kiln git " .. cmd)
    h.wait(function()
      return #pager_bufs() > before or #msgs > 0
    end, "buffer or notification")
  end)
  restore()
  assert(ok, err)
  local bufs = pager_bufs()
  return #bufs > before and bufs[#bufs] or nil, msgs
end

return {
  {
    "pages the commands git pages, and those -p or pager.<cmd> name",
    function()
      local function pages(cmdline, value)
        return gitcmd.paginates(gitcmd.split_args(cmdline), value)
      end
      for _, yes in ipairs({
        "log",
        "show HEAD",
        "diff --cached",
        "grep foo",
        "shortlog -s",
        "whatchanged",
        "range-diff a...b",
        "blame f",
        "-c core.abbrev=9 log",
        "--no-optional-locks log",
        "stash show -p",
        "reflog",
        "reflog show main",
        "am --show-current-patch",
        "branch",
        "branch -a",
        "branch --list 'f*'",
        "branch --contains HEAD",
        "tag",
        "tag -l v1",
        "config --list",
        "config list",
        "config --get-regexp user",
        "-p status",
        "--paginate status",
      }) do
        h.eq(true, pages(yes), yes)
      end
      for _, no in ipairs({
        "status",
        "commit -m x",
        "add -p",
        "stash push",
        "reflog expire --all",
        "branch topic",
        "branch -d topic",
        "branch --set-upstream-to=origin/main",
        "branch -m old new",
        "tag v1",
        "tag -d v1",
        "config user.name",
        "config user.name me",
        "config --edit",
        "-P log",
        "--no-pager log",
        "--paginate --no-pager log",
      }) do
        h.eq(false, pages(no), no)
      end
      -- pager.<cmd>: a boolean, or a pager command, which pages.
      h.eq(true, pages("status", "true"))
      h.eq(true, pages("status", "less -S"))
      h.eq(false, pages("log", "false"))
      h.eq(false, pages("log", "off"))
      h.eq(true, pages("-p log", "false"))
    end,
  },
  {
    ":Kiln git shows what a paged command prints in a buffer that maps no key",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm one")
      local win = vim.api.nvim_get_current_win()
      local buf = run(dir, "show --format=%s --stat HEAD")
      assert(buf, "no buffer")
      h.eq(buf, vim.api.nvim_get_current_buf())
      assert(vim.api.nvim_get_current_win() ~= win, "opened in place")
      h.eq("git", vim.bo[buf].filetype)
      h.eq(false, vim.bo[buf].modifiable)
      local lines = h.lines(buf)
      h.eq("one", lines[1])
      assert(lines[#lines]:find("1 file changed"), table.concat(lines, "\n"))
      h.eq({}, vim.api.nvim_buf_get_keymap(buf, "n"))
      -- Reads are no output of their own.
      for _, e in ipairs(require("kiln.output").entries(vim.uv.fs_realpath(dir))) do
        assert(e.args[1] ~= "show", table.concat(e.args, " "))
      end
      vim.cmd("close")
      h.eq(false, vim.api.nvim_buf_is_valid(buf))
    end,
  },
  {
    "pager.<cmd> pages a command or keeps it in a notification",
    function()
      local dir = h.repo(
        "echo a > f && git add f && git commit -qm one && echo b >> f"
          .. " && git config pager.status true && git config pager.log false"
      )
      local buf = run(dir, "status --short")
      assert(buf, "status not paged")
      h.eq({ " M f" }, h.lines(buf))
      vim.cmd("close")
      local none, msgs = run(dir, "log --format=%s")
      h.eq(nil, none)
      h.eq({ "kiln: git log --format=%s: one" }, msgs)
    end,
  },
  {
    "the buffer has no colors, whatever color.ui says",
    function()
      local dir =
        h.repo("echo a > f && git add f && git commit -qm one && git config color.ui always")
      local buf = run(dir, "log --oneline")
      assert(buf, "no buffer")
      local text = table.concat(h.lines(buf), "\n")
      assert(not text:find("\27", 1, true), text)
      vim.cmd("close")
    end,
  },
  {
    "a paged command that fails or prints nothing says so instead",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm one")
      local buf, msgs = run(dir, "show missing")
      h.eq(nil, buf)
      assert(msgs[1]:find("^kiln: git show missing failed: fatal:"), msgs[1])
      buf, msgs = run(dir, "log -- nothing")
      h.eq(nil, buf)
      h.eq({ "kiln: git log -- nothing: no output" }, msgs)
    end,
  },
  {
    "require('kiln').git() with on_exit opens no buffer",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm one")
      local before = #pager_bufs()
      local res
      require("kiln").git({ "log", "--format=%s" }, {
        root = dir,
        on_exit = function(r)
          res = r
        end,
      })
      h.wait(function()
        return res ~= nil
      end, "on_exit")
      vim.wait(100)
      h.eq("one\n", res.stdout)
      h.eq(before, #pager_bufs())
    end,
  },
}
