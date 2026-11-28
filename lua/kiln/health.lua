local git = require("kiln.git")

local M = {}

---Which kiln this is, for bug reports: `git describe` of the checkout at
---`root`, or nil when `root` is not a checkout of its own, such as a copy
---kept inside another repository.
---@param root string
---@return string?
function M.version(root)
  if not vim.uv.fs_stat(vim.fs.joinpath(root, ".git")) then
    return nil
  end
  local res = git.exec_sync(root, { "describe", "--tags", "--always", "--dirty" })
  if res.code ~= 0 then
    return nil
  end
  return vim.trim(res.stdout)
end

function M.check()
  vim.health.start("kiln")

  local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
  vim.health.info("kiln " .. (M.version(root) or "of unknown version (not a git checkout)"))

  local v = vim.version()
  local nvim = ("%d.%d.%d"):format(v.major, v.minor, v.patch)
  local min = require("kiln.support").nvim
  if vim.version.ge(v, min) then
    vim.health.ok("Neovim " .. nvim)
  else
    vim.health.error(
      ("Neovim %s is too old; %d.%d or newer is required"):format(nvim, min[1], min[2])
    )
  end

  local warnings = require("kiln.config").warnings
  if #warnings == 0 then
    vim.health.ok("configuration")
  end
  for _, w in ipairs(warnings) do
    vim.health.warn("setup: " .. w)
  end

  if vim.fn.executable("git") == 0 then
    vim.health.error("git was not found in PATH")
    return
  end
  local res = git.exec_sync(vim.uv.cwd() or ".", { "--version" })
  local ver = git.parse_version(res.stdout)
  if res.code ~= 0 then
    vim.health.warn("could not run git --version: " .. vim.trim(res.stderr))
  elseif not ver then
    vim.health.warn("could not parse git version: " .. vim.trim(res.stdout))
  elseif vim.version.ge(ver, git.MIN_VERSION) then
    vim.health.ok("git " .. tostring(ver))
  else
    vim.health.error(git.too_old(ver))
  end

  local set = vim.tbl_filter(function(name)
    return vim.env[name] ~= nil
  end, git.LOCAL_ENV_VARS)
  if #set > 0 then
    vim.health.info(
      ("kiln ignores %s in the environment and finds the repository from the buffer or the current directory"):format(
        table.concat(set, ", ")
      )
    )
  end
end

return M
