# Resolve the conflicts of a cherry-pick between ours and theirs, and continue.

Output .tmp/demo/conflict.gif
Source dev/demo-setup.tape
# git refuses to cherry-pick over the changes the sandbox leaves pending.
Type 'git reset -q --hard && git clean -qfd && git cherry-pick feature/json >/dev/null 2>&1; clear'
Enter
Type 'demo +"Kiln kind=replace"'
Enter
Sleep 1.5s
Show

Sleep 1s

# README.md, under Unmerged, between ours and theirs.
Type "gu"
Sleep 800ms
Type "dv"
Sleep 2.5s

# Theirs fixes the typo and documents --json; ours on the next conflict
# fixes it and documents --top.
Type "d3o"
Sleep 1.5s
Type "]x"
Sleep 1s
Type "d2o"
Sleep 1.5s
Type ":w"
Sleep 300ms
Enter
Sleep 1s
Type ":tabclose"
Sleep 300ms
Enter
Sleep 1.5s

# Mark it resolved and continue the cherry-pick.
Type "s"
Sleep 1.5s
Type "rr"
Sleep 3s
