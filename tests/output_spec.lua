local h = require("helpers")

return {
  {
    "progress that git rewrites in place shows its last state, without ^M",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      vim.cmd.cd(dir)
      local root = vim.uv.fs_realpath(dir)
      require("kiln.output").record(root, { "rebase", "-i", "HEAD~1" }, {
        code = 0,
        stdout = "",
        stderr = "Rebasing (1/2)\rRebasing (2/2)\rSuccessfully rebased.\n",
      })
      h.wait(function()
        return #require("kiln.output").entries(root) == 1
      end, "entry")
      require("kiln").open({ view = "output", kind = "replace" })
      local text = table.concat(h.lines(), "\n")
      assert(text:find("\n  Successfully rebased%.$"), text)
      assert(not text:find("\r", 1, true), text)
    end,
  },
  {
    "the output maps no key, and mappings.output is an unknown view",
    function()
      require("kiln").setup({ mappings = { output = { ["Q"] = "close" } } })
      local ok, err = pcall(function()
        h.eq({ "unknown view in mappings: output" }, require("kiln.config").warnings)
        local dir = h.repo("git commit -q --allow-empty -m c1")
        vim.cmd.cd(dir)
        require("kiln").open({ view = "output", kind = "tab" })
        h.eq("kilnoutput", vim.bo.filetype)
        h.eq({}, vim.api.nvim_buf_get_keymap(0, "n"))
        h.eq({}, vim.api.nvim_buf_get_keymap(0, "x"))
      end)
      require("kiln").setup({})
      assert(ok, err)
    end,
  },
  {
    "a newline in an argument is shown as \\n",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      vim.cmd.cd(dir)
      local done = false
      require("kiln").git({ "commit", "-q", "--allow-empty", "-m", "title\n\nbody" }, {
        on_exit = function()
          done = true
        end,
      })
      h.wait(function()
        return done
      end, "commit")
      require("kiln").open({ view = "output", kind = "replace" })
      local text = table.concat(h.lines(), "\n")
      assert(text:find("-m title\\n\\nbody", 1, true), text)
    end,
  },
  {
    "records state-changing and failing git commands",
    function()
      local dir = h.repo("echo a > a")
      local root = vim.fs.normalize(dir)
      local async = require("kiln.async")
      local git = require("kiln.git")
      local done = false
      async.run(function()
        git.exec(root, { "status" }, { read = true })
        git.exec(root, { "add", "a" })
        git.exec(root, { "rev-parse", "--verify", "nope" }, { read = true })
        done = true
      end)
      h.wait(function()
        return done and #require("kiln.output").entries(root) == 2
      end, "two entries")
      local entries = require("kiln.output").entries(root)
      h.eq({ "add", "a" }, entries[1].args)
      h.eq(128, entries[2].code)
      vim.cmd.cd(dir)
      require("kiln").open({ view = "output", kind = "replace" })
      local text = table.concat(h.lines(), "\n")
      assert(text:find("%$ git add a"), text)
      assert(text:find("%[exit 128%]"), text)
    end,
  },
  {
    "the output view keeps long output short, appends, and leaves the cursor where it is",
    function()
      local output = require("kiln.output")
      local dir = h.repo()
      local root = vim.fs.normalize(dir)
      local function record(i, out)
        output.record(root, { "cmd" .. i }, { code = 0, stdout = out or "", stderr = "" })
      end
      local function wait_count(n)
        h.wait(function()
          return #output.entries(root) == n
        end, n .. " entries")
      end
      -- Recorded while no window shows it, drawn when one does.
      record(1, table.concat(vim.fn.range(1, output.MAX_LINES + 500), "\n"))
      wait_count(1)
      vim.cmd.cd(dir)
      require("kiln").open({ view = "output", kind = "replace" })
      local lines = h.lines()
      h.eq(output.MAX_LINES + 2, #lines)
      h.eq("  (500 more lines)", lines[#lines])
      assert(lines[1]:find("%$ git cmd1$"), lines[1])
      -- The cursor at the last line follows; elsewhere it stays.
      record(2, "two")
      wait_count(2)
      h.eq("  two", h.lines()[vim.fn.line(".")])
      vim.api.nvim_win_set_cursor(0, { 1, 0 })
      record(3, "three")
      wait_count(3)
      h.eq(1, vim.fn.line("."))
      h.eq("  three", h.lines()[vim.fn.line("$")])
      -- The oldest entries leave the top once there are too many.
      for i = 4, 202 do
        record(i)
      end
      wait_count(200)
      lines = h.lines()
      assert(lines[1]:find("%$ git cmd3$"), lines[1])
      assert(lines[#lines]:find("%$ git cmd202$"), lines[#lines])
      -- cmd3 with its line, 199 one-line entries and a blank line before each.
      h.eq(2 + 199 + 199, #lines)
    end,
  },
  {
    "pathspecs given by kiln are literal",
    function()
      local dir = h.repo("echo a > '*.txt' && echo b > b.txt")
      local done
      require("kiln.async").run(function()
        require("kiln.git").exec(vim.fs.normalize(dir), { "add", "--", "*.txt" })
        done = true
      end)
      h.wait(function()
        return done
      end)
      h.eq("*.txt\n", h.sh(dir, "git diff --cached --name-only"))
    end,
  },
}
