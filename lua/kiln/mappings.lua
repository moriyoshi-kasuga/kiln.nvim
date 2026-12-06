local config = require("kiln.config")

local M = {}

---@param action kiln.Action
---@return fun(ctx: kiln.Ctx)?
local function resolve(action)
  if type(action) == "function" then
    return action
  end
  local fn = require("kiln.actions")[action]
  if not fn then
    vim.notify(("kiln: unknown action %q"):format(action), vim.log.levels.WARN)
  end
  return fn
end

-- Actions that never wait for a stale view.
local IMMEDIATE = { close = true, help = true, stop = true }

-- Actions that only move the cursor. In visual mode they move it as the
-- motions of Vim do, from the cursor, and the selection extends to it.
local MOTIONS = {
  next_hunk = true,
  prev_hunk = true,
  next_file = true,
  prev_file = true,
  next_section = true,
  prev_section = true,
}

-- How long a key waits for a stale view before acting on what it shows.
local WAIT_MS = 3000
local POLL_MS = 15

---Call `fn` once `ready()` holds, or after WAIT_MS anyway.
---@param ready fun(): boolean
---@param fn fun()
local function when_ready(ready, fn)
  if ready() then
    fn()
    return
  end
  local waited = 0
  local release = require("kiln.pending").hold()
  local timer = assert(vim.uv.new_timer())
  timer:start(POLL_MS, POLL_MS, function()
    waited = waited + POLL_MS
    vim.schedule(function()
      if timer:is_closing() or not (ready() or waited >= WAIT_MS) then
        return
      end
      timer:stop()
      timer:close()
      -- After `fn`, so that what it starts is counted first.
      local ok, err = pcall(fn)
      release()
      if not ok then
        error(err, 0)
      end
    end)
  end)
end

---Attach the configured mappings for `view` to `buf`.
---
---While `ready` returns false, the view does not show the repository as it is
---yet (an operation runs, or its result is being drawn). A key pressed again
---on the line of the previous key, still drawn as it was (`line_id` tells),
---then waits and acts on the cursor line once the view is drawn: the cursor
---follows a moved commit, so `rj` then `rk` work on the same commit. Other
---keys act on what the view shows, as always; a commit rewritten meanwhile is
---refused as no longer in the history.
---@param buf integer
---@param view kiln.ViewName
---@param make_ctx fun(mode: "n"|"v", l1: integer, l2: integer): kiln.Ctx
---@param ready? fun(): boolean
---@param line_id? fun(lnum: integer): string? identity of what a line shows
function M.attach(buf, view, make_ctx, ready, line_id)
  vim.b[buf].kiln_view = view
  local last_id ---@type string?
  line_id = line_id or function() end
  for _, m in pairs(config.options.mappings[view] or {}) do
    local desc = "kiln: " .. M.describe(m)
    local opts = { buffer = buf, nowait = true, desc = desc }
    local wait = ready and not IMMEDIATE[m.action] and ready or function()
      return true
    end
    if vim.list_contains(m.modes, "n") then
      vim.keymap.set("n", m.lhs, function()
        local register = vim.v.register
        local count = vim.v.count
        local id = line_id(vim.fn.line("."))
        local again = id ~= nil and id == last_id
        last_id = id
        when_ready(again and wait or function()
          return true
        end, function()
          if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_get_current_buf() ~= buf then
            return
          end
          local fn = resolve(m.action)
          local lnum = vim.fn.line(".")
          last_id = line_id(lnum)
          if fn then
            local ctx = make_ctx("n", lnum, lnum)
            ctx._register = register
            ctx._count = count
            fn(ctx)
          end
        end)
      end, opts)
    end
    if vim.list_contains(m.modes, "x") then
      vim.keymap.set("x", m.lhs, function()
        local a, b = vim.fn.line("v"), vim.fn.line(".")
        last_id = line_id(b)
        local fn = resolve(m.action)
        if not fn then
          return
        elseif MOTIONS[m.action] then
          -- Still in visual mode: moving the cursor extends the selection.
          local ctx = make_ctx("n", b, b)
          ctx._count = vim.v.count
          fn(ctx)
          return
        end
        vim.cmd("normal! \27")
        fn(make_ctx("v", math.min(a, b), math.max(a, b)))
      end, opts)
    end
  end
end

---What a mapping does: its own description, the one of its built-in action,
---or the name of the action.
---@param m kiln.Mapping
---@return string
function M.describe(m)
  if m.desc then
    return m.desc
  elseif type(m.action) == "function" then
    return "<function>"
  end
  return require("kiln.descriptions")[m.action] or m.action --[[@as string]]
end

-- The actions of the Move group, in the order `g?` lists them.
local MOVE_ORDER = {
  "expand",
  "collapse",
  "toggle",
  "next_hunk",
  "prev_hunk",
  "next_file",
  "prev_file",
  "next_section",
  "prev_section",
  "next_section_end",
  "prev_section_end",
  "next_expand",
  "jump_untracked",
  "jump_unstaged",
  "jump_staged",
  "jump_unpushed",
  "jump_unpulled",
  "search_counterpart",
  "search_counterpart_back",
}
local MOVE = {}
for i, a in ipairs(MOVE_ORDER) do
  MOVE[a] = i
end

-- Groups in the order `g?` shows them; `match` takes the normalized lhs and
-- the mapping.
local GROUPS = {
  {
    title = "Move",
    match = function(_, m)
      return MOVE[m.action] ~= nil
    end,
  },
  {
    title = "Open",
    -- Wherever the user put them, the keys that open the file under the cursor.
    match = function(_, m)
      return m.action == "open"
        or (type(m.action) == "string" and vim.startswith(m.action, "open_"))
    end,
  },
  {
    title = "Views",
    match = function(k)
      return k:match("^g.$") ~= nil
    end,
  },
  { title = "Copy (y)", prefix = "y" },
  { title = "Diff (d)", prefix = "d" },
  { title = "Commit (c)", prefix = "c" },
  { title = "Rewrite history (r)", prefix = "r" },
  { title = "Branches (o)", prefix = "o" },
  { title = "Remotes (p)", prefix = "p" },
  { title = "Stash (Z)", prefix = "Z" },
}

---@class kiln.HelpLine
---@field lhs string
---@field desc string
---@field modes string "nx", "n" or "x"
---@field order? integer place of a Move key

---The effective mappings of `view`, grouped by area. The keys of the view
---itself (keys of no area) come first, as the ones used most there, such as
---`s` in the status view, and the keys that close, help or stop come last.
---Within a group, the keys of Move follow what they do and the others are
---sorted by key.
---@param view kiln.ViewName
---@return { title: string, mappings: kiln.HelpLine[] }[]
function M.groups(view)
  local own = { title = "This view", mappings = {} }
  local out = { own }
  for _, g in ipairs(GROUPS) do
    table.insert(out, { title = g.title, mappings = {} })
  end
  local general = { title = "General", mappings = {} }
  table.insert(out, general)
  for key, m in pairs(config.options.mappings[view] or {}) do
    local line = {
      lhs = m.lhs,
      desc = M.describe(m),
      modes = table.concat(m.modes, ""),
      order = MOVE[m.action],
    }
    local target = own
    if IMMEDIATE[m.action] then
      target = general
    else
      for i, g in ipairs(GROUPS) do
        local hit
        if g.prefix then
          hit = #key >= 2 and key:sub(1, 1) == g.prefix
        else
          hit = g.match(key, m)
        end
        if hit then
          target = out[i + 1]
          break
        end
      end
    end
    table.insert(target.mappings, line)
  end
  return vim.tbl_filter(function(g)
    table.sort(g.mappings, function(a, b)
      if a.order and b.order and a.order ~= b.order then
        return a.order < b.order
      end
      -- An uppercase key right after its lowercase one: on before oN.
      local la, lb = a.lhs:lower(), b.lhs:lower()
      if la ~= lb then
        return la < lb
      end
      return a.lhs > b.lhs
    end)
    return #g.mappings > 0
  end, out)
end

return M
