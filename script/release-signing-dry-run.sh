#!/usr/bin/env bash
# Runs script/release-macos.sh's Developer ID path with a throwaway self-signed "Developer ID
# Application" certificate, up to notarization, which only a real Developer ID can pass, and checks
# what it signed. dev-docs/release.md.
#
# Usage: script/release-signing-dry-run.sh [<out-dir>]   (default .release/dist-dry-run)
set -euo pipefail

[[ $(uname -s) == Darwin ]] || { echo 'release-signing-dry-run needs macOS.' >&2; exit 1; }
cd "$(dirname "$0")/.."
out=${1:-.release/dist-dry-run}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/aerospace-dry-run.XXXXXX")
mount=$tmp/mount
cleanup() {
    if [[ -d $mount ]]; then hdiutil detach "$mount" -quiet 2> /dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT

team=DRYRUN0000
identity="Developer ID Application: AeroSpace dry run ($team)"
password=$(/usr/bin/openssl rand -base64 24)

cat > "$tmp/cert.cnf" << CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $identity
OU = $team
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -config "$tmp/cert.cnf" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2> /dev/null
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -passout "pass:$password" -out "$tmp/cert.p12"

paths=$({
    DEVELOPMENT_ID_CERTIFICATE_BASE64=$(base64 < "$tmp/cert.p12") \
        DEVELOPMENT_ID_CERTIFICATE_PASSWORD=$password \
        DEVELOPER_ID_APPLICATION_IDENTITY=$identity \
        APPLE_TEAM_ID=$team \
        NOTARY_APPLE_ID=dry-run@example.invalid \
        NOTARY_APP_SPECIFIC_PASSWORD=dry-run \
        RELEASE_SKIP_NOTARIZE=1 \
        ./script/release-macos.sh "$out" 2>&1 >&3 | tee "$tmp/log" >&2
} 3>&1)
dmg=$(sed -n 1p <<< "$paths")
sha256=$(sed -n 2p <<< "$paths")
name=$(basename "$dmg")

expected="skipping notarization: would notarize AeroSpace.zip and staple AeroSpace.app
creating $dmg
skipping notarization: would notarize $name and staple $name"
actual=$(sed -n -E 's/^release-macos: ((skipping notarization:|creating) .*)$/\1/p' "$tmp/log")
[[ $actual == "$expected" ]] || {
    printf 'dry run: notarization steps were\n%s\nnot\n%s\n' "$actual" "$expected" >&2
    exit 1
}

mkdir -p "$mount"
hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" > /dev/null
app=$mount/AeroSpace.app
for code in "$dmg" "$app" "$app/Contents/Helpers/aerospace" "$app"/Contents/Frameworks/*.dylib; do
    details=$(codesign -d --verbose=4 "$code" 2>&1)
    grep -Fxq "Authority=$identity" <<< "$details" || { echo "dry run: $code is not signed by the dry-run identity" >&2; exit 1; }
    grep -q '^Timestamp=' <<< "$details" || { echo "dry run: $code has no secure timestamp" >&2; exit 1; }
    case $code in
        "$app" | */aerospace)
            grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "$details" ||
                { echo "dry run: $code has no hardened runtime" >&2; exit 1; }
            ;;
    esac
done
(cd "$(dirname "$sha256")" && shasum -a 256 -c "$(basename "$sha256")")

echo "release-signing-dry-run: PASS $dmg"
