#!/bin/sh
# Build server.json for the official MCP Registry (modelcontextprotocol.io).
#
# The registry entry points at the .mcpb release asset, so run it as release
# step 9b, after `make mcpb`, with the release version:
#
#   scripts/build-server-json.sh 2.2.0
#   scripts/build-server-json.sh 2.2.0 <outdir>     # default: .build/release-artifacts
#
# The output is a build artifact: it is not committed and goes on the release.
set -eu

if [ "$#" -lt 1 ]; then
  echo "usage: build-server-json.sh X.Y.Z [outdir]" >&2
  exit 2
fi
version=$1
root=$(cd "$(dirname "$0")/.." && pwd)
outdir=${2:-$root/.build/release-artifacts}

python3 - "$root" "$version" "$outdir" <<'PY'
import hashlib, json, os, sys

root, version, outdir = sys.argv[1:4]
mcpb = os.path.join(outdir, f"pippin-{version}.mcpb")
if not os.path.isfile(mcpb):
    sys.exit(f"build-server-json: {mcpb} not found; run 'make mcpb' first")

sha = hashlib.sha256(open(mcpb, "rb").read()).hexdigest()
description = json.load(open(os.path.join(root, "mcpb", "manifest.json")))["description"]

doc = {
    "$schema": "https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json",
    "name": "io.github.mattwag05/pippin",
    "description": description,
    "repository": {"url": "https://github.com/mattwag05/pippin", "source": "github"},
    "version": version,
    "packages": [
        {
            "registryType": "mcpb",
            "identifier": f"https://github.com/mattwag05/pippin/releases/download/v{version}/pippin-{version}.mcpb",
            "fileSha256": sha,
            "transport": {"type": "stdio"},
        }
    ],
}

os.makedirs(outdir, exist_ok=True)
with open(os.path.join(outdir, "server.json"), "w") as f:
    json.dump(doc, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(f"wrote {os.path.join(outdir, 'server.json')} (fileSha256 {sha})")
PY
