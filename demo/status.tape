# Stage a hunk and the lines of a hunk from the status view, and commit.

Output .tmp/demo/status.gif
Source dev/demo-setup.tape
Type 'demo +"Kiln kind=replace"'
Enter
Sleep 1.5s
Show

Sleep 1s

# Show the hunks of tally.lua, the second unstaged file.
Type "2gU"
Sleep 800ms
Type "i"
Sleep 1.5s

# Stage the first hunk.
Type "s"
Sleep 1.5s

# Stage the two lines of the last hunk that read Windows line endings, not
# the debug print. zz brings the whole hunk into view, so that the debug
# print left out of the selection shows.
Type "]c"
Sleep 800ms
Type "zz"
Sleep 800ms
Type "4j"
Sleep 500ms
Type "Vj"
Sleep 800ms
Type "s"
Sleep 1.5s

# Commit what is staged.
Type "cc"
Sleep 1.5s
Type "iRead Windows line endings"
Sleep 300ms
Escape
Sleep 500ms
Type ":wq"
Sleep 300ms
Enter
Sleep 3s
