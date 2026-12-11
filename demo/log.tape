# Show what a commit changed, fold its fixup! commit into it and move a
# commit, from the log view.

Output .tmp/demo/log.gif
Source dev/demo-setup.tape
Type 'demo +"Kiln log kind=replace"'
Enter
Sleep 1.5s
Show

Sleep 1s

# What "Limit the output with --top" changed: its files, and the diff of
# main.lua.
Type "4j"
Sleep 800ms
Type ">"
Sleep 1.5s
Type "]m"
Sleep 800ms
Type ">"
Sleep 3s
Type "5G"
Sleep 300ms
Type "<"
Sleep 1s

# Fold its fixup! commit into it; the cursor stays on it.
Type "rf"
Sleep 2.5s

# Move "Document the --top option", now right above it, one commit down.
Type "k"
Sleep 800ms
Type "rj"
Sleep 3s
