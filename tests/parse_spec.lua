local parse = require("kiln.parse")
local h = require("helpers")

return {
  {
    "status porcelain v2",
    function()
      local out = table.concat({
        "# branch.oid 1234567890abcdef",
        "# branch.head main",
        "# branch.upstream origin/main",
        "# branch.ab +1 -2",
        "1 .M N... 100644 100644 100644 aaa aaa a file.txt",
        "2 R. N... 100644 100644 100644 bbb bbb R100 new name.txt",
        "old name.txt",
        "u UU N... 100644 100644 100644 100644 c1 c2 c3 conflict.txt",
        "? notes.txt",
        "",
      }, "\0")
      local st = parse.status(out)
      h.eq("main", st.head)
      h.eq("origin/main", st.upstream)
      h.eq({ 1, 2 }, { st.ahead, st.behind })
      h.eq(4, #st.entries)
      h.eq({
        type = "ordinary",
        xy = ".M",
        path = "a file.txt",
        submodule = false,
        index_oid = "aaa",
      }, st.entries[1])
      h.eq("new name.txt", st.entries[2].path)
      h.eq("bbb", st.entries[2].index_oid)
      h.eq("old name.txt", st.entries[2].orig_path)
      h.eq("unmerged", st.entries[3].type)
      h.eq("notes.txt", st.entries[4].path)
    end,
  },
  {
    "status of an unborn branch",
    function()
      local st = parse.status("# branch.oid (initial)\0# branch.head main\0")
      h.eq(nil, st.oid)
      h.eq("main", st.head)
    end,
  },
  {
    "unified diff",
    function()
      local out = table.concat({
        "diff --git a/a b c.txt b/a b c.txt",
        "index 1111111..2222222 100644",
        "--- a/a b c.txt",
        "+++ b/a b c.txt",
        "@@ -1,2 +1,3 @@ ctx",
        " one",
        "+two",
        " three",
        "\\ No newline at end of file",
        "diff --git a/bin b/bin",
        "index 3333333..4444444 100644",
        "Binary files a/bin and b/bin differ",
        "diff --git a/x b/x",
        "old mode 100644",
        "new mode 100755",
        "diff --git a/old b/new",
        "similarity index 90%",
        "rename from old",
        "rename to new",
        "index 5555555..6666666 100644",
        "--- a/old",
        "+++ b/new",
        "@@ -1 +1 @@",
        "-a",
        "+b",
        "",
      }, "\n")
      local files = parse.diff(out)
      h.eq(4, #files)
      h.eq("a b c.txt", files[1].path)
      h.eq("1111111", files[1].old_blob)
      h.eq({ 1, 2, 1, 3 }, {
        files[1].hunks[1].old_start,
        files[1].hunks[1].old_count,
        files[1].hunks[1].new_start,
        files[1].hunks[1].new_count,
      })
      h.eq(4, #files[1].hunks[1].lines)
      h.eq(true, files[2].binary)
      h.eq({ "100644", "100755", 0 }, { files[3].old_mode, files[3].new_mode, #files[3].hunks })
      h.eq({ true, "old", "new" }, { files[4].rename, files[4].old_path, files[4].path })
      h.eq({ 1, 1, 1, 1 }, {
        files[4].hunks[1].old_start,
        files[4].hunks[1].old_count,
        files[4].hunks[1].new_start,
        files[4].hunks[1].new_count,
      })
    end,
  },
  {
    "a type change is one file with the hunks of both sides",
    function()
      local files = parse.diff(table.concat({
        "diff --git a/tc b/tc",
        "deleted file mode 100644",
        "index 01e79c32a8c99c557f0757da7cb6d65b3414466d..0000000000000000000000000000000000000000",
        "--- a/tc",
        "+++ /dev/null",
        "@@ -1,2 +0,0 @@",
        "-1",
        "-2",
        "diff --git a/tc b/tc",
        "new file mode 120000",
        "index 0000000000000000000000000000000000000000..237406bc4a0ba2758ec3032a070a0329bf29f0e4",
        "--- /dev/null",
        "+++ b/tc",
        "@@ -0,0 +1 @@",
        "+reg",
        "\\ No newline at end of file",
        "diff --git a/z b/z",
        "deleted file mode 100644",
        "index 01e79c32a8c99c557f0757da7cb6d65b3414466d..0000000000000000000000000000000000000000",
        "--- a/z",
        "+++ /dev/null",
        "@@ -1,2 +0,0 @@",
        "-1",
        "-2",
        "",
      }, "\n"))
      h.eq(2, #files)
      local tc = files[1]
      h.eq({ "tc", "tc", true, false, false }, {
        tc.path,
        tc.old_path,
        tc.typechange,
        tc.deleted,
        tc.new_file,
      })
      h.eq({ "100644", "120000" }, { tc.old_mode, tc.new_mode })
      h.eq({ "01e79c32", "237406bc" }, { tc.old_blob:sub(1, 8), tc.new_blob:sub(1, 8) })
      h.eq({ { "-1", "-2" }, { "+reg", "\\ No newline at end of file" } }, {
        tc.hunks[1].lines,
        tc.hunks[2].lines,
      })
      h.eq({ "z", true }, { files[2].path, files[2].deleted })
      h.eq(false, files[2].typechange)
    end,
  },
  {
    "quoted paths",
    function()
      h.eq("a\tb", parse.unquote('"a\\tb"'))
      h.eq("日本", parse.unquote('"\\346\\227\\245\\346\\234\\254"'))
      h.eq("plain", parse.unquote("plain"))
    end,
  },
  {
    "an escaped backslash before digits is not an octal escape",
    function()
      h.eq("\\123", parse.unquote('"\\\\123"'))
      h.eq('a\\"b\\', parse.unquote('"a\\\\\\"b\\\\"'))
      h.eq("\\\n", parse.unquote('"\\\\\\n"'))
    end,
  },
  {
    "unquote undoes quote for any bytes",
    function()
      h.eq("plain é", parse.quote("plain é"))
      h.eq('"a\\tb\\\\\\"\\001"', parse.quote('a\tb\\"\1'))
      math.randomseed(os.time())
      local pool = { "a", " ", "\t", "\n", "\r", '"', "\\", "1", "0", "\1", "\127", "é", "\255" }
      for _ = 1, 500 do
        local t = {}
        for _ = 1, math.random(1, 8) do
          table.insert(t, pool[math.random(#pool)])
        end
        local s = table.concat(t)
        h.eq(s, parse.unquote(parse.quote(s)), vim.inspect(s))
      end
    end,
  },
  {
    "paths with spaces lose the tab git puts after them",
    function()
      local files = parse.diff(table.concat({
        "diff --git a/sp ace.txt b/sp ace.txt",
        "index 7898192..422c2b7 100644",
        "--- a/sp ace.txt\t",
        "+++ b/sp ace.txt\t",
        "@@ -1 +1,2 @@",
        " a",
        "+b",
        "",
      }, "\n"))
      h.eq("sp ace.txt", files[1].path)
      h.eq("sp ace.txt", files[1].old_path)
      h.eq(1, #files[1].hunks)
    end,
  },
  {
    "refs of a decoration",
    function()
      h.eq(
        {
          { name = "main", kind = "head" },
          { name = "v1", kind = "tag" },
          { name = "origin/main", kind = "remote" },
          { name = "feat", kind = "branch" },
        },
        parse.refs(
          "HEAD -> refs/heads/main, tag: refs/tags/v1, refs/remotes/origin/main, refs/heads/feat"
        )
      )
      h.eq(
        { { name = "HEAD", kind = "head" }, { name = "main", kind = "branch" } },
        parse.refs("HEAD, refs/heads/main")
      )
      h.eq({}, parse.refs(""))
    end,
  },
  {
    "log and show output",
    function()
      local log = parse.log(
        "h1\0s1\0subject one\0me\0d1\0r1\0HEAD -> refs/heads/main\0"
          .. "\nh2\0s2\0subject two\0me\0d2\0r2\0\0"
      )
      h.eq({ "h1", "h2" }, { log[1].hash, log[2].hash })
      h.eq("subject two", log[2].subject)
      h.eq({ { name = "main", kind = "head" } }, log[1].refs)
      h.eq({}, log[2].refs)
      local show = parse.show(
        "A <a@x>\0d1\0C <c@x>\0d2\0subject\n\nbody line\n\0\nM\0file.txt\0R100\0old\0new\0"
      )
      h.eq({ "body line" }, show.body)
      h.eq({
        { status = "M", path = "file.txt" },
        { status = "R", old_path = "old", path = "new" },
      }, show.files)
    end,
  },
  {
    "maps a line of the old side of a diff to the new side",
    function()
      local function hunk(os, oc, ns, nc)
        return { old_start = os, old_count = oc, new_start = ns, new_count = nc }
      end
      -- Two lines inserted after 2, lines 5 and 6 replaced by one, line 9 deleted.
      local hunks = { hunk(2, 0, 3, 2), hunk(5, 2, 7, 1), hunk(9, 1, 9, 0) }
      local map = require("kiln.parse").map_lnum
      h.eq(1, map(hunks, 1))
      h.eq(2, map(hunks, 2))
      h.eq(5, map(hunks, 3))
      h.eq(7, map(hunks, 5))
      h.eq(7, map(hunks, 6))
      h.eq(8, map(hunks, 7))
      h.eq(10, map(hunks, 9))
      h.eq(10, map(hunks, 10))
    end,
  },
  {
    "the names a file had, from the log that follows it",
    function()
      local a, b, c, d = ("a"):rep(40), ("b"):rep(40), ("c"):rep(40), ("d"):rep(40)
      h.eq(
        { [a] = "new", [b] = "t\tq", [c] = "old name" },
        require("kiln.parse").log_names(table.concat({
          ('\0%s\n\nR087\t"t\\tq"\tnew\n'):format(a),
          ('\0%s\n\nM\t"t\\tq"\n'):format(b),
          ("\0%s\n\nA\told name\n"):format(c),
          -- A merge tells no name.
          ("\0%s\n"):format(d),
        }))
      )
      h.eq({}, require("kiln.parse").log_names(""))
    end,
  },
  {
    "maps a range of lines of the new side of a diff to the old side",
    function()
      local function hunk(os, oc, ns, nc)
        return { old_start = os, old_count = oc, new_start = ns, new_count = nc }
      end
      -- Two lines inserted after 2, lines 5 and 6 replaced by one, line 9 deleted.
      local hunks = { hunk(2, 0, 3, 2), hunk(5, 2, 7, 1), hunk(9, 1, 9, 0) }
      local function range(first, last)
        return { require("kiln.parse").old_range(hunks, first, last) }
      end
      h.eq({ 1, 2 }, range(1, 2))
      h.eq({}, range(3, 4))
      h.eq({ 2, 2 }, range(2, 3))
      h.eq({ 3, 6 }, range(4, 7))
      h.eq({ 5, 6 }, range(7, 7))
      h.eq({ 7, 8 }, range(8, 9))
      h.eq({ 8, 10 }, range(9, 10))
      h.eq({ 10, 10 }, range(10, 10))
      h.eq({ 1, 15 }, range(1, 15))
      h.eq({ 4, 9 }, { require("kiln.parse").old_range({}, 4, 9) })
    end,
  },
  {
    "the commits a rewrite replaced",
    function()
      local a, b, c = ("a"):rep(40), ("b"):rep(40), ("c"):rep(40)
      -- A fixup folded into a commit maps to the same commit as it, more
      -- after the pair is allowed, and an unchanged commit is left out.
      h.eq(
        { [a] = c, [b] = c },
        parse.rewritten(("%s %s\n%s %s extra\n%s %s\n"):format(a, c, b, c, c, c))
      )
      h.eq({}, parse.rewritten(""))
      local sha256 = ("d"):rep(64)
      h.eq({ [sha256] = ("e"):rep(64) }, parse.rewritten(sha256 .. " " .. ("e"):rep(64)))
      -- One line of another form and nothing is used.
      h.eq(nil, parse.rewritten(("%s %s\nsomething else\n"):format(a, c)))
      h.eq(nil, parse.rewritten(a .. " " .. ("e"):rep(64)))
      h.eq(nil, parse.rewritten(a .. " abc"))
      h.eq(nil, parse.rewritten(a .. " " .. c .. "x"))
    end,
  },
}
