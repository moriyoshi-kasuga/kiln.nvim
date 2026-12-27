local M = {}

---@alias kiln.Kind "tab"|"split"|"vsplit"|"replace"|"float"|"previous"
---@alias kiln.Action string|fun(ctx: kiln.Ctx)
---@alias kiln.MappingSpec kiln.Action|false|{ [1]: kiln.Action, mode?: string|string[], desc?: string }
---@alias kiln.ConflictAction "ours"|"theirs"|"next_conflict"|"prev_conflict"
---@alias kiln.ConflictMappingSpec kiln.ConflictAction|false|{ [1]: kiln.ConflictAction, mode?: string|string[], desc?: string }

M.KINDS = { "tab", "split", "vsplit", "replace", "float", "previous" }

---@alias kiln.KindOrFalse kiln.Kind|false false uses `kind`, or for view_switch the kind of the view

-- The options of setup(), every one of them optional. See :help kiln-config.
---@class kiln.Config
---@field kind? kiln.Kind
---@field confirm_discard? boolean
---@field status? { kind?: kiln.KindOrFalse, max_files?: integer }
---@field commit? { kind?: kiln.KindOrFalse }
---@field log? { kind?: kiln.KindOrFalse, page_size?: integer }
---@field branch? { kind?: kiln.KindOrFalse }
---@field stash? { ask_message?: boolean }
---@field output? { kind?: kiln.KindOrFalse }
---@field view_switch? { kind?: kiln.KindOrFalse }
---@field diff? { kind?: kiln.KindOrFalse, syntax?: boolean, word_diff?: boolean, max_highlight_lines?: integer }
---@field open_file? { kind?: kiln.Kind }
---@field window? { float?: { width?: number, height?: number, border?: string|string[] } }
---@field conflict? { mappings?: table<string, kiln.ConflictMappingSpec> }
---@field default_mappings? boolean
---@field mappings? table<"common"|"status"|"log"|"branch"|"diff"|"blame", table<string, kiln.MappingSpec>>

-- The kind options that take false for a fallback; the others need a kind.
local FALLBACK_KINDS = {
  ["status.kind"] = true,
  ["commit.kind"] = true,
  ["log.kind"] = true,
  ["branch.kind"] = true,
  ["output.kind"] = true,
  ["view_switch.kind"] = true,
  ["diff.kind"] = true,
}

M.defaults = {
  kind = "split",
  -- Ask before the keys that throw something away (:h kiln-config-confirm_discard).
  confirm_discard = true,
  status = {
    -- Window kind of the status view; false uses `kind`.
    kind = false,
    -- Files listed per section at most; the rest is counted. s, u and x on a
    -- section heading still act on every file of the section.
    max_files = 500,
  },
  commit = { kind = "split" },
  log = { kind = false, page_size = 200 },
  branch = { kind = false },
  -- Ask for a message before stashing; an empty one keeps git's.
  stash = { ask_message = false },
  -- Window kind of :Kiln output and go; false uses `kind`.
  output = { kind = "split" },
  -- How gs, gl, gb, gd and gD open another view; false uses the kind of that view.
  view_switch = { kind = "replace" },
  diff = {
    -- Window kind of the diff view; false uses `kind`.
    kind = false,
    -- Color hunk contents with the treesitter highlights of the file's language.
    syntax = true,
    -- Emphasize the changed words within a changed line.
    word_diff = true,
    -- Hunks longer than this are neither syntax highlighted nor word diffed.
    max_highlight_lines = 500,
  },
  open_file = { kind = "previous" },
  conflict = {
    -- Keys in the file between the sides of a conflict. d2o and d3o take the
    -- hunk under the cursor from ours or theirs, as in fugitive: the number
    -- is the stage of the side. ]x and [x move between the conflicts, as in
    -- git-conflict.nvim, with a key of each hand: ]c and [c move between the
    -- changes of the diff, and ]d and [d between diagnostics. Normal mode
    -- only, so that d in visual mode does not wait for a second key.
    mappings = {
      ["d2o"] = { "ours", mode = "n" },
      ["d3o"] = { "theirs", mode = "n" },
      ["]x"] = { "next_conflict", mode = "n" },
      ["[x"] = { "prev_conflict", mode = "n" },
    },
  },
  window = {
    -- Fractions of the editor size. `border` is unset, so 'winborder' applies.
    float = { width = 0.8, height = 0.8 },
  },
  default_mappings = true,
  mappings = {
    -- Keys of status, log, branch, diff and blame at once; those of a view win.
    common = {},
    status = {},
    log = {},
    branch = {},
    diff = {},
    blame = {},
  },
}

-- Keys that mean the same in every view: moving around, the commit under the
-- cursor, the operation in progress, stashes, branches, remotes and the other
-- views. The views add their own keys on top.
--
-- Commands are grouped under one prefix per area: c makes commits, r rewrites
-- history, o checks out and manages branches, p talks to remotes and Z
-- stashes. Within a group the second key follows the same rules: d drops or
-- deletes, x is the destructive variant, and the doubled key is the most used
-- command of the group. An uppercase second key runs the same command
-- without looking at the cursor: on HEAD or the current branch, or picking
-- the branch, as gL stands next to gl. a and i are left alone because they
-- start the text objects of visual mode, and o is normal mode only because
-- visual mode uses it to move to the other end of the selection.
local common = {
  [">"] = "expand",
  ["<"] = "collapse",
  -- = as in fugitive: <Tab> would take CTRL-I, which most terminals send.
  ["="] = "toggle",
  ["]c"] = "next_hunk",
  ["[c"] = "prev_hunk",
  -- ]m and ]/ as in fugitive ("m" and "/" appear in file names).
  ["]m"] = "next_file",
  ["[m"] = "prev_file",
  ["]/"] = "next_file",
  ["[/"] = "prev_file",
  ["]]"] = "next_section",
  ["[["] = "prev_section",
  ["]["] = { "next_section_end", mode = "n" },
  ["[]"] = { "prev_section_end", mode = "n" },
  -- Normal mode only: i starts the text objects of visual mode.
  ["i"] = { "next_expand", mode = "n" },
  ["*"] = { "search_counterpart", mode = "n" },
  ["#"] = { "search_counterpart_back", mode = "n" },
  ["<CR>"] = "open",
  -- Not gf, which opens the path under the cursor in Vim.
  ["<S-CR>"] = "open_worktree",
  ["gs"] = "status_view",
  ["gl"] = "log_view",
  ["gL"] = "log_view_head",
  ["gb"] = "branch_view",
  ["gd"] = "diff_view",
  ["gD"] = "diff_view_to_head",
  ["go"] = { "output", mode = "n" },
  -- The other way round than in fugitive: uppercase does not look at the
  -- cursor.
  ["gi"] = "ignore",
  ["gI"] = { "ignore_edit", mode = "n" },
  -- ga as git annotate: gb is the branch view. The ga of Vim, which shows
  -- the code of a character, has little use in a view.
  ["ga"] = { "blame", mode = "n" },
  -- Normal mode only, so that y in visual mode does not wait for a second key.
  ["yc"] = { "yank_rev", mode = "n" },
  ["yC"] = { "yank_rev_head", mode = "n" },
  ["yp"] = { "yank_path", mode = "n" },
  ["dv"] = { "diff_split", mode = "n" },
  ["cc"] = { "commit", mode = "n" },
  ["cv"] = { "commit_verbose", mode = "n" },
  ["ca"] = { "amend", mode = "n" },
  -- ce and cw as in fugitive: amend HEAD keeping its message, reword it.
  ["ce"] = { "amend_no_edit", mode = "n" },
  ["cw"] = { "reword_head", mode = "n" },
  -- cf and cs make a commit to fold later, as in fugitive; ci and cq fold
  -- the staged changes in now, as cf then rf and cs then rq would.
  ["cf"] = { "commit_fixup", mode = "n" },
  ["cs"] = { "commit_squash", mode = "n" },
  ["ci"] = { "instant_fixup", mode = "n" },
  ["cq"] = { "instant_squash", mode = "n" },
  ["cp"] = "cherry_pick",
  ["cr"] = "revert",
  ["ri"] = { "rebase_interactive", mode = "n" },
  ["ru"] = { "rebase_upstream", mode = "n" },
  ["rp"] = { "rebase_push", mode = "n" },
  -- The second key is the command of the todo list: reword, drop, fixup,
  -- squash (q, as s skips); rm and re as in fugitive.
  ["rw"] = { "rebase_reword", mode = "n" },
  ["rm"] = { "rebase_edit", mode = "n" },
  ["re"] = { "rebase_edit_todo", mode = "n" },
  ["rd"] = "rebase_drop",
  ["rf"] = "rebase_fixup",
  ["rq"] = "rebase_squash",
  ["rj"] = "rebase_move_down",
  ["rk"] = "rebase_move_up",
  ["rb"] = { "rebase", mode = "n" },
  ["rB"] = { "rebase_pick", mode = "n" },
  ["rx"] = { "reset", mode = "n" },
  ["rr"] = { "continue", mode = "n" },
  ["rs"] = { "skip", mode = "n" },
  ["ra"] = { "abort", mode = "n" },
  ["oo"] = { "switch_branch", mode = "n" },
  ["oO"] = { "switch_branch_pick", mode = "n" },
  ["on"] = { "create_branch", mode = "n" },
  ["oN"] = { "create_branch_head", mode = "n" },
  ["oc"] = { "checkout_commit", mode = "n" },
  ["om"] = { "merge", mode = "n" },
  ["oM"] = { "merge_pick", mode = "n" },
  ["or"] = { "rename_branch", mode = "n" },
  ["oR"] = { "rename_branch_current", mode = "n" },
  ["od"] = { "delete_branch", mode = "n" },
  ["oD"] = { "delete_branch_pick", mode = "n" },
  ["of"] = { "fast_forward", mode = "n" },
  ["oF"] = { "fast_forward_current", mode = "n" },
  ["ou"] = { "set_upstream", mode = "n" },
  ["oU"] = { "set_upstream_current", mode = "n" },
  ["pf"] = { "fetch", mode = "n" },
  ["pl"] = { "pull", mode = "n" },
  ["pp"] = { "push", mode = "n" },
  ["pP"] = { "push_current", mode = "n" },
  ["px"] = { "push_force", mode = "n" },
  ["pX"] = { "push_force_current", mode = "n" },
  ["<C-c>"] = { "stop", mode = "n" },
  -- Views refresh by themselves; R is for the changes they cannot see, such
  -- as files written by another program while Neovim keeps the focus.
  ["R"] = { "refresh", mode = "n" },
  ["Zz"] = { "stash", mode = "n" },
  ["Zu"] = { "stash_include_untracked", mode = "n" },
  ["Zw"] = { "stash_keep_index", mode = "n" },
  ["Zs"] = { "stash_staged", mode = "n" },
  ["Za"] = "stash_apply",
  ["Zp"] = "stash_pop",
  ["Zd"] = "stash_drop",
  -- As in fugitive: . repeats no change in a buffer that cannot be changed.
  ["."] = "git_cmdline",
  ["g?"] = "help",
  -- Not q, which records macros; gq as in fugitive.
  ["gq"] = "close",
}

---@param own table<string, kiln.MappingSpec|false> keys of one view; false leaves a common key out
---@return table<string, kiln.MappingSpec>
local function with_common(own)
  local out = vim.deepcopy(common) ---@type table<string, kiln.MappingSpec>
  for lhs, spec in pairs(own) do
    out[lhs] = spec or nil
  end
  return out
end

M.default_mappings = {
  status = with_common({
    ["s"] = "stage",
    ["u"] = "unstage",
    ["x"] = "discard",
    -- The sections of the status, as in fugitive; gs opens the status view
    -- from the other views.
    ["gu"] = { "jump_untracked", mode = "n" },
    ["gU"] = { "jump_unstaged", mode = "n" },
    ["gs"] = { "jump_staged", mode = "n" },
    ["gp"] = { "jump_unpushed", mode = "n" },
    ["gP"] = { "jump_unpulled", mode = "n" },
  }),
  log = with_common({
    ["u"] = "unstage",
    ["x"] = "discard",
    ["g/"] = { "log_search", mode = "n" },
  }),
  branch = with_common({
    ["u"] = "unstage",
    ["x"] = "discard",
    ["gb"] = false,
  }),
  diff = with_common({
    ["u"] = "unstage",
    ["x"] = "discard",
  }),
  -- A line of the blame is a commit line, and the lines of one commit in a
  -- row are a hunk, which ]c and [c move between. The keys that expand, fold
  -- or move between files and sections have nothing to act on, and are left
  -- to Vim, as ga is, the file being blamed already. - blames again as in
  -- fugitive, where users try it first; k moves up instead of the motion it
  -- takes.
  blame = with_common({
    ["-"] = { "reblame", mode = "n" },
    ["ga"] = false,
    [">"] = false,
    ["<"] = false,
    ["="] = false,
    ["]m"] = false,
    ["[m"] = false,
    ["]/"] = false,
    ["[/"] = false,
    ["]]"] = false,
    ["[["] = false,
    ["]["] = false,
    ["[]"] = false,
    ["i"] = false,
    ["*"] = false,
    ["#"] = false,
  }),
}

M.options = vim.deepcopy(M.defaults)

-- The warnings of the last setup(), also reported by :checkhealth kiln.
---@type string[]
M.warnings = {}

---Drop the options in `opts` (a copy, changed in place) that `defaults` does
---not have or whose value is of another type, and say so in `warnings`.
---@param opts table
---@param defaults table
---@param prefix string
---@param warnings string[]
local function check_options(opts, defaults, prefix, warnings)
  for key, value in pairs(opts) do
    local path = prefix .. tostring(key)
    local default = defaults[key]
    if path == "window.float.border" then
      -- Unset by default, and anything nvim_open_win() takes, a list of
      -- characters included.
    elseif default == nil then
      table.insert(warnings, "unknown option " .. path)
      opts[key] = nil
    elseif key == "kind" then
      local fallback = FALLBACK_KINDS[path]
      if not vim.list_contains(M.KINDS, value) and not (value == false and fallback) then
        table.insert(
          warnings,
          ("%s: unknown kind %s; one of %s%s"):format(
            path,
            vim.inspect(value),
            table.concat(M.KINDS, ", "),
            fallback and ", or false" or ""
          )
        )
        opts[key] = nil
      end
    elseif type(value) ~= type(default) then
      table.insert(
        warnings,
        ("%s: expected a %s, got %s"):format(path, type(default), vim.inspect(value))
      )
      opts[key] = nil
    elseif type(default) == "table" then
      check_options(value, default, path .. ".", warnings)
    end
  end
end

---What is wrong with the mapping `spec`, if anything.
---@param spec any
---@param names? string[] the action names it may take, instead of those of the views
---@return string?
local function check_spec(spec, names)
  if spec == false then
    return nil
  end
  local action = spec
  if type(spec) == "table" then
    action = spec[1]
    local modes = type(spec.mode) == "table" and spec.mode or { spec.mode }
    for _, m in ipairs(modes) do
      if not vim.list_contains({ "n", "v", "x" }, m) then
        return ('unknown mode %s; one of "n", "v", "x"'):format(vim.inspect(m))
      end
    end
    if spec.desc ~= nil and type(spec.desc) ~= "string" then
      return "desc: expected a string, got " .. vim.inspect(spec.desc)
    end
  end
  if names then
    if not vim.list_contains(names, action) then
      return ("expected one of %s, or false, got %s"):format(
        table.concat(
          vim.tbl_map(function(n)
            return ("%q"):format(n)
          end, names),
          ", "
        ),
        vim.inspect(spec)
      )
    end
  elseif type(action) == "string" then
    if not require("kiln.descriptions")[action] then
      return "unknown action " .. action
    end
  elseif type(action) ~= "function" then
    return "expected an action name, a function, false or a table, got " .. vim.inspect(spec)
  end
end

---Drop the user's mappings for unknown views and the mappings that are not
---valid, and say so in `warnings`.
---@param mappings table changed in place
---@param warnings string[]
local function check_mappings(mappings, warnings)
  for view, tbl in pairs(mappings) do
    if view ~= "common" and not M.default_mappings[view] then
      table.insert(warnings, "unknown view in mappings: " .. tostring(view))
      mappings[view] = nil
    elseif type(tbl) ~= "table" then
      table.insert(
        warnings,
        ("mappings.%s: expected a table, got %s"):format(view, vim.inspect(tbl))
      )
      mappings[view] = nil
    else
      for lhs, spec in pairs(tbl) do
        local err = type(lhs) ~= "string" and "expected a key sequence" or check_spec(spec)
        if err then
          table.insert(warnings, ("mappings.%s[%s]: %s"):format(view, vim.inspect(lhs), err))
          tbl[lhs] = nil
        end
      end
    end
  end
end

-- The actions of the keys in the file between the sides of a conflict.
M.CONFLICT_ACTIONS = { "ours", "theirs", "next_conflict", "prev_conflict" }

---Take the mappings of the conflict out of `opts`, keeping those that are
---valid, and say what is not in `warnings`.
---@param opts table changed in place
---@param warnings string[]
---@return table<string, kiln.ConflictMappingSpec>
local function take_conflict_mappings(opts, warnings)
  local conflict = opts.conflict
  if type(conflict) ~= "table" or conflict.mappings == nil then
    return {}
  end
  local tbl = conflict.mappings
  conflict.mappings = nil
  if type(tbl) ~= "table" then
    table.insert(warnings, "conflict.mappings: expected a table, got " .. vim.inspect(tbl))
    return {}
  end
  for lhs, spec in pairs(tbl) do
    local err = type(lhs) ~= "string" and "expected a key sequence"
      or check_spec(spec, M.CONFLICT_ACTIONS)
    if err then
      table.insert(warnings, ("conflict.mappings[%s]: %s"):format(vim.inspect(lhs), err))
      tbl[lhs] = nil
    end
  end
  return tbl
end

---@param opts? kiln.Config
function M.setup(opts)
  opts = vim.deepcopy(opts or {})
  local warnings = {}
  local conflict_mappings = take_conflict_mappings(opts, warnings)
  -- Mappings are merged per key later (keys need normalizing), so keep them out of deep_extend.
  local user_mappings = opts.mappings or {}
  opts.mappings = nil
  if type(user_mappings) ~= "table" then
    table.insert(warnings, "mappings: expected a table, got " .. vim.inspect(user_mappings))
    user_mappings = {}
  end
  check_options(opts, M.defaults, "", warnings)
  check_mappings(user_mappings, warnings)
  M.warnings = warnings
  if #warnings > 0 then
    vim.notify("kiln: setup:\n" .. table.concat(warnings, "\n"), vim.log.levels.WARN)
  end
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  M.options.conflict.mappings = M.merge_mappings(
    M.options.default_mappings and M.defaults.conflict.mappings or {},
    conflict_mappings
  )
  M.options.mappings = {}
  for view, defaults in pairs(M.default_mappings) do
    M.options.mappings[view] = M.merge_mappings(
      M.options.default_mappings and defaults or {},
      user_mappings.common or {},
      user_mappings[view] or {}
    )
  end
end

---Normalize a key sequence so that "<CR>" and "<cr>" compare equal.
---@param lhs string
---@return string
function M.normalize_key(lhs)
  return vim.keycode(lhs)
end

---@class kiln.Mapping
---@field lhs string as written by the user
---@field action kiln.Action|false
---@field modes ("n"|"x")[]
---@field desc? string

---@param lhs string
---@param spec kiln.MappingSpec
---@return kiln.Mapping
function M.parse_mapping(lhs, spec)
  local action, modes, desc = spec, { "n", "x" }, nil
  if type(spec) == "table" then
    action, desc = spec[1], spec.desc
    if spec.mode then
      modes = {}
      local list = spec.mode
      if type(list) ~= "table" then
        list = { list }
      end
      for _, m in ipairs(list) do
        -- "v" is accepted as a friendlier name for visual mode.
        table.insert(modes, m == "v" and "x" or m)
      end
    end
  end
  return { lhs = lhs, action = action, modes = modes, desc = desc }
end

---Merge mapping tables key by key. Later tables win; `false` removes a key.
---@param ... table<string, kiln.MappingSpec>
---@return table<string, kiln.Mapping> keyed by normalized lhs
function M.merge_mappings(...)
  local merged = {}
  for _, tbl in ipairs({ ... }) do
    for lhs, spec in pairs(tbl) do
      merged[M.normalize_key(lhs)] = M.parse_mapping(lhs, spec)
    end
  end
  for key, m in pairs(merged) do
    if m.action == false then
      merged[key] = nil
    end
  end
  return merged
end

---The shortest key that runs `action` in normal mode in `view`, by default
---the status view, which has the keys common to all views, or nil when none
---does.
---@param action string
---@param view? "status"|"log"|"branch"|"diff"|"blame"
---@return string?
function M.key_for(action, view)
  local best
  for _, m in pairs(M.options.mappings[view or "status"] or {}) do
    if
      type(m) == "table"
      and m.action == action
      and vim.list_contains(m.modes, "n")
      and (not best or #m.lhs < #best or (#m.lhs == #best and m.lhs < best))
    then
      best = m.lhs
    end
  end
  return best
end

---@param view "status"|"log"|"branch"|"diff"|"commit"|"output"
---@return kiln.Kind
function M.kind_for(view)
  return M.options[view].kind or M.options.kind
end

-- Before setup(), the default keys of the conflict, as setup() leaves them.
M.options.conflict.mappings = M.merge_mappings(M.defaults.conflict.mappings)

return M
