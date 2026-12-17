#!/usr/bin/env bash
# Builds the release download: AeroSpace.app, with the aerospace CLI, its man pages and shell
# completions inside it, for Apple silicon, signed with the hardened runtime, in a .dmg, and the
# .dmg's .sha256. With the six signing secrets set it signs with the Developer ID and notarizes
# and staples the app and the .dmg; with none set it signs ad hoc. dev-docs/release.md.
#
# Usage: script/release-macos.sh [<out-dir>]   (default .release/dist)
cd "$(dirname "$0")/.."
source ./script/setup.sh

fail() {
    echo "release-macos: $*" >&2
    exit 1
}
step() { echo "release-macos: $*" >&2; }

out=${1:-.release/dist}
version=$(plutil -extract version raw -o - package.json) || fail 'no version in package.json'
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "package.json's version \"$version\" isn't x.y.z"
name=aerospace-$version-macos
entitlements=resources/AeroSpace.entitlements

secrets=(
    DEVELOPMENT_ID_CERTIFICATE_BASE64
    DEVELOPMENT_ID_CERTIFICATE_PASSWORD
    DEVELOPER_ID_APPLICATION_IDENTITY
    APPLE_TEAM_ID
    NOTARY_APPLE_ID
    NOTARY_APP_SPECIFIC_PASSWORD
)
present=() missing=()
for secret in "${secrets[@]}"; do
    if [[ -n ${!secret:-} ]]; then present+=("$secret"); else missing+=("$secret"); fi
done
if ((${#present[@]} == 0)); then
    signing=ad-hoc
elif ((${#missing[@]} == 0)); then
    signing=notarized
    [[ ${RELEASE_SKIP_NOTARIZE:-0} == 1 ]] && signing=signed-not-notarized
else
    fail "only some signing secrets are set; missing: ${missing[*]} (script/bootstrap-release-secrets.sh sets them all)"
fi
step "signing: $signing"

tmp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/aerospace-release.XXXXXX")
keychain=$tmp/signing.keychain-db
keychain_created=0
search_list=()
search_list_changed=0
mount=$tmp/mount
mounted=0
cleanup() {
    if ((mounted)); then
        # Forcing can't change the .dmg: it's mounted read-only.
        hdiutil detach "$mount" -quiet || hdiutil detach "$mount" -force -quiet || true
    fi
    if ((search_list_changed)); then
        security list-keychains -d user -s "${search_list[@]}" > /dev/null 2>&1 || true
    fi
    if ((keychain_created)); then
        security delete-keychain "$keychain" > /dev/null 2>&1 || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

identity=-
profile=aerospace-notary
if [[ $signing != ad-hoc ]]; then
    identity=$DEVELOPER_ID_APPLICATION_IDENTITY
    [[ $APPLE_TEAM_ID =~ ^[A-Z0-9]{10}$ ]] || fail 'APPLE_TEAM_ID is not a 10-character team ID'
    [[ $identity == "Developer ID Application: "*" ($APPLE_TEAM_ID)" ]] ||
        fail "DEVELOPER_ID_APPLICATION_IDENTITY must be \"Developer ID Application: <name> ($APPLE_TEAM_ID)\""

    step 'importing the Developer ID into a temporary keychain'
    keychain_password=$(openssl rand -base64 32)
    security create-keychain -p "$keychain_password" "$keychain"
    keychain_created=1
    security set-keychain-settings -lut 7200 "$keychain"
    security unlock-keychain -p "$keychain_password" "$keychain"
    while IFS= read -r entry; do
        entry=${entry#"${entry%%[![:space:]]*}"}
        [[ -n $entry ]] && search_list+=("${entry//\"/}")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "$keychain" "${search_list[@]}"
    search_list_changed=1

    printf '%s' "$DEVELOPMENT_ID_CERTIFICATE_BASE64" | base64 --decode > "$tmp/certificate.p12" ||
        fail 'DEVELOPMENT_ID_CERTIFICATE_BASE64 is not base64'
    security import "$tmp/certificate.p12" -k "$keychain" -f pkcs12 \
        -P "$DEVELOPMENT_ID_CERTIFICATE_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security > /dev/null ||
        fail 'the certificate did not import: check DEVELOPMENT_ID_CERTIFICATE_PASSWORD'
    rm -f "$tmp/certificate.p12"
    security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" > /dev/null
    if [[ $signing == notarized ]]; then
        grep -Fq "\"$identity\"" <<< "$(security find-identity -v -p codesigning "$keychain")" ||
            fail "the certificate holds no valid code-signing identity \"$identity\""
    else
        grep -Fq "\"$identity\"" <<< "$(security find-identity -p codesigning "$keychain")" ||
            fail "the certificate holds no code-signing identity \"$identity\""
    fi

    if [[ $signing == notarized ]]; then
        step 'checking the notary credentials'
        xcrun notarytool store-credentials "$profile" --keychain "$keychain" \
            --apple-id "$NOTARY_APPLE_ID" --team-id "$APPLE_TEAM_ID" \
            --password "$NOTARY_APP_SPECIFIC_PASSWORD" > /dev/null ||
            fail 'notarytool rejected NOTARY_APPLE_ID, APPLE_TEAM_ID or NOTARY_APP_SPECIFIC_PASSWORD'
    fi
fi

sign() {
    if [[ $identity == - ]]; then
        codesign --force --sign - --timestamp=none "$@"
    else
        codesign --force --sign "$identity" --keychain "$keychain" --timestamp "$@"
    fi
}

notarize() {
    local file=$1 target=$2 json status id
    [[ -e $file ]] || fail "nothing to notarize at $file"
    case $target in
        *.app | *.dmg) [[ -e $target ]] || fail "nothing to staple at $target" ;;
        *) fail "stapler staples an .app or a .dmg, not $(basename "$target")" ;;
    esac
    if [[ $signing == signed-not-notarized ]]; then
        step "skipping notarization: would notarize $(basename "$file") and staple $(basename "$target")"
        return 0
    fi
    for attempt in 1 2; do
        step "notarizing $(basename "$file") (attempt $attempt)"
        json=$(xcrun notarytool submit "$file" --keychain-profile "$profile" --keychain "$keychain" \
            --wait --timeout 1h --output-format json) || step "notarytool exited $?"
        status=$(plutil -extract status raw -o - - <<< "$json" 2> /dev/null || true)
        id=$(plutil -extract id raw -o - - <<< "$json" 2> /dev/null || true)
        step "notarytool: ${id:-no submission} ${status:-no verdict}"
        if [[ -n $id && -n $status ]]; then
            xcrun notarytool log "$id" --keychain-profile "$profile" --keychain "$keychain" >&2 || true
        fi
        case $status in
            Accepted)
                xcrun stapler staple "$target" >&2
                xcrun stapler validate "$target" >&2
                return 0
                ;;
            Invalid | Rejected) fail "the notary service rejected $(basename "$file")" ;;
        esac
    done
    fail "notarization of $(basename "$file") got no verdict"
}

# What build-release.sh made for this commit, at this version, for Apple silicon only.
# It signs ad hoc; everything is signed again below, once the CLI is inside the app.
step "building AeroSpace $version"
./build-release.sh --build-version "$version" --codesign-identity - --arch arm64 >&2

mkdir -p "$out"
rm -rf "${out:?}/$name" "$out/$name.dmg" "$out/$name.dmg.sha256"
stage=$out/$name
mkdir -p "$stage"
ditto .release/AeroSpace.app "$stage/AeroSpace.app"
app=$stage/AeroSpace.app
# The CLI lives in the app, so one signature and one notarization ticket cover both, and the
# ~/.local/bin/aerospace link install.sh makes follows the app through updates. Not in
# Contents/MacOS: aerospace and AeroSpace are the same name on a case-insensitive volume.
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/man/man1"
ditto .release/aerospace "$app/Contents/Helpers/aerospace"
cp .man/*.1 "$app/Contents/Resources/man/man1/"
ditto .shell-completion "$app/Contents/Resources/shell-completion"
ditto legal "$app/Contents/Resources/legal"
cp LICENSE.txt "$app/Contents/Resources/LICENSE.txt"
# The app updates itself with the installer it was released with (dev-docs/release.md "Updates").
cp install.sh "$app/Contents/Resources/install.sh"

step "signing AeroSpace.app ($identity)"
xattr -cr "$app"
for dylib in "$app"/Contents/Frameworks/*.dylib; do
    # Xcode copies the Swift runtime's back-deployment dylibs in universal, whatever ARCHS is.
    if [[ $(lipo -archs "$dylib") != arm64 ]]; then lipo "$dylib" -thin arm64 -output "$dylib"; fi
    sign "$dylib"
done
sign --options runtime --identifier bobko.aerospace.cli "$app/Contents/Helpers/aerospace"
sign --options runtime --entitlements "$entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
for code in "$app" "$app/Contents/Helpers/aerospace"; do
    details=$(codesign -d --verbose=4 "$code" 2>&1)
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "$details" ||
        fail "$(basename "$code") is not signed with the hardened runtime"
    if [[ $identity != - ]]; then
        grep -Fxq "Authority=$identity" <<< "$details" || fail "$(basename "$code") is not signed by $identity"
    fi
    if [[ $signing == notarized ]]; then
        grep -Fxq "TeamIdentifier=$APPLE_TEAM_ID" <<< "$details" ||
            fail "$(basename "$code") is not signed for team $APPLE_TEAM_ID"
    fi
done
if [[ $identity != - ]]; then
    ditto -c -k --keepParent "$app" "$tmp/AeroSpace.zip"
    notarize "$tmp/AeroSpace.zip" "$app"
fi
if [[ $signing == notarized ]]; then
    # By its path: script/setup.sh's PATH has no /usr/sbin.
    /usr/sbin/spctl --assess --type execute --verbose=4 "$app"
fi

ln -s /Applications "$stage/Applications"
dmg=$out/$name.dmg
step "creating $dmg"
hdiutil create -volname AeroSpace -srcfolder "$stage" -format UDZO -ov "$dmg" >&2
rm -rf "$stage"
if [[ $identity != - ]]; then
    sign "$dmg"
    codesign --verify --strict --verbose=2 "$dmg"
    notarize "$dmg" "$dmg"
fi
if [[ $signing == notarized ]]; then
    /usr/sbin/spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
fi

# Every check install.sh makes of a download, and more, on the .dmg as it will be uploaded.
hdiutil verify "$dmg" >&2
mkdir -p "$mount"
hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" > /dev/null
mounted=1
inside=$mount/AeroSpace.app
[[ $(readlink "$mount/Applications") == /Applications ]] || fail 'the .dmg has no Applications link'
codesign --verify --deep --strict "$inside"
for code in "$inside/Contents/MacOS/AeroSpace" "$inside/Contents/Helpers/aerospace" "$inside"/Contents/Frameworks/*.dylib; do
    archs=$(lipo -archs "$code")
    [[ $archs == arm64 ]] || fail "$(basename "$code") is \"$archs\", not arm64 alone"
done
for file in Info.plist Resources/default-config.toml Resources/LICENSE.txt Resources/legal/third-party-license Resources/install.sh \
    Resources/man/man1/aerospace.1 Resources/shell-completion/zsh/_aerospace \
    Resources/shell-completion/bash/aerospace Resources/shell-completion/fish/aerospace.fish; do
    [[ -e $inside/Contents/$file ]] || fail "the app has no Contents/$file"
done
if [[ $signing == notarized ]]; then
    xcrun stapler validate "$inside" >&2
fi
# The app and the CLI run from a copy, taken as install.sh takes it, and only once the .dmg is
# detached: macOS goes on reading a program on a volume after it exits, and the volume stays busy
# (v1.0.0's detach exited 16, 45 ms after the CLI ran from it).
installed=$tmp/installed/AeroSpace.app
ditto "$inside" "$installed"
if hdiutil detach "$mount" -quiet; then mounted=0; else step "couldn't detach $mount; cleanup forces it"; fi
commit=$(git rev-parse HEAD)
reported=$(plutil -extract CFBundleShortVersionString raw -o - "$installed/Contents/Info.plist")
[[ $reported == "$version" ]] || fail "the app's Info.plist says \"$reported\", not $version"
reported=$("$installed/Contents/MacOS/AeroSpace" --version)
[[ $reported == "$version $commit" ]] || fail "the app reports \"$reported\", not \"$version $commit\""
# The CLI also asks a running AeroSpace for its version; its own is the first line.
reported=$("$installed/Contents/Helpers/aerospace" --version 2> /dev/null | head -1)
[[ $reported == "aerospace CLI client version: $version $commit" ]] ||
    fail "the CLI reports \"$reported\", not $version $commit"

(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
step "$(cat "$out/$name.dmg.sha256")"

if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    {
        echo "dmg=$dmg"
        echo "sha256=$out/$name.dmg.sha256"
        echo "signing=$signing"
    } >> "$GITHUB_OUTPUT"
fi
echo "$dmg"
echo "$out/$name.dmg.sha256"
