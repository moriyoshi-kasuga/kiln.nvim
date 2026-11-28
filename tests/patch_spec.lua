local parse = require("kiln.parse")
local patch = require("kiln.patch")
local h = require("helpers")

local function hunk(header, lines)
  local hk = parse.hunk_header(header)
  hk.lines = lines
  return hk
end

return {
  {
    "a patch that creates a file starts from /dev/null",
    function()
      local hk = hunk("@@ -0,0 +1,3 @@", { "+a", "+b", "+c" })
      local text = patch.build("n", { { hunk = hk, selected = { [2] = true } } }, false, "100644")
      h.eq(
        "diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1,1 @@\n+b\n",
        text
      )
    end,
  },
  {
    "stage selected lines only",
    function()
      local hk = hunk("@@ -1,3 +1,3 @@", { " a", "-b", "-c", "+B", "+C", " d" })
      -- select "-b" and "+B"
      local lines = patch.filter_hunk(hk, { [2] = true, [4] = true }, false)
      h.eq({ " a", "-b", " c", "+B", " d" }, lines)
      local text = patch.build("f", { { hunk = hk, selected = { [2] = true, [4] = true } } }, false)
      h.eq("diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,4 +1,4 @@\n a\n-b\n c\n+B\n d\n", text)
    end,
  },
  {
    "unstage selected lines keeps the new side",
    function()
      local hk = hunk("@@ -1,3 +1,3 @@", { " a", "-b", "-c", "+B", "+C", " d" })
      local lines = patch.filter_hunk(hk, { [2] = true, [4] = true }, true)
      h.eq({ " a", "-b", "+B", " C", " d" }, lines)
    end,
  },
  {
    "later hunks get their start shifted",
    function()
      local h1 = hunk("@@ -1,2 +1,3 @@", { " a", "+x", " b" })
      local h2 = hunk("@@ -10,2 +11,3 @@", { " j", "+y", " k" })
      local text = patch.build("f", { { hunk = h1 }, { hunk = h2 } }, false)
      h.eq(
        "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,2 +1,3 @@\n a\n+x\n b\n@@ -10,2 +11,3 @@\n j\n+y\n k\n",
        text
      )
      -- Only the second hunk: its new start must not include the first hunk's growth.
      text = patch.build("f", { { hunk = h2 } }, false)
      h.eq("diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -10,2 +10,3 @@\n j\n+y\n k\n", text)
    end,
  },
  {
    "no newline marker follows its line",
    function()
      local hk = hunk(
        "@@ -1,2 +1,2 @@",
        { " a", "-b", "\\ No newline at end of file", "+c", "\\ No newline at end of file" }
      )
      -- Stage only the removal: "+c" and its marker go away.
      h.eq(
        { " a", "-b", "\\ No newline at end of file" },
        patch.filter_hunk(hk, { [2] = true }, false)
      )
      -- Stage only the addition: "-b" becomes context but is followed by "+c".
      local lines, err = patch.filter_hunk(hk, { [4] = true }, false)
      h.eq(nil, lines)
      assert(err and err:find("newline"))
    end,
  },
  {
    "paths are quoted in the headers the way git quotes them",
    function()
      local hk = hunk("@@ -1,1 +1,1 @@", { "-a", "+b" })
      local text = patch.build('t\tab "q" \\ é', { { hunk = hk } }, false)
      local q = '"%s/t\\tab \\"q\\" \\\\ é"'
      h.eq(
        ("diff --git %s %s\n--- %s\n+++ %s\n@@ -1,1 +1,1 @@\n-a\n+b\n"):format(
          q:format("a"),
          q:format("b"),
          q:format("a"),
          q:format("b")
        ),
        text
      )
      local lines = vim.split(patch.build("n\1\127", { { hunk = hk } }, false, "100644"), "\n")
      h.eq('diff --git "a/n\\001\\177" "b/n\\001\\177"', lines[1])
      h.eq({ "--- /dev/null", '+++ "b/n\\001\\177"' }, { lines[3], lines[4] })
      -- Names git does not quote stay as they are, spaces and non-ASCII included.
      text = patch.build("sp ace é", { { hunk = hk } }, false)
      h.eq("diff --git a/sp ace é b/sp ace é", vim.split(text, "\n")[1])
    end,
  },
  {
    "nothing selected",
    function()
      local hk = hunk("@@ -1,2 +1,2 @@", { " a", "-b", "+c" })
      local text, err = patch.build("f", { { hunk = hk, selected = { [1] = true } } }, false)
      h.eq(nil, text)
      h.eq("nothing selected", err)
    end,
  },
}
