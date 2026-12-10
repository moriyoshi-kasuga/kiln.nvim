-- Window helpers and highlight groups.
local config = require("kiln.config")

local M = {}

local HL = {
  KilnSection = "Title",
  KilnHeaderLabel = "Label",
  KilnRefLocal = "Identifier",
  KilnRefHead = "Function",
  KilnRefRemote = "Constant",
  KilnRefTag = "String",
  KilnHash = "Identifier",
  KilnFileStatus = "Type",
  KilnFile = "Normal",
  KilnInfo = "Comment",
  KilnMetaLabel = "Label",
  KilnHunkHeader = "Function",
  KilnDiffAdd = "Added",
  KilnDiffDelete = "Removed",
  KilnDiffContext = "Normal",
  KilnHelpKey = "Special",
  KilnOutputCommand = "Title",
  KilnOperation = "WarningMsg",
  KilnOutputError = "ErrorMsg",
}

---Mix two 0xRRGGBB colors; `alpha` is the weight of `fg`.
---@param fg integer
---@param bg integer
---@param alpha number
---@return integer
function M.blend(fg, bg, alpha)
  local out = 0
  for shift = 16, 0, -8 do
    local a = bit.band(bit.rshift(fg, shift), 0xff)
    local b = bit.band(bit.rshift(bg, shift), 0xff)
    out = out + bit.lshift(math.floor(a * alpha + b * (1 - alpha) + 0.5), shift)
  end
  return out
end

---Backgrounds for changed lines and words, derived from the colorscheme's
---Added / Removed colors so they work with any scheme. Falls back to the
---Diff* groups when there are no GUI colors to blend.
local function diff_backgrounds()
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local base = normal.bg or (vim.o.background == "light" and 0xffffff or 0x000000)
  local specs = {
    { "KilnDiffAddLine", "Added", 0.15, "DiffAdd" },
    { "KilnDiffDeleteLine", "Removed", 0.15, "DiffDelete" },
    { "KilnDiffAddWord", "Added", 0.35, "DiffText" },
    { "KilnDiffDeleteWord", "Removed", 0.35, "DiffText" },
  }
  for _, sp in ipairs(specs) do
    local color = vim.api.nvim_get_hl(0, { name = sp[2], link = false }).fg
    if color then
      vim.api.nvim_set_hl(0, sp[1], { bg = M.blend(color, base, sp[3]), default = true })
    else
      vim.api.nvim_set_hl(0, sp[1], { link = sp[4], default = true })
    end
  end
end

-- The groups of hashes in the blame, by the first six digits, made as they
-- are first drawn.
local hash_groups = {} ---@type table<string, true>

---The colors of the hash of a commit, as fugitive picks them: the digits of
---the hash in pairs, each the first digit then 15 minus it, toned down, for
---GUI colors; a color of the 6x6x6 cube of 256 colors otherwise.
---@param six string the first six digits of the hash
---@return integer fg, integer ctermfg
function M.hash_colors(six)
  local d = {}
  for i = 1, 6 do
    d[i] = tonumber(six:sub(i, i), 16)
  end
  local fg = 0
  for i = 1, 5, 2 do
    local byte = d[i] * 16 + (15 - d[i])
    fg = fg * 256 + math.floor(byte * 3 / 4) + 32
  end
  local function level(x)
    return math.floor((x + 1) / 3)
  end
  local cterm = 16 + level(d[1]) * 36 + level(d[3]) * 6 + level(d[5])
  -- Not quite black or white, which would not show on a dark or light background.
  if cterm == 16 then
    cterm = 235
  elseif cterm == 231 then
    cterm = 255
  end
  return fg, cterm
end

---@param six string
local function define_hash_group(six)
  local fg, cterm = M.hash_colors(six)
  vim.api.nvim_set_hl(0, "KilnBlameHash" .. six, { fg = fg, ctermfg = cterm, default = true })
end

---The highlight group of the hash `hash` in the blame, with a color of its
---own (KilnBlameHash and the first six digits).
---@param hash string
---@return string
function M.hash_group(hash)
  local six = hash:sub(1, 6):lower()
  if not hash_groups[six] then
    hash_groups[six] = true
    define_hash_group(six)
  end
  return "KilnBlameHash" .. six
end

function M.setup_highlights()
  for group, link in pairs(HL) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
  diff_backgrounds()
  -- A new colorscheme cleared them.
  for six in pairs(hash_groups) do
    define_hash_group(six)
  end
end

---@return integer win
local function open_float(buf)
  local o = config.options.window.float
  local width = math.floor(vim.o.columns * o.width)
  local height = math.floor((vim.o.lines - vim.o.cmdheight) * o.height)
  return vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    border = o.border,
    style = "minimal",
  })
end

local SKIPPED_BUFTYPES = { help = true, quickfix = true, terminal = true, prompt = true }
local SKIPPED_FILETYPES = { gitcommit = true, gitrebase = true }

---Whether `win` is a window to work in, which "previous" may take over: not
---a float, the preview window, a window fixed to its buffer or width such as
---a file tree, a view, a message git asks for, help, quickfix, or a scratch
---buffer other than the files and output kiln shows.
---@param win integer
---@return boolean
local function usable(win)
  if win == 0 or not vim.api.nvim_win_is_valid(win) or M.is_float(win) then
    return false
  end
  if vim.wo[win].previewwindow or vim.wo[win].winfixbuf or vim.wo[win].winfixwidth then
    return false
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  local bt = vim.bo[buf].buftype
  return not (
    SKIPPED_BUFTYPES[bt]
    or (bt == "nofile" and not vim.startswith(vim.api.nvim_buf_get_name(buf), "kiln://"))
    or SKIPPED_FILETYPES[ft]
    or vim.startswith(ft, "kiln")
  )
end

---The window "previous" shows a buffer in: `base`, else a window other than
---the current one, the previous window or the first usable one of the tab
---page, in that order.
---@param base? integer
---@return integer?
local function previous_win(base)
  local cur = vim.api.nvim_get_current_win()
  local prev = vim.fn.winnr("#")
  local candidates = { base or 0, prev > 0 and vim.fn.win_getid(prev) or 0 }
  vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
  for _, win in ipairs(candidates) do
    if
      (win == base or win ~= cur)
      and usable(win)
      and vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage()
    then
      return win
    end
  end
end

---Show `buf` in a window opened according to `kind`. Also returns the buffer
---the window showed before, when it was not opened for `buf`.
---@param buf integer
---@param kind kiln.Kind
---@param base? integer the window "previous" tries first
---@return integer win
---@return integer? replaced
function M.open_buf(buf, kind, base)
  if kind == "float" then
    return open_float(buf)
  elseif kind == "previous" then
    local win = previous_win(base)
    if not win then
      vim.cmd("belowright split")
      win = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_buf(win, buf)
      return win
    end
    local replaced = vim.api.nvim_win_get_buf(win)
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_buf(win, buf)
    return win, replaced
  elseif kind == "tab" then
    vim.cmd("tab split")
  elseif kind == "split" then
    vim.cmd("split")
  elseif kind == "vsplit" then
    vim.cmd("vsplit")
  elseif kind ~= "replace" then
    error("kiln: unknown kind " .. tostring(kind))
  end
  local win = vim.api.nvim_get_current_win()
  local replaced = kind == "replace" and vim.api.nvim_win_get_buf(win) or nil
  vim.api.nvim_win_set_buf(win, buf)
  return win, replaced
end

---@class kiln.Back
---@field win? integer the window `buf` was opened in over another buffer
---@field buf? integer the buffer it replaced there
---@field tab? integer the tab page it was opened from with "tab"

---Whether another window than a floating one is open, in any tab page: the
---one that is not cannot be closed while it is the last.
---@return boolean
local function other_windows()
  local n = 0
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative == "" then
      n = n + 1
    end
  end
  return n > 1
end

---Close the windows that show `buf`. The window it was opened in with
---"replace" shows the buffer it replaced again; the last window shows an
---empty buffer instead of failing to close. When the tab page it was opened
---in with "tab" closes, the tab page it was opened from comes back, not the
---one next to it.
---@param buf integer
---@param back? kiln.Back
function M.close_buf(buf, back)
  back = back or {}
  local cur_tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local prev = win == back.win and back.buf
    if prev and prev ~= buf and vim.api.nvim_buf_is_valid(prev) then
      vim.api.nvim_win_set_buf(win, prev)
    elseif other_windows() then
      vim.api.nvim_win_close(win, false)
    else
      vim.api.nvim_win_call(win, function()
        vim.cmd("enew")
      end)
    end
  end
  if
    back.tab
    and not vim.api.nvim_tabpage_is_valid(cur_tab)
    and vim.api.nvim_tabpage_is_valid(back.tab)
  then
    vim.api.nvim_set_current_tabpage(back.tab)
  end
end

---Close the windows that show `buf` as :quit does: the last window quits
---Neovim, or fails as :quit fails. When the tab page it was opened in with
---"tab" closes, `tab`, the tab page it was opened from, comes back, not the
---one next to it.
---@param buf integer
---@param tab? integer
function M.quit_buf(buf, tab)
  local cur_tab = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if other_windows() then
      vim.api.nvim_win_close(win, false)
    else
      vim.api.nvim_set_current_win(win)
      vim.cmd("quit")
    end
  end
  if tab and not vim.api.nvim_tabpage_is_valid(cur_tab) and vim.api.nvim_tabpage_is_valid(tab) then
    vim.api.nvim_set_current_tabpage(tab)
  end
end

---Name `buf` `name`, taking over a buffer left over with that name: a view
---unloaded by :bdelete, or an empty buffer a restored session made. `buf`
---takes its windows. Only for names no live buffer of kiln holds.
---@param buf integer
---@param name string
function M.take_name(buf, name)
  for _, old in ipairs(vim.api.nvim_list_bufs()) do
    if old ~= buf and vim.api.nvim_buf_get_name(old) == name then
      for _, win in ipairs(vim.fn.win_findbuf(old)) do
        vim.api.nvim_win_set_buf(win, buf)
      end
      vim.api.nvim_buf_delete(old, { force = true })
    end
  end
  vim.api.nvim_buf_set_name(buf, name)
end

---The name of the buffer that shows `path` as it is in `label`, such as a
---commit or the index, in the repository at `root`. The root keeps apart
---the same file of two repositories, as fugitive's names do.
---@param root string
---@param label string
---@param path string
---@return string
function M.show_name(root, label, path)
  return ("kiln://show/%s//%s:%s"):format(root, label, path)
end

---The buffer named exactly `name`, if any. Unlike vim.fn.bufnr(), a name
---that only contains `name`, or matches it as a file pattern, is not taken.
---@param name string
---@return integer?
function M.buf_named(name)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf) == name then
      return buf
    end
  end
end

---Focus a window showing `buf`, searching every tab. Returns false if none.
---@param buf integer
---@return boolean
function M.focus_buf(buf)
  local wins = vim.fn.win_findbuf(buf)
  if #wins == 0 then
    return false
  end
  vim.api.nvim_set_current_win(wins[1])
  return true
end

---@param win integer
---@return boolean
function M.is_float(win)
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

---Open a file (or an existing buffer) in a window of `kind`, `open_file.kind` by default.
---When the view sits in a float, the float is closed and the window it was
---opened from is used as the base: "previous" tries it first, the other kinds
---split it.
---@param target { path?: string, buf?: integer, lnum?: integer }
---@param from_win? integer window that was current before the view opened
---@param kind? kiln.Kind
function M.open_target(target, from_win, kind)
  kind = kind or config.options.open_file.kind
  local cur = vim.api.nvim_get_current_win()
  if M.is_float(cur) then
    vim.api.nvim_win_close(cur, false)
  end
  if from_win and not vim.api.nvim_win_is_valid(from_win) then
    from_win = nil
  end
  if from_win and kind ~= "previous" then
    vim.api.nvim_set_current_win(from_win)
  end
  local buf = target.buf
  if not buf then
    buf = vim.fn.bufadd(target.path)
    vim.bo[buf].buflisted = true
  end
  local win = M.open_buf(buf, kind, from_win)
  if target.lnum then
    local last = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(target.lnum, last)), 0 })
    vim.cmd("normal! zz")
  end
end

---Show lines of text in a scratch float that closes with q or <Esc>.
---@param title string
---@param lines string[]
---@param highlights? { [1]: integer, [2]: integer, [3]: integer, [4]: string }[] row, col_start, col_end, group (0-based)
function M.show_float(title, lines, highlights)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  local ns = vim.api.nvim_create_namespace("kiln.float")
  for _, h in ipairs(highlights or {}) do
    vim.api.nvim_buf_set_extmark(buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
  local width = 20
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l) + 2)
  end
  width = math.min(width, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 6)
  vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    border = config.options.window.float.border,
    style = "minimal",
    title = " " .. title .. " ",
  })
  for _, key in ipairs({ "q", "gq", "<Esc>" }) do
    vim.keymap.set("n", key, "<Cmd>close<CR>", { buffer = buf, nowait = true })
  end
end

local REF_HL = {
  head = "KilnRefHead",
  branch = "KilnRefLocal",
  remote = "KilnRefRemote",
  tag = "KilnRefTag",
}

---Chunks showing refs as `(HEAD -> main, origin/main, tag: v1)` followed by a
---space, or nothing when there are none.
---@param refs kiln.Ref[]
---@return kiln.TextChunk[]
function M.ref_chunks(refs)
  if #refs == 0 then
    return {}
  end
  local chunks = { { "(" } }
  for i, r in ipairs(refs) do
    if i > 1 then
      table.insert(chunks, { ", " })
    end
    local text = r.name
    if r.kind == "tag" then
      text = "tag: " .. text
    elseif r.kind == "head" and r.name ~= "HEAD" then
      text = "HEAD -> " .. text
    end
    table.insert(chunks, { text, REF_HL[r.kind] })
  end
  table.insert(chunks, { ") " })
  return chunks
end

---How a message names `action`: the key the user has for it in `view` (see
---config.key_for), or `command` where no key runs it, by default the name of
---the action. Without `view`, the keys of the view in the current buffer,
---where the user presses the key the message names.
---@param action string
---@param command? string
---@param view? "status"|"log"|"branch"|"diff"
---@return string
function M.key(action, command, view)
  if not view then
    local name = vim.bo.filetype:match("^kiln(%l+)$")
    view = name and config.default_mappings[name] and name or nil
  end
  return config.key_for(action, view) or command or ("the %s action"):format(action)
end

---Say `msg` on one line: with the default 'cmdheight', a message of several
---lines asks to press Enter, and takes some of the keys pressed next.
---@param msg string
---@param level? integer
function M.notify(msg, level)
  msg = vim.trim(msg):gsub("\n+", "; ")
  vim.notify("kiln: " .. msg, level or vim.log.levels.INFO)
end

---Ask `msg` before a key throws something away, unless `confirm_discard` is
---off (docs/adr/0003-data-safety.md).
---@param msg string
---@return boolean yes
function M.confirm_discard(msg)
  if not config.options.confirm_discard then
    return true
  end
  return vim.fn.confirm(msg, "&Yes\n&No", 2) == 1
end

return M
