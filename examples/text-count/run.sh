#!/bin/sh
# Input on stdin: {"tool":"count","arguments":{"text":"..."}}
# Output: plain text on stdout. For an error: a message on stderr and a non-zero exit code.
text=$(/usr/bin/plutil -extract arguments.text raw -o - -) || { echo "No text given" >&2; exit 1; }
words=$(printf '%s' "$text" | /usr/bin/wc -w | tr -d ' ')
characters=$(printf '%s' "$text" | LC_ALL=en_US.UTF-8 /usr/bin/wc -m | tr -d ' ')
echo "$words words, $characters characters"
