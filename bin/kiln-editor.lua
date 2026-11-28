-- Editor helper that git runs as its editor: commit messages, rebase todo
-- lists and any file a command of `:Kiln git` asks to edit.
-- Runs as `nvim --headless --clean -l kiln-editor.lua <file>` and hands the
-- file to the Neovim instance that started git, then waits for an exit code.
local addr = os.getenv("KILN_SERVER")
local session = os.getenv("KILN_SESSION")
local path = _G.arg[1]
if not addr or not session or not path then
  io.stderr:write("kiln-editor: missing KILN_SERVER, KILN_SESSION or file argument\n")
  os.exit(1)
end

local mode = (addr:match("^[^/\\]+:%d+$") and "tcp") or "pipe"
local ok, chan = pcall(vim.fn.sockconnect, mode, addr, { rpc = true })
if not ok or chan == 0 then
  io.stderr:write("kiln-editor: cannot connect to " .. addr .. "\n")
  os.exit(1)
end

local function call(fn, ...)
  return vim.rpcrequest(
    chan,
    "nvim_exec_lua",
    ("return require('kiln.editor').%s(...)"):format(fn),
    { ... }
  )
end

local attached_ok, attached = pcall(call, "helper_attach", session, vim.fn.fnamemodify(path, ":p"))
if not attached_ok or attached ~= true then
  os.exit(1)
end

while true do
  local poll_ok, code = pcall(call, "helper_poll", session)
  if not poll_ok then
    os.exit(1) -- the parent went away
  end
  if type(code) == "number" then
    os.exit(code)
  end
  vim.wait(50)
end
