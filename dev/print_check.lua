-- Print the problems lua-language-server wrote to a check.json file, one per line.
local path = assert(_G.arg[1], "usage: nvim -l dev/print_check.lua check.json")
local report = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
local root = vim.uv.cwd() .. "/"
for uri, problems in vim.spairs(report) do
  local file = vim.uri_to_fname(uri):gsub("^" .. vim.pesc(root), "")
  for _, p in ipairs(problems) do
    io.stdout:write(
      ("%s:%d:%d: %s (%s)\n"):format(
        file,
        p.range.start.line + 1,
        p.range.start.character + 1,
        (p.message:gsub("\n.*", "")),
        p.code
      )
    )
  end
end
