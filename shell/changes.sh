#!/bin/bash
# What "Show Changes" shows: also new files, and also before the first commit.
# Nothing is added to the index.
{
    cd "$(git rev-parse --show-toplevel)" || exit 1
    base=$(git rev-parse -q --verify HEAD) || base=$(git hash-object -t tree /dev/null)
    git -c color.status=always status -sb
    echo
    git diff --color=always "$base"
    n=0
    while IFS= read -r -d '' f; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        n=$((n + 1))
        if [ $n -gt 100 ]; then echo "… and more new files"; break; fi
        if [ "$(stat -f %z "$f")" -gt 200000 ]; then echo "new and large: $f"; continue; fi
        git diff --no-index --color=always -- /dev/null "$f"
    done < <(git ls-files -o --exclude-standard -z)
} 2>&1 | less -R
exit
