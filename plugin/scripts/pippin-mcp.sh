#!/bin/sh
# Start `pippin mcp-server` for any agent harness that loads this plugin.

# Harnesses hide a server's stderr, so also answer the client's requests with
# the reason, up to and including `initialize` (a client may probe first).
# Otherwise the user only sees "Connection closed".
fail() {
  echo "$1" >&2
  if [ ! -t 0 ]; then
    while read -r request; do
      id=$(printf '%s\n' "$request" | sed -nE 's/.*"id" *: *("[^"]*"|[0-9]+).*/\1/p')
      [ -n "$id" ] || continue
      printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32000,"message":"%s"}}\n' "$id" "$1"
      case $request in *'"initialize"'*) break ;; esac
    done
  fi
  exit 127
}

if [ "$(uname -s)" != Darwin ]; then
  fail "Pippin only runs on macOS, and this session is on $(uname -s). Use it from a session on your Mac, or connect to your Mac with: pippin remote setup"
fi

# Desktop apps and some harnesses do not inherit your shell PATH, so look in
# the usual install locations ourselves. ~/.local/bin/pippin is where
# `make install` puts the binary; macOS privacy grants follow the binary's
# path, so prefer it over the versioned Homebrew Cellar path.
for p in "$HOME/.local/bin/pippin" /opt/homebrew/bin/pippin /usr/local/bin/pippin; do
  if [ -x "$p" ]; then
    exec "$p" mcp-server
  fi
done
if command -v pippin >/dev/null 2>&1; then
  exec pippin mcp-server
fi
fail "pippin is not installed. Install it first: brew install mattwag05/tap/pippin (macOS 15+, Apple Silicon)"
