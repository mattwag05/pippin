#!/usr/bin/env bash
# Self-test for the private-string check in .githooks/pre-commit.
# Uses a throwaway HOME and repo, so no real list or global hook is involved.
set -euo pipefail

hook="$(cd "$(dirname "$0")/.." && pwd)/.githooks/pre-commit"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME/.config/pippin" "$tmp/repo"
cd "$tmp/repo"
git init -q

expect() {  # expect <pass|block> <description> <file> <content>
  git rm -rqf --cached . >/dev/null 2>&1 || true
  printf '%s\n' "$4" > "$3"
  git add -- "$3"
  got=pass
  "$hook" >/dev/null 2>&1 || got=block
  [ "$got" = "$1" ] || { echo "test-pre-commit: $2: wanted $1, got $got"; exit 1; }
}

expect pass "no list" a.md "the Example Vault Item"
printf '\nExample Vault Item\nKEY.ID123\n\n' > "$HOME/.config/pippin/private-strings"
expect pass "clean text with blank lines in the list" a.md "nothing private"
expect block "first string, other case" a.md "see the example vault item"
expect block "second string" a.md "id=KEY.ID123"
expect pass "strings are literal, not patterns" a.md "id=KEYxID123"
expect block "file name" key.id123.md "nothing private"
echo "test-pre-commit: 6 cases ok"
