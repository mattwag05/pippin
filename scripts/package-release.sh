#!/usr/bin/env bash
#
# Sign one release binary once and pack that same file into every download, so
# the files that were tested are the files that get published. Codesign puts a
# timestamp in each signature, so signing again gives a different binary: up to
# 2.3.1 the tarball and the .mcpb each got their own.
#
# Usage:
#   scripts/package-release.sh <version> <release-binary>   # normally `make candidate`
#   scripts/package-release.sh --check <dir>                # downloads agree, checksums, signature
#   scripts/package-release.sh --check-release <dir>        # --check, plus: not a trial, notarized,
#                                                           # built from the commit checked out now
#   scripts/package-release.sh --self-test
#
# Output: dist/<version>-<commit>/ (gitignored, and outside .build so `make
# clean` leaves it alone). An existing folder is never overwritten.
#
# Env: TRIAL=1 allows uncommitted changes and writes dist/trial-<version>-<commit>/,
# which --check-release refuses.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)

fail() {
	echo "package-release: $*" >&2
	exit 1
}

sha() { shasum -a 256 | cut -d' ' -f1; }

info() { sed -n "s/^$2: //p" "$1/BUILD-INFO.txt"; }

# Every download must hold the same bytes as the binary beside it. No `set -e`
# here: the self-test calls this from a condition, where it has no effect.
check_files() {
	local dir=$1 version name want got listed present
	[ -f "$dir/BUILD-INFO.txt" ] || fail "$dir has no BUILD-INFO.txt"
	version=$(info "$dir" version)
	name="pippin-$version-arm64-macos"
	[ -f "$dir/$name" ] || fail "$name is missing"
	want=$(sha <"$dir/$name")
	[ "$want" = "$(info "$dir" binary_sha256)" ] || fail "$name is not the binary BUILD-INFO.txt describes"

	got=$(tar -xOzf "$dir/$name.tar.gz" "$name" | sha)
	[ "$got" = "$want" ] || fail "the tarball holds a different binary ($got)"
	got=$(unzip -p "$dir/pippin-$version.mcpb" server/pippin | sha)
	[ "$got" = "$want" ] || fail "the .mcpb holds a different binary ($got)"
	got=$(unzip -p "$dir/notarize-$version.zip" "$name" | sha)
	[ "$got" = "$want" ] || fail "the notarization zip holds a different binary ($got)"

	got=$(jq -r '.packages[0].fileSha256' "$dir/server.json")
	[ "$got" = "$(sha <"$dir/pippin-$version.mcpb")" ] || fail "server.json names another .mcpb ($got)"

	(cd "$dir" && shasum -a 256 -c --quiet SHA256SUMS) || fail "SHA256SUMS does not match the files"
	listed=$(cut -c67- "$dir/SHA256SUMS" | sort)
	present=$(cd "$dir" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | sort)
	[ "$listed" = "$present" ] || fail "SHA256SUMS does not list exactly the files in $dir"
	echo "same binary in the tarball, .mcpb and notarization zip: $want"
}

check_signature() {
	local bin=$1 details
	codesign --verify --strict "$bin" || fail "the signature does not verify"
	details=$(codesign -dvv "$bin" 2>&1)
	case $details in
	*"Authority=Developer ID Application"*) ;;
	*) fail "not signed with a Developer ID Application identity" ;;
	esac
	case $details in
	*Timestamp=*) ;;
	*) fail "the signature has no secure timestamp, so it cannot be notarized" ;;
	esac
	echo "signed: $(printf '%s\n' "$details" | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p'), $(printf '%s\n' "$details" | grep '^Timestamp=')"
}

check_release() {
	local dir=$1 bin head
	bin="$dir/pippin-$(info "$dir" version)-arm64-macos"
	[ "$(info "$dir" trial)" = no ] || fail "this is a trial build, never publish it"
	head=$(git -C "$root" rev-parse HEAD)
	[ "$(info "$dir" commit)" = "$head" ] || fail "built from $(info "$dir" commit), but HEAD is $head"
	codesign --verify -R="notarized" --check-notarization "$bin" || fail "not notarized yet"
	echo "notarized, and built from HEAD $head"
}

package() {
	local version=$1 built=$2 commit trial=no out name bin
	[ -f "$built" ] || fail "no binary at $built"
	[ "$("$built" --version)" = "pippin $version" ] || fail "$built says '$("$built" --version)', not $version"
	python3 "$root/scripts/check-version-sync.py" "$root" >/dev/null || fail "version references are out of step, run scripts/check-version-sync.py"

	commit=$(git -C "$root" rev-parse HEAD)
	out="$root/dist/$version-${commit:0:7}"
	if [ "${TRIAL:-0}" = 1 ]; then
		trial=yes
		out="$root/dist/trial-$version-${commit:0:7}"
	elif [ -n "$(git -C "$root" status --porcelain)" ]; then
		fail "uncommitted changes; commit them, or use TRIAL=1 for a build that is never published"
	fi
	[ ! -e "$out" ] || fail "$out already exists; a tested candidate is never overwritten"
	mkdir -p "$out"
	# A half-made folder must not pass for a candidate.
	trap 'rm -rf "$out"; echo "package-release: failed, removed $out" >&2' EXIT

	name="pippin-$version-arm64-macos"
	bin="$out/$name"
	cp "$built" "$bin"
	# The only signing step. Everything below copies this file.
	PIPPIN_SIGN_HARDENED=1 bash "$root/scripts/sign.sh" "$bin"
	check_signature "$bin"

	tar -czf "$out/$name.tar.gz" -C "$out" "$name"
	ditto -c -k "$bin" "$out/notarize-$version.zip"
	"$root/scripts/build-mcpb.sh" "$version" "$bin" "$out"
	"$root/scripts/build-plugin.sh" "$version" "$out"
	"$root/scripts/build-server-json.sh" "$version" "$out"

	cat >"$out/BUILD-INFO.txt" <<-INFO
		version: $version
		commit: $commit
		trial: $trial
		built: $(date -u +%Y-%m-%dT%H:%M:%SZ)
		binary_sha256: $(sha <"$bin")
		cdhash: $(codesign -dvvv "$bin" 2>&1 | sed -n 's/^CDHash=//p')
		swift: $(xcrun --sdk macosx swift --version 2>/dev/null | head -1)
		macos: $(sw_vers -productVersion) ($(sw_vers -buildVersion))
	INFO
	(cd "$out" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | sort | tr '\n' '\0' | xargs -0 shasum -a 256 >SHA256SUMS)
	(check_files "$out")
	chmod a-w "$out"/*
	trap - EXIT
	echo "candidate: $out"
}

self_test() {
	local tmp bad=0
	tmp=$(mktemp -d)
	# shellcheck disable=SC2064
	trap "rm -rf '$tmp'" EXIT

	fixture() { # <dir> <binary for the .mcpb>
		local d=$1 n=pippin-1.2.3-arm64-macos
		mkdir -p "$d" "$tmp/stage/server"
		echo "signed once" >"$d/$n"
		printf '%s\n' "$2" >"$tmp/stage/server/pippin"
		tar -czf "$d/$n.tar.gz" -C "$d" "$n"
		(cd "$d" && zip -q notarize-1.2.3.zip "$n")
		(cd "$tmp/stage" && zip -qr "$d/pippin-1.2.3.mcpb" server)
		printf '{"packages":[{"fileSha256":"%s"}]}\n' "$(sha <"$d/pippin-1.2.3.mcpb")" >"$d/server.json"
		printf 'version: 1.2.3\nbinary_sha256: %s\n' "$(sha <"$d/$n")" >"$d/BUILD-INFO.txt"
		(cd "$d" && shasum -a 256 -- * >"$tmp/sums" && mv "$tmp/sums" SHA256SUMS)
	}
	expect() { # <pass|fail> <dir> <what the output must say>
		local got=pass text
		text=$(check_files "$2" 2>&1) || got=fail
		case $got:$text in
		"$1":*"$3"*) ;;
		*)
			bad=1
			echo "self-test FAIL $2: wanted $1 with '$3', got $got: $text" >&2
			;;
		esac
	}

	fixture "$tmp/good" "signed once"
	expect pass "$tmp/good" "same binary"
	fixture "$tmp/resigned" "signed twice"
	expect fail "$tmp/resigned" "the .mcpb holds a different binary"
	fixture "$tmp/extra" "signed once"
	echo stray >"$tmp/extra/stray"
	expect fail "$tmp/extra" "does not list exactly"
	fixture "$tmp/edited" "signed once"
	echo >>"$tmp/edited/server.json"
	expect fail "$tmp/edited" "SHA256SUMS does not match"

	[ "$bad" = 0 ] || exit 1
	echo "package-release self-test: 4 cases ok"
}

case "${1:-}" in
--self-test) self_test ;;
--check | --check-release)
	[ $# -eq 2 ] || fail "usage: $1 <dir>"
	check_files "$2"
	check_signature "$2/pippin-$(info "$2" version)-arm64-macos"
	if [ "$1" = --check-release ]; then check_release "$2"; fi
	;;
*)
	[ $# -eq 2 ] || fail "usage: package-release.sh <version> <release-binary>"
	package "$1" "$2"
	;;
esac
