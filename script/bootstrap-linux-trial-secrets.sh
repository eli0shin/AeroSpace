#!/usr/bin/env bash
# Sets up what the Linux release trial (ticket 017, .github/workflows/trial-linux-release.yml) needs
# beyond the six signing secrets script/bootstrap-release-secrets.sh already set. Eli runs it once,
# on a Mac with Xcode:
#
#   1. Copies the part of Xcode that xtool builds with (the macOS, iOS and simulator SDKs and the
#      Swift and clang resources: 1.9 GB unpacked on Linux, 0.6 GB on APFS, which compresses it,
#      and about 250 MB as the zstd tarball pushed) from Xcode.app into a private repository,
#      eli0shin/xcode-sdk, in parts under GitHub's 100 MB file limit. It builds nothing.
#   2. Gives that repository a read-only deploy key and puts the key in AeroSpace's signed-release
#      environment as XCODE_SDK_DEPLOY_KEY, so only runs on main can fetch it.
#   3. Puts an App Store Connect API key in signed-release (APP_STORE_CONNECT_API_KEY_ID,
#      APP_STORE_CONNECT_API_ISSUER_ID, APP_STORE_CONNECT_API_KEY_P8) for notarizing from Linux.
#
# Usage: script/bootstrap-linux-trial-secrets.sh <AuthKey_XXXXXXXXXX.p8> [<Xcode.app>]
set -euo pipefail

repo=eli0shin/AeroSpace
sdk_repo=eli0shin/xcode-sdk
environment=signed-release
p8='' xcode=/Applications/Xcode.app
case ${1:-} in -h | --help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
(($# >= 1 && $# <= 2)) || { echo 'usage: script/bootstrap-linux-trial-secrets.sh <AuthKey_XXXXXXXXXX.p8> [<Xcode.app>]' >&2; exit 2; }
p8=$1
[[ $# == 2 ]] && xcode=$2

fail() {
    echo "bootstrap-linux-trial-secrets: $*" >&2
    exit 1
}
say() { printf '%s\n' "$*" >&2; }
ask() {
    local answer
    read -r -p "$2${3:+ [$3]}: " answer </dev/tty
    printf -v "$1" '%s' "${answer:-${3:-}}"
}

[[ $(uname -s) == Darwin ]] || fail 'needs macOS, with Xcode'
for tool in gh git zstd ssh-keygen shasum split plutil; do
    command -v "$tool" >/dev/null || fail "needs $tool (zstd: brew install zstd)"
done
gh auth status >/dev/null 2>&1 || fail 'gh is not signed in: run "gh auth login" first'
gh repo view "$repo" --json name >/dev/null || fail "gh can't see $repo"

# The App Store Connect API key
[[ -f $p8 ]] || fail "no such file: $p8"
key=$(<"$p8")
[[ $key == *'-----BEGIN PRIVATE KEY-----'*'-----END PRIVATE KEY-----'* ]] ||
    fail "$p8 isn't an App Store Connect API key (.p8): no PRIVATE KEY block"
/usr/bin/openssl pkey -noout 2>/dev/null <<<"$key" || fail "$p8's private key doesn't parse"
default_id=
[[ $(basename "$p8") =~ ^AuthKey_([A-Z0-9]{10})\.p8$ ]] && default_id=${BASH_REMATCH[1]}

# Xcode
[[ -f $xcode/Contents/version.plist ]] || fail "$xcode isn't an Xcode.app"
xcode_version=$(plutil -extract CFBundleShortVersionString raw -o - "$xcode/Contents/version.plist")
xcode_build=$(plutil -extract ProductBuildVersion raw -o - "$xcode/Contents/version.plist")
sdk_dir=$xcode_version-$xcode_build

# The signed-release environment must stay main-only: the secrets below are only safe there.
gh api "repos/$repo/environments/$environment" >/dev/null 2>&1 ||
    fail "$repo has no $environment environment: run script/bootstrap-release-secrets.sh first"
policies=$(gh api "repos/$repo/environments/$environment/deployment-branch-policies" \
    --jq '.branch_policies[] | "\(.type) \(.name)"' 2>/dev/null || true)
[[ $policies == 'branch main' ]] ||
    fail "$repo's $environment environment doesn't let only main deploy: run script/bootstrap-release-secrets.sh to put that back"

say 'App Store Connect API key: a team key, App Store Connect > Users and Access > Integrations >'
say 'App Store Connect API > Team Keys. Developer access is enough to notarize.'
key_id='' issuer_id='' confirm=''
ask key_id 'Key ID' "$default_id"
[[ $key_id =~ ^[A-Z0-9]{10}$ ]] || fail "$key_id is not a 10-character key ID"
say 'Issuer ID: a UUID, above the list of team keys on the same page.'
ask issuer_id 'Issuer ID'
[[ $issuer_id =~ ^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$ ]] || fail "$issuer_id is not an issuer ID (a UUID)"

say ''
say "This will:"
say "  - copy Xcode $xcode_version ($xcode_build)'s SDKs and Swift resources from $xcode"
say "    into the private repository $sdk_repo, folder $sdk_dir (creating the repository if needed)"
say "  - add a read-only deploy key to $sdk_repo"
say "  - set in $repo's $environment environment:"
say '      XCODE_SDK_DEPLOY_KEY             the deploy key'"'"'s private half'
say "      APP_STORE_CONNECT_API_KEY_ID     $key_id"
say "      APP_STORE_CONNECT_API_ISSUER_ID  $issuer_id"
say "      APP_STORE_CONNECT_API_KEY_P8     the contents of $(basename "$p8")"
ask confirm 'Go ahead? (y/N)'
[[ $confirm == [yY]* ]] || fail 'nothing done'

tmp=$(mktemp -d "${TMPDIR:-/tmp}/aerospace-linux-trial.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. The private repository and the SDK in it
if visibility=$(gh repo view "$sdk_repo" --json visibility --jq .visibility 2>/dev/null); then
    [[ $visibility == PRIVATE ]] || fail "$sdk_repo exists and is $visibility, not private: Xcode's files can't go there"
else
    say "Creating the private repository $sdk_repo."
    gh repo create "$sdk_repo" --private --description "Xcode SDKs for building eli0shin's macOS apps on Linux. Private." >/dev/null
fi

# What xtool keeps of Xcode (xtool's SlimXcode.swift rules), plus the Swift back-deployment
# libraries the app bundles (swift-5.0, swift-5.5, swift-6.2 for macOS).
say "Listing the parts of $xcode xtool uses."
list=$tmp/files.txt
(
    cd "$(dirname "$xcode")"
    app=$(basename "$xcode")
    developer=$app/Contents/Developer
    lib=$developer/Toolchains/XcodeDefault.xctoolchain/usr/lib
    echo "$app/Contents/Info.plist"
    echo "$app/Contents/version.plist"
    for dir in "$lib"/swift/*; do
        if [[ -d $dir && ! -L $dir ]]; then
            for entry in "$dir"/*; do [[ $(basename "$entry") == prebuilt-modules ]] || echo "$entry"; done
        else
            echo "$dir"
        fi
    done
    echo "$lib/swift_static"
    echo "$lib/clang"
    for version in 5.0 5.5 6.2; do [[ -d $lib/swift-$version/macosx ]] && echo "$lib/swift-$version/macosx"; done
    for platform in iPhoneOS iPhoneSimulator MacOSX; do
        p=$developer/Platforms/$platform.platform
        echo "$p/Info.plist"
        echo "$p/version.plist"
        for sub in SDKs Library/Frameworks Library/PrivateFrameworks usr/lib; do
            [[ -e $p/Developer/$sub ]] && echo "$p/Developer/$sub"
        done
    done
) >"$list"

say "Cloning $sdk_repo."
git -c credential.helper='!gh auth git-credential' clone --quiet "https://github.com/$sdk_repo.git" "$tmp/repo" 2>/dev/null ||
    { mkdir -p "$tmp/repo" && git -C "$tmp/repo" init --quiet -b main; }
if [[ -d $tmp/repo/$sdk_dir ]]; then
    say "$sdk_repo already has $sdk_dir; not copying it again."
else
    say "Packing $sdk_dir (a few minutes)."
    mkdir -p "$tmp/repo/$sdk_dir"
    (cd "$(dirname "$xcode")" && COPYFILE_DISABLE=1 tar --no-mac-metadata -cf - -T "$list") |
        zstd -T0 -12 -q |
        (cd "$tmp/repo/$sdk_dir" && split -b 95m - Xcode.tar.zst.part-)
    (cd "$tmp/repo/$sdk_dir" && shasum -a 256 Xcode.tar.zst.part-* >SHA256SUMS)
    cat >"$tmp/repo/$sdk_dir/README.md" <<EOF
# Xcode $xcode_version ($xcode_build), the part xtool builds with

Unpack: \`cat Xcode.tar.zst.part-* | zstd -d | tar -xf -\` gives \`$(basename "$xcode")\`; point \`XTL_XCODE_APP\` at it.
Written by eli0shin/AeroSpace's script/bootstrap-linux-trial-secrets.sh.
EOF
    git -C "$tmp/repo" add "$sdk_dir"
    git -C "$tmp/repo" -c user.name="$(git config user.name || echo eli0shin)" -c user.email="$(git config user.email || echo eli0shin@users.noreply.github.com)" \
        commit --quiet -m "Xcode $xcode_version ($xcode_build) SDKs and Swift resources"
    say "Pushing $(du -sh "$tmp/repo/$sdk_dir" | cut -f1) to $sdk_repo."
    git -C "$tmp/repo" -c credential.helper='!gh auth git-credential' push --quiet \
        "https://github.com/$sdk_repo.git" HEAD:main
fi

# 2. The deploy key
say "Adding a read-only deploy key to $sdk_repo."
ssh-keygen -q -t ed25519 -N '' -C "$repo $environment" -f "$tmp/deploy-key"
gh repo deploy-key add "$tmp/deploy-key.pub" --repo "$sdk_repo" --title "$repo $environment ($(date +%F))" >/dev/null

# 3. The secrets
set_secret() { printf '%s' "$2" | gh secret set "$1" --env "$environment" --repo "$repo"; }
set_secret XCODE_SDK_DEPLOY_KEY "$(<"$tmp/deploy-key")"
set_secret APP_STORE_CONNECT_API_KEY_ID "$key_id"
set_secret APP_STORE_CONNECT_API_ISSUER_ID "$issuer_id"
set_secret APP_STORE_CONNECT_API_KEY_P8 "$key"

say ''
gh secret list --env "$environment" --repo "$repo" >&2
say ''
say "Done. Delete $p8 now. Once the trial workflow is on main:"
say "  gh workflow run trial-linux-release.yml --repo $repo -f xcode=$sdk_dir"
