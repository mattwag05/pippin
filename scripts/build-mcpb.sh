#!/usr/bin/env bash
# Pack the signed release binary into a Claude Desktop extension (.mcpb).
# Usage: scripts/build-mcpb.sh <version> <release-binary> <out-dir>
set -euo pipefail

version=$1 binary=$2 out=$3
root=$(cd "$(dirname "$0")/.." && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

mkdir -p "$stage/server" "$out"
cp "$binary" "$stage/server/pippin"
chmod +x "$stage/server/pippin"
sips -s format png -Z 512 "$root/docs/AppIcon.jpg" --out "$stage/icon.png" >/dev/null

# Version and tool list come from the build, so neither can go stale.
tools=$("$stage/server/pippin" mcp-server --list-tools | jq '[.tools[] | {name, description}]')
jq --arg v "$version" --argjson t "$tools" '.version = $v | .tools = $t' \
  "$root/mcpb/manifest.json" >"$stage/manifest.json"
[ "$(jq '.tools | length' "$stage/manifest.json")" -gt 0 ] || { echo "empty tool list" >&2; exit 1; }

cp "$root/LICENSE" "$stage/LICENSE"
npx -y @anthropic-ai/mcpb@2.1.2 validate "$stage/manifest.json"
npx -y @anthropic-ai/mcpb@2.1.2 pack "$stage" "$out/pippin-$version.mcpb"
echo "MCPB: $out/pippin-$version.mcpb"
