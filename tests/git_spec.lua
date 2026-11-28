local h = require("helpers")

---Load a fresh copy of kiln.git (its version check caches success), with a
---fake `git` that reports `version` first on PATH.
---`version` may be a list of lines for the script instead.
local function with_fake_git(version, fn)
  local bin = vim.fs.normalize(vim.fn.tempname())
  vim.fn.mkdir(bin, "p")
  local script = bin .. "/git"
  local lines = type(version) == "table" and version
    or { "#!/bin/sh", "echo 'git version " .. version .. "'" }
  vim.fn.writefile(lines, script)
  vim.fn.setfperm(script, "rwxr-xr-x")
  local path = vim.env.PATH
  local loaded = package.loaded["kiln.git"]
  vim.env.PATH = bin .. ":" .. path
  package.loaded["kiln.git"] = nil
  local ok, err = pcall(fn, require("kiln.git"))
  vim.env.PATH = path
  package.loaded["kiln.git"] = loaded
  if not ok then
    error(err, 0)
  end
end

return {
  {
    "a summary of a failure names why it failed, not the progress before it",
    function()
      local git = require("kiln.git")
      h.eq(
        "CONFLICT (content): Merge conflict in a.txt (see :Kiln output)",
        git.summary({
          code = 1,
          stdout = "Auto-merging a.txt\nCONFLICT (content): Merge conflict in a.txt\n",
          stderr = "error: could not apply 1234567... c2\n",
        })
      )
      h.eq(
        "error: could not apply 1234567... c2 (see :Kiln output)",
        git.summary({
          code = 1,
          stdout = "",
          stderr = "Created autostash: abc\nRebasing (1/2)\rerror: could not apply 1234567... c2\n",
        })
      )
      h.eq("exited with 1", git.summary({ code = 1, stdout = "", stderr = "" }))
      h.eq(
        "! [rejected]        main -> main (fetch first) (see :Kiln output)",
        git.summary({
          code = 1,
          stdout = "",
          stderr = "To /tmp/r\n ! [rejected]        main -> main (fetch first)\n"
            .. "error: failed to push some refs to '/tmp/r'\n",
        })
      )
      h.eq(
        "Created autostash: abc (see :Kiln output)",
        git.summary({
          code = 0,
          stdout = "Created autostash: abc\nApplied autostash.\n",
          stderr = "",
        })
      )
    end,
  },
  {
    "git versions are parsed from the output of git --version",
    function()
      local git = require("kiln.git")
      h.eq("2.35.1", tostring(git.parse_version("git version 2.35.1\n")))
      h.eq("2.39.5", tostring(git.parse_version("git version 2.39.5 (Apple Git-154)")))
      h.eq(nil, git.parse_version("something else"))
    end,
  },
  {
    "the installed git is accepted",
    function()
      h.eq(nil, require("kiln.git").check_version())
    end,
  },
  {
    "a git older than the minimum is refused",
    function()
      with_fake_git("2.48.2", function(git)
        h.eq("git 2.48.2 is too old; 2.49 or newer is required", git.check_version())
      end)
      with_fake_git("2.49.0", function(git)
        h.eq(nil, git.check_version())
      end)
    end,
  },
  {
    "an unparsable git version is not refused",
    function()
      with_fake_git("unknown", function(git)
        h.eq(nil, git.check_version())
      end)
    end,
  },
  {
    "a synchronous call gives up on a git that does not answer",
    function()
      -- With exec, stopping the script stops sleep; without, sleep is left
      -- holding the output open.
      for _, sleep in ipairs({ "exec sleep 5", "sleep 5" }) do
        with_fake_git({ "#!/bin/sh", sleep }, function(git)
          git.SYNC_TIMEOUT = 200
          local start = vim.uv.hrtime()
          local res = git.exec_sync(vim.fn.getcwd(), { "rev-parse", "--show-toplevel" })
          assert((vim.uv.hrtime() - start) / 1e6 < 2000, "waited for git")
          h.eq(124, res.code)
          h.eq("git rev-parse did not answer within 200 ms\n", res.stderr)
          -- The version check does not refuse it either.
          h.eq(nil, git.check_version())
        end)
      end
    end,
  },
  {
    "kiln does not open with a git that is too old",
    function()
      with_fake_git("2.30.0", function()
        local messages = {}
        local notify = vim.notify
        vim.notify = function(msg)
          table.insert(messages, msg)
        end
        local ok, err = pcall(require("kiln").open, { root = vim.fn.getcwd() })
        vim.notify = notify
        assert(ok, err)
        h.eq({ "kiln: git 2.30.0 is too old; 2.49 or newer is required" }, messages)
        h.eq(1, #vim.api.nvim_list_tabpages())
      end)
    end,
  },
  {
    "GIT_DIR and GIT_INDEX_FILE inherited by Neovim do not redirect git",
    function()
      local here = h.repo("echo a > a && git add a && git commit -qm here && echo b >> a")
      local other = h.repo("echo o > o && git add o && git commit -qm other")
      vim.env.GIT_DIR = other .. "/.git"
      vim.env.GIT_INDEX_FILE = other .. "/.git/index"
      local ok, err = pcall(function()
        vim.cmd.cd(here)
        vim.cmd("enew")
        require("kiln").open({ view = "status", kind = "replace" })
        h.wait(function()
          return vim.list_contains(h.lines(), "M a")
        end, "status of the current directory")
      end)
      vim.env.GIT_DIR = nil
      vim.env.GIT_INDEX_FILE = nil
      assert(ok, err)
    end,
  },
  {
    "a buffer inside the git directory opens the repository around it",
    function()
      local dir = h.repo("git commit -q --allow-empty -m c1")
      local none = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(none, "p")
      vim.cmd.cd(none)
      vim.cmd.edit(dir .. "/.git/config")
      local root, err = require("kiln.repo").resolve()
      vim.cmd("bwipeout")
      h.eq({ vim.uv.fs_realpath(dir) }, { root, err })
    end,
  },
  {
    "git's error is shown when it is not that there is no repository",
    function()
      local dir = h.repo("git config core.repositoryformatversion 99")
      local function open_msgs(opts)
        local msgs, restore = h.capture_notify()
        local ok, err = pcall(require("kiln").open, opts)
        restore()
        assert(ok, err)
        return msgs
      end
      local expected = { "kiln: fatal: Expected git repo version <= 1, found 99" }
      h.eq(expected, open_msgs({ root = dir }))
      vim.cmd.cd(dir)
      vim.cmd("enew")
      h.eq(expected, open_msgs({}))
      local none = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(none, "p")
      vim.cmd.cd(none)
      h.eq({ "kiln: not inside a git repository" }, open_msgs({}))
      h.eq({ "kiln: " .. none .. " is not inside a git repository" }, open_msgs({ root = none }))
      -- The question git asks of a repository owned by someone else.
      local owned = h.repo()
      vim.env.GIT_TEST_ASSUME_DIFFERENT_OWNER = "1"
      local msgs = open_msgs({ root = owned })
      vim.env.GIT_TEST_ASSUME_DIFFERENT_OWNER = nil
      assert(msgs[1]:find("^kiln: fatal: detected dubious ownership"), msgs[1])
      assert(msgs[1]:find("safe.directory", 1, true), msgs[1])
    end,
  },
}
