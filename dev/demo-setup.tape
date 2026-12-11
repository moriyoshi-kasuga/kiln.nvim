# The settings of every demo, and a fresh sandbox repository at a short path,
# since the views show it. Each tape sources this file from the root of kiln
# (`mise run demo`), then starts Neovim with `demo` and shows the terminal.
# Two lines of messages fit the 100 columns without a hit-enter prompt.

Set Shell bash
Set FontSize 16
Set Width 1000
Set Height 600
Set Padding 16
Set TypingSpeed 60ms
Set Theme "Catppuccin Mocha"

Hide
Type 'root="$PWD" && dev/sandbox.sh /tmp/kiln-demo >/dev/null && cd /tmp/kiln-demo && clear'
Enter
Type 'demo() { nvim --clean -u "$root/dev/init.lua" --cmd "set cmdheight=2" "$@"; }'
Enter
Sleep 1s
