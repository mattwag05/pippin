#!/usr/bin/env bash
# Self-test for .githooks: the private-string check in pre-commit, the hand-over
# to the global hook in pre-push, and the pass that ./verify records for it.
# Uses a throwaway HOME and repo, so no real list or global hook is involved.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
hook="$root/.githooks/pre-commit"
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

# pre-push: the global hook decides, and gets git's arguments and stdin.
fail() { echo "test-pre-commit: $1"; exit 1; }
push="$root/.githooks/pre-push"
"$push" origin url </dev/null || fail "pre-push without a global hook must allow"
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
mkdir -p "$tmp/hooks"
git config --global core.hooksPath "$tmp/hooks"
"$push" origin url </dev/null || fail "pre-push with no global pre-push must allow"
printf '#!/bin/sh\n[ "$*" = "origin url" ] && [ "$(cat)" = refs ]\n' > "$tmp/hooks/pre-push"
chmod +x "$tmp/hooks/pre-push"
echo refs | "$push" origin url || fail "pre-push must pass on arguments and stdin"
if echo other | "$push" origin url; then fail "pre-push must refuse when the global hook does"; fi
git config --global core.hooksPath .githooks
"$push" origin url </dev/null || fail "pre-push must ignore a relative global path"

# verify: records a pass for a clean commit only. make and gitleaks are stand-ins.
mkdir "$tmp/bin" "$tmp/v"
printf '#!/bin/sh\nexit "${FAKE_RC:-0}"\n' > "$tmp/bin/make"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/gitleaks"
chmod +x "$tmp/bin/make" "$tmp/bin/gitleaks"
cp "$root/verify" "$tmp/v/verify"
cd "$tmp/v"
git init -q
git add verify
git -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null commit -qm t
export TMPDIR="$tmp" PATH="$tmp/bin:$PATH"
passed=.git/verify-passed
if FAKE_RC=1 ./verify >/dev/null; then fail "verify must fail when make ci does"; fi
[ ! -e "$passed" ] || fail "a failed verify must record nothing"
touch new-file
./verify >/dev/null || fail "verify with stand-ins must pass"
[ ! -e "$passed" ] || fail "a pass with uncommitted files must record nothing"
rm new-file
./verify >/dev/null
[ "$(cat "$passed")" = "$(git rev-parse HEAD)" ] || fail "a clean pass must record the commit"
echo "test-pre-commit: all cases ok"
