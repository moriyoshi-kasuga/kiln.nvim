# Edit history from the log view, without a todo list, then look at the git
# commands it ran.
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
Type ":Kiln log"
Sleep 300ms
Enter
Sleep 1.5s

# Show what "Limit the output with --top" changed.
Type "4j"
Sleep 800ms
Type ">"
Sleep 1.5s
Type "3j"
Sleep 500ms
Type ">"
Sleep 2.5s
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
Sleep 2.5s

# The git commands kiln ran.
Type "go"
Sleep 3s
