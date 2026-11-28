# While editing tally.lua: stage a hunk and some lines from the status view,
# remove a debug print in the file below it, and commit.
# Recorded by `mise run demo`, which sets KILN_ROOT and KILN_DEMO_REPO.

Set Shell bash
Set FontSize 16
Set Width 1400
Set Height 900
Set Padding 16
Set TypingSpeed 60ms
Set Theme "Catppuccin Mocha"

Hide
Type 'cd "$KILN_DEMO_REPO" && clear && nvim --clean -u "$KILN_ROOT/dev/init.lua" tally.lua'
Enter
Sleep 1s
Show

Sleep 1s
Type ":Kiln"
Sleep 300ms
Enter
Sleep 1.5s

# Go to tally.lua, the second unstaged file, and show its first hunk.
Type "2gU"
Sleep 800ms
Type "i"
Sleep 1.5s

# Stage the hunk.
Type "s"
Sleep 1.5s

# The cursor is on the next hunk. Stage the two lines of the last hunk that
# read Windows line endings, not the debug print. zz brings the whole hunk
# into view, so that the debug print left out of the selection shows.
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

# Open the debug print in the window below and delete it. The status view
# sees the file change.
Type "2j"
Sleep 800ms
Enter
Sleep 1.5s
Type "dd"
Sleep 800ms
Type ":w"
Sleep 300ms
Enter
Sleep 2s

# Back in the status view, commit what is staged.
Ctrl+W
Type "p"
Sleep 1s
Type "cc"
Sleep 1.5s
Type "iCount numbers and read Windows line endings"
Sleep 300ms
Escape
Sleep 500ms
Type ":wq"
Sleep 300ms
Enter
Sleep 2s

# The new commit at the top of the log.
Type "gL"
Sleep 3s
