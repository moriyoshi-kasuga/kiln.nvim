local h = require("helpers")
local health = require("kiln.health")

return {
  {
    "health names the tag and the commit of a checkout",
    function()
      local dir = h.repo("echo a > f && git add f && git commit -qm c0")
      h.eq(vim.trim(h.sh(dir, "git rev-parse --short HEAD")), health.version(dir))
      h.sh(dir, "git tag v0.1.0 && echo b > f && git commit -qam c1")
      local version = health.version(dir) --[[@as string]]
      assert(version:match("^v0%.1%.0%-1%-g%x+$"), version)
      h.sh(dir, "echo c > f")
      assert(version .. "-dirty" == health.version(dir), health.version(dir))
    end,
  },
  {
    "health gives no version outside a checkout of kiln's own",
    function()
      local dir = h.repo("mkdir -p sub && echo a > sub/f && git add sub && git commit -qm c0")
      h.eq(nil, health.version(dir .. "/sub"))
      local plain = vim.fn.tempname()
      vim.fn.mkdir(plain, "p")
      h.eq(nil, health.version(plain))
    end,
  },
}
