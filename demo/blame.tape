# Blame a file, go back past the changes of a line with -, and open the diff
# of a commit.

Output .tmp/demo/blame.gif
Source dev/demo-setup.tape
Type 'demo main.lua'
Enter
Sleep 1.5s
Show

Sleep 1s
Type ":Kiln blame"
Sleep 300ms
Enter
Sleep 2s

# The line that the fixup! commit changed, and the file before it.
Type "20G"
Sleep 1s
Type "-"
Sleep 2s

# Before "Limit the output with --top".
Type "-"
Sleep 2.5s

# The diff of the commit of the line.
Enter
Sleep 3s
