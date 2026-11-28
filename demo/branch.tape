# Compare and delete branches from the branch view, review what a branch
# added the way a pull request shows it, and take a file of it.
# Recorded by `mise run demo`, which sets KILN_ROOT and KILN_DEMO_REPO.

Set Shell bash
Set FontSize 16
Set Width 1400
Set Height 900
Set Padding 16
Set TypingSpeed 60ms
Set Theme "Catppuccin Mocha"

Hide
Type 'cd "$KILN_DEMO_REPO" && clear && nvim --clean -u "$KILN_ROOT/dev/init.lua" main.lua'
Enter
Sleep 1s
Show

Sleep 1s
Type ":Kiln branch"
Sleep 300ms
Enter
Sleep 1.5s

# The commits only feature/json has and the commits only HEAD has. The one
# it cherry-picked from main is faded.
Type "5j"
Sleep 800ms
Type ">"
Sleep 3s
Type "<"
Sleep 1s

# Delete fix/apostrophes, which main has merged.
Type "k"
Sleep 800ms
Type "x"
Sleep 1.5s
Type "y"
Sleep 2s

# What feature/json added since it left HEAD: its commits and files.
Type "gd"
Sleep 2.5s

# The diff of main.lua, the third file.
Type "]m"
Sleep 400ms
Type "]m"
Sleep 400ms
Type "]m"
Sleep 800ms
Type ">"
Sleep 3s
Type "<"
Sleep 800ms

# json.lua, a file the branch added: show it and apply it to the worktree.
Type "[m"
Sleep 800ms
Type ">"
Sleep 2s
Type "cp"
Sleep 2s

# It is now in the worktree, untracked.
Type "gs"
Sleep 3s
