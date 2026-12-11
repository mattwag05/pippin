#!/bin/sh
# Start `pippin mcp-server` for any agent harness that loads this plugin.
#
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
echo "pippin is not installed. Install it first: brew install mattwag05/tap/pippin (macOS 15+, Apple Silicon)" >&2
exit 127
