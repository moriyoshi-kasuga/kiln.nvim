# Cherry-pick a commit of another branch from its log, resolve the conflict
# in the file below the status view, and continue.
# Recorded by `mise run demo`, which sets KILN_ROOT and KILN_DEMO_REPO.

Set Shell bash
Set FontSize 16
Set Width 1400
Set Height 900
Set Padding 16
Set TypingSpeed 60ms
Set Theme "Catppuccin Mocha"

# git refuses to cherry-pick over the changes the sandbox leaves pending.
Hide
Type 'cd "$KILN_DEMO_REPO" && git reset -q --hard && git clean -qfd && clear && nvim --clean -u "$KILN_ROOT/dev/init.lua" main.lua'
Enter
Sleep 1s
Show

Sleep 1s
Type ":Kiln branch"
Sleep 300ms
Enter
Sleep 1.5s

# The log of feature/json, and its last commit taken onto main.
Type "5j"
Sleep 800ms
Type "gl"
Sleep 1.5s
Type "2j"
Sleep 800ms
Type "cp"
Sleep 3.5s

# It stops on a conflict in README.md, and says what to do. The status view
# lists the conflict.
Enter
Sleep 800ms
Type "gs"
Sleep 1.5s
Type "4j"
Sleep 800ms
Type "i"
Sleep 2s

# Open the file at the conflict in the window below, and keep both lines.
Enter
Sleep 1.5s
Type "dd"
Sleep 600ms
Type "j"
Sleep 400ms
Type "2dd"
Sleep 600ms
Type "j"
Sleep 400ms
Type "dd"
Sleep 800ms
Type ":w"
Sleep 300ms
Enter
Sleep 1.5s

# Mark it resolved and continue the cherry-pick.
Ctrl+W
Type "p"
Sleep 1s
Type "s"
Sleep 1.5s
Type "rr"
Sleep 2s

# The commit at the top of the log.
Type "gL"
Sleep 3s
