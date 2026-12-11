# Fold a fixup! commit into its commit and move a commit, from the log view.

Output .tmp/demo/log.gif
Source dev/demo-setup.tape
Type 'demo +"Kiln log kind=replace"'
Enter
Sleep 1.5s
Show

Sleep 1s

# Fold its fixup! commit into "Limit the output with --top"; the cursor stays
# on it.
Type "4j"
Sleep 800ms
Type "rf"
Sleep 2.5s

# Move "Document the --top option", now right above it, one commit down.
Type "k"
Sleep 800ms
Type "rj"
Sleep 3s
