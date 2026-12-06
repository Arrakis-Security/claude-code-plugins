#!/usr/bin/env bash
# Usage: check-public-safe.sh [<base> <head>]
# Reads PR_TITLE, PR_BODY, HEAD_REF, ISSUE_TITLE, ISSUE_BODY and COMMENT_BODY from the
# environment when they are set. Without <base> and <head>, it checks only that text.
#
# Private patterns, one per line, come from PUBLIC_SAFE_EXTRA_PATTERNS in CI and from the
# git-ignored public-safe-patterns.local.txt in the main checkout on your machine.
# With PUBLIC_SAFE_REQUIRE_EXTRA=true, the check fails when there are no private patterns.
# In both lists, a line that starts with `#` and a space is a comment, so `#channel` is a pattern.
set -euo pipefail

base=${1:-}
head=${2:-}
patterns=.github/public-safe-patterns.txt
local_name=.github/public-safe-patterns.local.txt
# A worktree has no copy of an ignored file, so read the one in the main checkout.
local_file="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/$local_name"
in_ci=${GITHUB_ACTIONS:-false}

if [ -n "$(git ls-files -- "$local_name")" ]; then
  echo "::error::$local_name is tracked. Remove it with git rm --cached, because its patterns must stay private."
  exit 1
fi

# A pasted secret or a CRLF file can leave a space or `\r` at the end of a pattern.
pattern_lines() {
  sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -v -E '^(#([[:space:]]|$)|$)' || true
}

extra=${PUBLIC_SAFE_EXTRA_PATTERNS:-}
if [ -f "$local_file" ]; then
  extra=$(printf '%s\n%s\n' "$extra" "$(cat "$local_file")")
fi
extra=$(printf '%s\n' "$extra" | pattern_lines)
if [ "${PUBLIC_SAFE_REQUIRE_EXTRA:-false}" = true ] && [ -z "$extra" ]; then
  echo "::error::No private patterns. Set PUBLIC_SAFE_EXTRA_PATTERNS in the public-safe environment."
  exit 1
fi

regex=$(printf '%s\n%s\n' "$(pattern_lines <"$patterns")" "$extra" | grep -v '^$' | paste -sd '|' -)
found=0

# grep exits 2 on a bad pattern, and `|| true` below would read that as "nothing found".
status=0
grep -E "$regex" </dev/null || status=$?
if [ "$status" -gt 1 ]; then
  echo "::error::A pattern is not a valid extended regular expression."
  exit 1
fi
if printf '\n' | grep -q -E "$regex"; then
  echo "::error::A pattern matches empty text, such as one that ends with |."
  exit 1
fi

check() {
  local hits
  # Text typed on github.com ends each line with `\r`, which would stop a pattern that ends with `$`.
  hits=$(printf '%s\n' "$2" | tr -d '\r' | grep -n -E "$regex" || true)
  if [ -n "$hits" ]; then
    found=1
    # The log of a public repo is public too, so CI names only the line, never its text.
    if [ "$in_ci" = true ] && [ "${3:-}" = no-lines ]; then
      echo "::error::Internal text in $1."
    elif [ "$in_ci" = true ]; then
      echo "::error::Internal text in $1, line $(printf '%s\n' "$hits" | cut -d: -f1 | paste -sd ',' - | sed 's/,/, /g')."
    else
      echo "Internal text in $1:"
      printf '%s\n' "$hits"
    fi
  fi
}

check "the branch name" "${HEAD_REF:-}"
check "the pull request title" "${PR_TITLE:-}"
check "the pull request body" "${PR_BODY:-}"
check "the issue title" "${ISSUE_TITLE:-}"
check "the issue body" "${ISSUE_BODY:-}"
check "the comment" "${COMMENT_BODY:-}"

if [ -n "$base" ]; then
  # A sign-off names the contributor on purpose, so trailers are left out.
  for commit in $(git rev-list "$base..$head"); do
    check "the message of commit $(git log -1 --format=%h "$commit")" "$(git log -1 --format=%B "$commit" | grep -v -i -E '^(Signed-off-by|Co-authored-by):' || true)"
  done

  check "the names of new or renamed files" "$(git -c core.quotePath=false diff --name-only --diff-filter=AR "$base...$head" -- . ":(exclude)$patterns")"

  # One diff keeps rename detection. CI names only the file, since a line number would count added lines.
  file="" lines="" in_header=false
  while IFS= read -r line; do
    case $line in
      'diff --git '*)
        [ -n "$file" ] && check "the added lines of $file" "$lines" no-lines
        file="" lines="" in_header=true ;;
      '@@'*) in_header=false ;;
      '+'*)
        if [ "$in_header" = false ]; then
          lines+="${line#+}"$'\n'
        elif [ "$line" != '+++ /dev/null' ]; then
          # Git adds a tab after a name with a space, and quotes a name with a quote or a tab.
          file=${line#'+++ '} file=${file%$'\t'} file=${file#\"} file=${file#b/} file=${file%\"}
        fi ;;
    esac
  done < <(git -c core.quotePath=false diff -U0 --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ "$base...$head" -- . ":(exclude)$patterns")
  [ -n "$file" ] && check "the added lines of $file" "$lines" no-lines
fi

if [ "$found" -ne 0 ]; then
  if [ "$in_ci" != true ]; then
    echo "Remove the text above, as CONTRIBUTING.md explains under \"Keep internal details out\"."
  elif [ -n "$base" ]; then
    echo "Run .github/scripts/check-public-safe.sh origin/main HEAD on your machine to see the text, and remove it as CONTRIBUTING.md explains under \"Keep internal details out\"."
  else
    echo "Edit or delete the text and its earlier versions, as CONTRIBUTING.md explains under \"Keep internal details out\"."
  fi
  exit 1
fi
echo "Nothing internal found."
