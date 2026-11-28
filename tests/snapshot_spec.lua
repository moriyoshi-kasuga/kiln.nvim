-- What each view draws, compared with tests/snapshots/. See docs/testing.md.
local h = require("helpers")
local views = require("views")

local cases = {}
for _, s in ipairs(views.scenarios) do
  table.insert(cases, {
    s.name .. " view",
    function()
      local dir = h.fixture()
      s.run(dir)
      h.snapshot(s.name, h.dump())
    end,
  })
end
return cases
