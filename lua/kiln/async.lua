-- Minimal coroutine helpers so that git calls can be written sequentially.
local M = {}

local steppers = setmetatable({}, { __mode = "k" })

local function report(err)
  vim.schedule(function()
    vim.notify("kiln: " .. tostring(err), vim.log.levels.ERROR)
  end)
end

---Run `fn` inside a new coroutine. `on_done(ok, err)` is called when it finishes.
---@param fn fun()
---@param on_done? fun(ok: boolean, err?: any)
function M.run(fn, on_done)
  local co = coroutine.create(fn)
  local function step(...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then
      report(debug.traceback(co, err))
      if on_done then
        on_done(false, err)
      end
      return
    end
    if coroutine.status(co) == "dead" and on_done then
      on_done(true)
    end
  end
  steppers[co] = step
  step()
end

---Suspend the running coroutine until `start` calls its callback.
---The coroutine is always resumed on the main loop (never in a fast event).
---@param start fun(cb: fun(...))
---@return any ...
function M.await(start)
  local co = coroutine.running()
  local step = co and steppers[co]
  assert(step, "kiln.async.await called outside of kiln.async.run")
  start(function(...)
    local n, args = select("#", ...), { ... }
    vim.schedule(function()
      step(unpack(args, 1, n))
    end)
  end)
  return coroutine.yield()
end

return M
