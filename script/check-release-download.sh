#!/usr/bin/env bash
# The checks of a release download that only a Mac can make, run on the .dmg as published after
# script/release-on-linux.sh built it on Linux: its SHA-256, hdiutil verify, the signatures
# (codesign --verify --deep --strict), Gatekeeper (spctl) and the stapled tickets, then the app and
# the CLI are copied off it as install.sh copies them and must report the version and commit with
# --version. It starts no AeroSpace: --version prints and exits. dev-docs/release.md, "Checking the
# published download".
#
# Usage: script/check-release-download.sh <aerospace-<version>-macos.dmg> <version> <commit> [notarized|ad-hoc]
#   The .dmg's .sha256 must be beside it. The last argument is how the release was signed
#   (default notarized); an ad hoc build has no Developer ID, ticket or Gatekeeper approval to check.
set -euo pipefail

fail() {
    echo "check-release-download: $*" >&2
    exit 1
}
step() { echo "check-release-download: $*" >&2; }

[[ $(uname -s) == Darwin ]] || fail 'needs macOS'
(($# >= 3 && $# <= 4)) || fail 'usage: script/check-release-download.sh <dmg> <version> <commit> [notarized|ad-hoc]'
dmg=$1 version=$2 commit=$3 signing=${4:-notarized}
[[ -f $dmg ]] || fail "no such file: $dmg"
[[ -f $dmg.sha256 ]] || fail "no $(basename "$dmg").sha256 beside it"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "$version isn't x.y.z"
[[ $commit =~ ^[0-9a-f]{40}$ ]] || fail "$commit isn't a full commit hash"
[[ $signing == notarized || $signing == ad-hoc ]] || fail "signing is notarized or ad-hoc, not $signing"

tmp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/aerospace-check.XXXXXX")
mount=$tmp/mount
mounted=0
cleanup() {
    if ((mounted)); then
        # Forcing can't change the .dmg: it's mounted read-only.
        hdiutil detach "$mount" -quiet || hdiutil detach "$mount" -force -quiet || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

step "$(basename "$dmg"): $version $commit, $signing"
(cd "$(dirname "$dmg")" && shasum -a 256 -c "$(basename "$dmg").sha256") >&2
hdiutil verify "$dmg" >&2
if [[ $signing == notarized ]]; then
    codesign --verify --strict --verbose=2 "$dmg"
    xcrun stapler validate "$dmg" >&2
    /usr/sbin/spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
fi

mkdir -p "$mount"
hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" > /dev/null
mounted=1
inside=$mount/AeroSpace.app
[[ $(readlink "$mount/Applications") == /Applications ]] || fail 'the .dmg has no Applications link'
codesign --verify --deep --strict --verbose=2 "$inside"
for code in "$inside" "$inside/Contents/Helpers/aerospace"; do
    details=$(codesign -d --verbose=4 "$code" 2>&1)
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "$details" ||
        fail "$(basename "$code") is not signed with the hardened runtime"
    if [[ $signing == notarized ]]; then
        grep -Eq '^Authority=Developer ID Application: ' <<< "$details" ||
            fail "$(basename "$code") is not signed with a Developer ID"
        grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' <<< "$details" || fail "$(basename "$code") has no team"
    fi
done
grep -Fxq 'Identifier=bobko.aerospace.cli' < <(codesign -d --verbose=2 "$inside/Contents/Helpers/aerospace" 2>&1) ||
    fail "the CLI isn't signed as bobko.aerospace.cli"
if [[ $signing == notarized ]]; then
    xcrun stapler validate "$inside" >&2
    /usr/sbin/spctl --assess --type execute --verbose=4 "$inside"
fi
for code in "$inside/Contents/MacOS/AeroSpace" "$inside/Contents/Helpers/aerospace" "$inside"/Contents/Frameworks/*.dylib; do
    [[ -e $code ]] || continue
    archs=$(lipo -archs "$code")
    [[ $archs == arm64 ]] || fail "$(basename "$code") is \"$archs\", not arm64 alone"
done
for file in Info.plist Resources/Assets.car Resources/AppIcon.icns Resources/default-config.toml \
    Resources/LICENSE.txt Resources/legal/third-party-license Resources/install.sh Resources/man/man1/aerospace.1 \
    Resources/shell-completion/zsh/_aerospace Resources/shell-completion/bash/aerospace \
    Resources/shell-completion/fish/aerospace.fish; do
    [[ -e $inside/Contents/$file ]] || fail "the app has no Contents/$file"
done

# The app and the CLI run from a copy, taken as install.sh takes it, and only once the .dmg is
# detached: macOS goes on reading a program on a volume after it exits, and the volume stays busy.
installed=$tmp/installed/AeroSpace.app
ditto "$inside" "$installed"
if hdiutil detach "$mount" -quiet; then mounted=0; else step "couldn't detach $mount; cleanup forces it"; fi
reported=$(plutil -extract CFBundleIdentifier raw -o - "$installed/Contents/Info.plist")
[[ $reported == bobko.aerospace ]] || fail "the app is \"$reported\", not bobko.aerospace"
reported=$(plutil -extract CFBundleShortVersionString raw -o - "$installed/Contents/Info.plist")
[[ $reported == "$version" ]] || fail "the app's Info.plist says \"$reported\", not $version"
reported=$("$installed/Contents/MacOS/AeroSpace" --version)
[[ $reported == "$version $commit" ]] || fail "the app reports \"$reported\", not \"$version $commit\""
# The CLI also asks a running AeroSpace for its version; its own is the first line.
reported=$("$installed/Contents/Helpers/aerospace" --version 2> /dev/null | head -1)
[[ $reported == "aerospace CLI client version: $version $commit" ]] ||
    fail "the CLI reports \"$reported\", not \"aerospace CLI client version: $version $commit\""

step "PASS $(basename "$dmg")"
