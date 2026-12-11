# Compare a branch with HEAD from the branch view, and review what it added
# the way a pull request shows it.

Output .tmp/demo/branch.gif
Source dev/demo-setup.tape
Type 'demo +"Kiln branch kind=replace"'
Enter
Sleep 1.5s
Show

Sleep 1s

# The commits only feature/json has and the commits only HEAD has. The one
# it cherry-picked from main is faded.
Type "5j"
Sleep 800ms
Type ">"
Sleep 3s

# What feature/json added since it left HEAD: its commits and files, and the
# diff of json.lua, the second file.
Type "gd"
Sleep 2s
Type "2]m"
Sleep 800ms
Type ">"
Sleep 3s
