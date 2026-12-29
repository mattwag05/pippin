#!/bin/sh
# Pack plugin/ into release assets: pippin-plugin-X.Y.Z.tar.gz and .zip.
# Both hold the plugin folder's contents at the archive root, which is what
# Gemini CLI (release archive), OpenClaw/ClawHub upload and the Claude
# "Upload plugin" button expect. Usage: scripts/build-plugin.sh X.Y.Z <outdir>
set -eu
version="${1:?usage: build-plugin.sh X.Y.Z <outdir>}"
out="${2:?usage: build-plugin.sh X.Y.Z <outdir>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
python3 "$root/scripts/check-version-sync.py" "$root" >/dev/null
cd "$root/plugin"
tar -czf "$out/pippin-plugin-$version.tar.gz" --exclude='.DS_Store' .
rm -f "$out/pippin-plugin-$version.zip"
zip -qr "$out/pippin-plugin-$version.zip" . -x '*.DS_Store'
echo "built $out/pippin-plugin-$version.tar.gz and .zip"
