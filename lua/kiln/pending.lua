-- Counts the work kiln has started and not finished: git processes it runs
-- without blocking, and keys waiting for a view to be drawn. The tests wait
-- for it to be 0 before they read the state of git.
local M = {}

local count = 0

---Count one piece of work until the returned function is called.
---@return fun() done
function M.hold()
  count = count + 1
  local done = false
  return function()
    if not done then
      done = true
      count = count - 1
    end
  end
end

---How much work is not finished.
---@return integer
function M.count()
  return count
end

return M
