-- doc/kiln.txt is the reference: it has to build, name every action,
-- option, default key and highlight group, and agree with the code on the
-- defaults and the minimum versions. The README and CI agree with it too.
local h = require("helpers")

local ROOT = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))

---@param ... string path below the root of the repository
local function read(...)
  return table.concat(vim.fn.readfile(vim.fs.joinpath(ROOT, ...)), "\n")
end

local function read_doc()
  return read("doc", "kiln.txt")
end

---Leaf options of `tbl` as dotted paths, with their default values.
---@return table<string, any>
local function leaf_options(tbl, prefix, out)
  out = out or {}
  for key, value in pairs(tbl) do
    local path = prefix .. key
    if type(value) == "table" and key ~= "mappings" then
      leaf_options(value, path .. ".", out)
    else
      out[path] = value
    end
  end
  return out
end

return {
  {
    "the help file builds its tags without errors",
    function()
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p")
      vim.fn.writefile(vim.split(read_doc(), "\n"), vim.fs.joinpath(dir, "kiln.txt"))
      vim.cmd.helptags(dir)
      local tags = vim.fn.readfile(vim.fs.joinpath(dir, "tags"))
      assert(#tags > 30, "too few tags: " .. #tags)
    end,
  },
  {
    "the help file names every action, option and highlight group",
    function()
      local doc = read_doc()
      local missing = {}
      for name in pairs(require("kiln.actions")) do
        if not doc:find("`" .. name .. "`", 1, true) then
          table.insert(missing, "action " .. name)
        end
      end
      for path in pairs(leaf_options(require("kiln.config").defaults, "")) do
        if not doc:find(path, 1, true) then
          table.insert(missing, "option " .. path)
        end
      end
      require("kiln.ui").setup_highlights()
      for _, group in ipairs(vim.fn.getcompletion("Kiln", "highlight")) do
        -- The groups of hashes in the blame are named by the help as one.
        if group:match("^KilnBlameHash%x+$") then
          group = "KilnBlameHash{hash}"
        end
        if not doc:find("`" .. group .. "`", 1, true) then
          table.insert(missing, "highlight " .. group)
        end
      end
      table.sort(missing)
      h.eq({}, missing)
    end,
  },
  {
    "every action has a description, and every description an action",
    function()
      local actions = vim.tbl_keys(require("kiln.actions"))
      local descriptions = vim.tbl_keys(require("kiln.descriptions"))
      table.sort(actions)
      table.sort(descriptions)
      h.eq(actions, descriptions)
    end,
  },
  {
    "the help file names every default key",
    function()
      local doc = read_doc()
      local missing = {}
      for view, keys in pairs(require("kiln.config").default_mappings) do
        for lhs in pairs(keys) do
          if not doc:find("`" .. lhs .. "`", 1, true) then
            table.insert(missing, view .. " " .. lhs)
          end
        end
      end
      table.sort(missing)
      h.eq({}, missing)
    end,
  },
  {
    "the defaults in the help file are those of the code",
    function()
      local lines = vim.split(read_doc(), "\n")
      local wrong = {}
      local options = leaf_options(require("kiln.config").defaults, "")
      -- The default mappings are listed per key instead.
      options.mappings = nil
      options["conflict.mappings"] = nil
      for path, value in pairs(options) do
        local found
        for i, line in ipairs(lines) do
          if vim.startswith(line, path) and line:sub(#path + 1, #path + 1):match("^%s?$") then
            -- The default is on the line of the option or the next one.
            found = (line .. " " .. (lines[i + 1] or "")):match("%(default `([^`]*)`")
            break
          end
        end
        if found ~= vim.inspect(value) then
          table.insert(
            wrong,
            ("%s: help %s, code %s"):format(path, tostring(found), vim.inspect(value))
          )
        end
      end
      table.sort(wrong)
      h.eq({}, wrong)
    end,
  },
  {
    "every |link| of the help file has a target",
    function()
      local doc = read_doc()
      local tags = {}
      for _, line in ipairs(vim.fn.readfile(vim.fs.joinpath(vim.env.VIMRUNTIME, "doc", "tags"))) do
        tags[line:match("^[^\t]+")] = true
      end
      for tag in doc:gmatch("%*([^*%s]+)%*") do
        tags[tag] = true
      end
      local missing = {}
      for _, line in ipairs(vim.split(doc, "\n")) do
        for ref in line:gmatch("|([^|%s]+)|") do
          if not tags[ref] then
            table.insert(missing, ref)
          end
        end
      end
      h.eq({}, missing)
    end,
  },
  {
    "the README, the help file and CI state the minimum versions of the code",
    function()
      local support = require("kiln.support")
      local nvim = ("%d.%d"):format(support.nvim[1], support.nvim[2])
      local git = ("%d.%d"):format(support.git[1], support.git[2])
      local wrong = {}
      for _, file in ipairs({ { "README.md" }, { "doc", "kiln.txt" } }) do
        local text = read(unpack(file))
        for _, want in ipairs({ { "Neovim", nvim }, { "git", git } }) do
          local found = text:match(want[1] .. " (%d+%.%d+) or newer")
          if found ~= want[2] then
            table.insert(wrong, ("%s: %s %s"):format(file[#file], want[1], tostring(found)))
          end
        end
      end
      local ci = read(".github", "workflows", "ci.yml"):match("MIN_GIT: (%S+)")
      if ci ~= table.concat(support.git, ".") then
        table.insert(wrong, "ci.yml: MIN_GIT " .. tostring(ci))
      end
      h.eq({}, wrong)
    end,
  },
  {
    "the keys in the table of the README are default keys",
    function()
      local known = {}
      for _, keys in pairs(require("kiln.config").default_mappings) do
        for lhs in pairs(keys) do
          known[lhs] = true
        end
      end
      local unknown = {}
      for line in read("README.md"):gmatch("[^\n]+") do
        local cell = line:match("^| (`[^|]+) |")
        for key in (cell or ""):gmatch("`([^`]+)`") do
          if not known[key] then
            table.insert(unknown, key)
          end
        end
      end
      h.eq({}, unknown)
    end,
  },
}
