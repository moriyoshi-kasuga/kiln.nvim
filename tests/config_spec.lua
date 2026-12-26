local config = require("kiln.config")
local h = require("helpers")

return {
  {
    "mapping keys are normalized and later tables win",
    function()
      local m = config.merge_mappings({ ["<CR>"] = "open", ["s"] = "stage" }, { ["<cr>"] = false })
      h.eq(nil, m[vim.keycode("<CR>")])
      h.eq("stage", m["s"].action)
      h.eq({ "n", "x" }, m["s"].modes)
    end,
  },
  {
    "mapping specs can limit modes",
    function()
      local m = config.merge_mappings({
        ["a"] = { "stage", mode = "n" },
        ["b"] = { "unstage", mode = { "v" }, desc = "unstage lines" },
      })
      h.eq({ "n" }, m["a"].modes)
      h.eq({ "x" }, m["b"].modes)
      h.eq("unstage lines", m["b"].desc)
    end,
  },
  {
    "common mappings go to the four views, under their own",
    function()
      config.setup({
        mappings = {
          common = { ["gq"] = false, ["Q"] = "close", ["s"] = "help" },
          log = { ["Q"] = false },
        },
      })
      local m = config.options.mappings
      for _, view in ipairs({ "status", "log", "branch", "diff" }) do
        h.eq(nil, m[view]["gq"], view)
      end
      h.eq("close", m.status["Q"].action)
      h.eq(nil, m.log["Q"])
      -- common wins over the defaults of a view, as any user mapping does.
      h.eq("help", m.status["s"].action)
      h.eq({}, config.warnings)
      config.setup({})
    end,
  },
  {
    "mappings are only set in the requested modes",
    function()
      config.setup({ mappings = { status = { ["S"] = { "stage", mode = "n" } } } })
      local buf = vim.api.nvim_create_buf(false, true)
      require("kiln.mappings").attach(buf, "status", function() end)
      local function has(mode)
        for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
          if km.lhs == "S" then
            return true
          end
        end
        return false
      end
      h.eq({ true, false }, { has("n"), has("x") })
      config.setup({})
    end,
  },
  {
    "shared keys mean the same in every view, and the views do not open themselves",
    function()
      local d = config.default_mappings
      for _, view in ipairs({ "status", "log", "branch", "diff" }) do
        for _, lhs in ipairs({
          "ca",
          "cs",
          "ri",
          "rr",
          "Zz",
          "oo",
          "om",
          "or",
          "pp",
          "go",
          "cc",
          "gL",
          "R",
        }) do
          assert(d[view][lhs], view .. " lacks " .. lhs)
        end
      end
      h.eq("next_section", d.status["]]"])
      -- The branch view is the only one of its kind; a log or a diff opens
      -- others.
      h.eq(nil, d.branch["gb"])
      h.eq({ "log_view", "diff_view", "diff_view_to_head" }, {
        d.log["gl"],
        d.diff["gd"],
        d.diff["gD"],
      })
      -- gs goes to the Staged section in the status view, as in fugitive.
      h.eq("jump_staged", d.status["gs"][1])
      h.eq("status_view", d.diff["gs"])
      h.eq("output", d.log["go"][1])
    end,
  },
  {
    "setup warns about unknown options, views and actions, and ignores them",
    function()
      local warned = {}
      local orig = vim.notify
      vim.notify = function(m)
        table.insert(warned, m)
      end
      config.setup({
        nope = 1,
        status = { max_files = 7, typo = true },
        window = { float = { border = { "+", "-", "+", "|", "+", "-", "+", "|" } } },
        log = { kind = "float" },
        rewrite = { confirm_pushed = false },
        mappings = {
          log = {
            S = "instant_fixup",
            M = { "rebase_move_down", mode = "n" },
            Q = "no_such_action",
          },
          nowhere = {},
        },
      })
      vim.notify = orig
      h.eq(1, #warned)
      table.sort(config.warnings)
      h.eq({
        'mappings.log["Q"]: unknown action no_such_action',
        "unknown option nope",
        "unknown option rewrite",
        "unknown option status.typo",
        "unknown view in mappings: nowhere",
      }, config.warnings)
      h.eq(7, config.options.status.max_files)
      h.eq("float", config.options.log.kind)
      h.eq("+", config.options.window.float.border[1])
      local m = config.options.mappings.log
      h.eq("instant_fixup", m.S.action)
      h.eq({ "rebase_move_down", { "n" } }, { m.M.action, m.M.modes })
      h.eq(nil, m.Q)
      config.setup({})
      h.eq({}, config.warnings)
    end,
  },
  {
    "setup warns about values of the wrong type and unknown kinds, and ignores them",
    function()
      local orig = vim.notify
      vim.notify = function() end
      config.setup({
        kind = "floating",
        status = false,
        confirm_discard = "no",
        log = { kind = false, page_size = "50" },
        commit = { kind = false },
        view_switch = { kind = "nope" },
        open_file = { kind = false },
        output = { kind = "bottom" },
      })
      vim.notify = orig
      table.sort(config.warnings)
      h.eq({
        'confirm_discard: expected a boolean, got "no"',
        'kind: unknown kind "floating"; one of tab, split, vsplit, replace, float, previous',
        'log.page_size: expected a number, got "50"',
        "open_file.kind: unknown kind false; one of tab, split, vsplit, replace, float, previous",
        'output.kind: unknown kind "bottom"; one of tab, split, vsplit, replace, float, previous, or false',
        "status: expected a table, got false",
        'view_switch.kind: unknown kind "nope"; one of tab, split, vsplit, replace, float, previous, or false',
      }, config.warnings)
      h.eq("split", config.options.kind)
      h.eq(true, config.options.confirm_discard)
      h.eq(false, config.options.log.kind)
      h.eq(false, config.options.commit.kind)
      h.eq("replace", config.options.view_switch.kind)
      h.eq("previous", config.options.open_file.kind)
      h.eq("split", config.options.output.kind)
      config.setup({})
      h.eq("split", config.options.commit.kind)
      config.setup({})
    end,
  },
  {
    "the keys of a conflict add to their defaults, take ours or theirs, and go with default_mappings",
    function()
      local orig = vim.notify
      vim.notify = function() end
      config.setup({
        conflict = {
          mappings = {
            ["<leader>co"] = "ours",
            ["X"] = { "theirs", mode = "x", desc = "Theirs" },
            ["Y"] = "stage",
            ["Z"] = function() end,
          },
        },
      })
      vim.notify = orig
      table.sort(config.warnings)
      h.eq({
        'conflict.mappings["Y"]: expected one of "ours", "theirs", "next_conflict", "prev_conflict", or false, got "stage"',
        'conflict.mappings["Z"]: expected one of "ours", "theirs", "next_conflict", "prev_conflict", or false, got <function 1>',
      }, config.warnings)
      local m = config.options.conflict.mappings
      local keys = vim.tbl_map(function(k)
        return { m[k].lhs, m[k].action, m[k].modes }
      end, vim.tbl_keys(m))
      table.sort(keys, function(a, b)
        return a[1] < b[1]
      end)
      h.eq({
        { "<leader>co", "ours", { "n", "x" } },
        { "X", "theirs", { "x" } },
        { "[x", "prev_conflict", { "n" } },
        { "]x", "next_conflict", { "n" } },
        { "d2o", "ours", { "n" } },
        { "d3o", "theirs", { "n" } },
      }, keys)
      h.eq("Theirs", m.X.desc)
      -- Not keys of a view: common does not reach them.
      config.setup({ mappings = { common = { ["d2o"] = "close" } } })
      h.eq("ours", config.options.conflict.mappings.d2o.action)
      config.setup({ default_mappings = false })
      h.eq({}, config.options.conflict.mappings)
      config.setup({})
    end,
  },
  {
    "setup warns about mappings that are not valid, and ignores them",
    function()
      local orig = vim.notify
      vim.notify = function() end
      config.setup({
        mappings = {
          status = { ["S"] = 42, ["T"] = { "stage", mode = "i" }, ["W"] = { "stage", desc = 1 } },
          log = false,
          branch = { ["S"] = { "stage", mode = { "n", "v" } } },
        },
      })
      table.sort(config.warnings)
      h.eq({
        "mappings.log: expected a table, got false",
        'mappings.status["S"]: expected an action name, a function, false or a table, got 42',
        'mappings.status["T"]: unknown mode "i"; one of "n", "v", "x"',
        'mappings.status["W"]: desc: expected a string, got 1',
      }, config.warnings)
      local m = config.options.mappings
      h.eq({ nil, nil, nil }, { m.status["S"], m.status["T"], m.status["W"] })
      h.eq("unstage", m.log["u"].action)
      h.eq({ "n", "x" }, m.branch["S"].modes)
      config.setup({ mappings = "nope" })
      h.eq({ 'mappings: expected a table, got "nope"' }, config.warnings)
      vim.notify = orig
      config.setup({})
    end,
  },
  {
    "every action has a description and every description an action",
    function()
      local actions, descriptions = require("kiln.actions"), require("kiln.descriptions")
      local function keys(t)
        local out = vim.tbl_keys(t)
        table.sort(out)
        return out
      end
      h.eq(keys(actions), keys(descriptions))
    end,
  },
  {
    "g? lists an uppercase second key right after its lowercase key",
    function()
      require("kiln.config").setup({})
      local order = {}
      for _, g in ipairs(require("kiln.mappings").groups("status")) do
        for i, m in ipairs(g.mappings) do
          order[m.lhs] = { g.title, i }
        end
      end
      for _, pair in ipairs({ { "on", "oN" }, { "oo", "oO" }, { "rb", "rB" }, { "yc", "yC" } }) do
        local low, up = order[pair[1]], order[pair[2]]
        h.eq(low[1], up[1], pair[2])
        h.eq(low[2] + 1, up[2], pair[2])
      end
    end,
  },
}
