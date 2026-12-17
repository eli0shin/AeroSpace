#!/bin/bash
# Installs or updates AeroSpace (eli0shin/AeroSpace) from its latest GitHub Release:
#
#   curl -fsSL https://raw.githubusercontent.com/eli0shin/AeroSpace/main/install.sh | bash
#
# The app goes in ~/Applications, the aerospace command is linked in ~/.local/bin, its man pages in
# ~/.local/share/man and its shell completions in ~/.local/share. A running AeroSpace is left
# running. dev-docs/release.md.
#
# The app carries this script and runs it for its own updates, with AEROSPACE_UPDATE set:
# `stage` downloads and checks AEROSPACE_VERSION into AEROSPACE_STAGE_DIR/<version>, and `swap`
# swaps that download in. dev-docs/release.md "Updates".
set -euo pipefail

repo=eli0shin/AeroSpace
release_url=${AEROSPACE_RELEASE_URL:-https://api.github.com/repos/$repo/releases/latest}
download_url=${AEROSPACE_DOWNLOAD_URL:-https://github.com/$repo/releases/download}
apps=${AEROSPACE_APP_DIR:-$HOME/Applications}
bin=${AEROSPACE_BIN_DIR:-$HOME/.local/bin}
man=${AEROSPACE_MAN_DIR:-${bin%/*}/share/man}
data=${AEROSPACE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}}
old_apps=${AEROSPACE_OLD_APP_DIR:-/Applications}
caskrooms=${AEROSPACE_CASKROOMS:-/opt/homebrew/Caskroom:/usr/local/Caskroom}
process=${AEROSPACE_PROCESS_NAME:-AeroSpace}
bundle_id=${AEROSPACE_BUNDLE_ID:-bobko.aerospace}
mode=${AEROSPACE_UPDATE:-install}
stage_dir=${AEROSPACE_STAGE_DIR:-}

say() { printf '%s\n' "$*"; }
fail() {
    say "aerospace: $*" >&2
    exit 1
}

case $mode in
    install) ;;
    stage | swap)
        [[ -n ${AEROSPACE_VERSION:-} && -n $stage_dir ]] ||
            fail "AEROSPACE_UPDATE=$mode needs AEROSPACE_VERSION and AEROSPACE_STAGE_DIR"
        ;;
    *) fail "AEROSPACE_UPDATE is \"$mode\": stage, swap or unset" ;;
esac

if ! os=$(uname -s 2> /dev/null) || ! arch=$(uname -m 2> /dev/null); then
    fail "needs uname, which every system ships; it isn't on PATH"
fi
# A shell under Rosetta reports x86_64; hw.optional.arm64 reports the hardware.
if [[ $os != Darwin ]] || [[ $arch != arm64 && $(sysctl -n hw.optional.arm64 2> /dev/null || true) != 1 ]]; then
    [[ $mode == install ]] || fail "macOS on Apple silicon only; can't $mode an update on $os/$arch"
    say "aerospace: macOS on Apple silicon only; skipping install on $os/$arch."
    exit 0
fi
for tool in curl shasum hdiutil ditto codesign plutil; do
    command -v "$tool" > /dev/null 2>&1 || fail "needs $tool, which macOS ships; it isn't on PATH"
done

app=$apps/AeroSpace.app
cli=$app/Contents/Helpers/aerospace
tmp=$(mktemp -d "${TMPDIR:-/tmp}/aerospace-install.XXXXXX")
mount=$tmp/mount
partial=
cleanup() {
    if [[ -d $mount ]]; then hdiutil detach "$mount" -quiet -force 2> /dev/null || true; fi
    rm -rf "$tmp"
    if [[ -n $partial ]]; then rm -rf "$partial"; fi
}
trap cleanup EXIT

github_token() {
    [[ $release_url == https://api.github.com/* ]] || return 0
    command -v gh > /dev/null 2>&1 || return 0
    local token
    token=$(GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 gh auth token --hostname github.com 2> /dev/null) ||
        return 0
    if [[ $token =~ ^[[:graph:]]+$ ]]; then printf '%s\n' "$token"; fi
}

# GitHub allows 60 requests an hour without a token; with gh's, the request counts against Eli's.
# A token GitHub refuses (curl exits 22) is dropped and the request made again without it.
read_release() {
    local token status=0
    token=$(github_token)
    if [[ -n $token ]]; then
        printf 'Authorization: Bearer %s\n' "$token" |
            curl -fsSL -H 'Accept: application/vnd.github+json' -H @- "$release_url" -o "$tmp/release.json" ||
            status=$?
        [[ $status == 22 ]] || return "$status"
    fi
    curl -fsSL -H 'Accept: application/vnd.github+json' "$release_url" -o "$tmp/release.json"
}

version=${AEROSPACE_VERSION:-}
if [[ -z $version ]]; then
    read_release || fail "can't read the latest release from $release_url"
    tag=$(plutil -extract tag_name raw -o - "$tmp/release.json" 2> /dev/null) ||
        fail "the latest release at $release_url has no tag_name"
    version=${tag#v}
fi
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "\"$version\" isn't a version"
name=aerospace-$version-macos.dmg

# The designated requirement macOS checks the Accessibility permission against: the Developer ID's
# team for a signed build, the code's own hash for an ad hoc one.
requirement() {
    # An ad hoc signature's requirement is implicit, which codesign prints commented out.
    codesign -d -r- "$1" 2> /dev/null | sed -n -E 's/^(# )?designated => //p'
}

# This release's AeroSpace, whole and validly signed: the app, and the CLI inside it.
is_version() {
    [[ -x $1/Contents/Helpers/aerospace ]] || return 1
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2> /dev/null) == "$bundle_id" ]] ||
        return 1
    [[ $(plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2> /dev/null) == "$version" ]] ||
        return 1
    codesign --verify --deep --strict "$1" 2> /dev/null
}

download() {
    say "Downloading AeroSpace $version..."
    curl -fsSL "$download_url/v$version/$name" -o "$tmp/$name" ||
        fail "can't download $name from $download_url/v$version (a new release's build takes a while; try again later)"
    curl -fsSL "$download_url/v$version/$name.sha256" -o "$tmp/$name.sha256" ||
        fail "can't download $name.sha256 from $download_url/v$version"

    local want have
    want=$(awk 'NR == 1 { print $1 }' "$tmp/$name.sha256")
    [[ $want =~ ^[0-9a-f]{64}$ ]] || fail "$name.sha256 holds no SHA-256"
    have=$(shasum -a 256 "$tmp/$name" | awk '{ print $1 }')
    [[ $have == "$want" ]] ||
        fail "$name doesn't match its checksum (got $have, expected $want): the download is damaged; nothing was installed"

    mkdir -p "$mount"
    hdiutil attach "$tmp/$name" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet ||
        fail "can't open $name"
    [[ -d $mount/AeroSpace.app ]] || fail "$name has no AeroSpace.app"
    is_version "$mount/AeroSpace.app" || fail "AeroSpace.app in $name isn't a validly signed AeroSpace $version"
    ditto "$mount/AeroSpace.app" "$1" || fail "can't copy AeroSpace.app out of $name"
    if hdiutil detach "$mount" -quiet 2> /dev/null; then rmdir "$mount"; fi
}

# Beside the old app, then two renames, so a running AeroSpace keeps running.
swap() {
    mkdir -p "$apps" || fail "can't create $apps"
    [[ -w $apps ]] || fail "can't write to $apps; set AEROSPACE_APP_DIR to a folder you can"
    rm -rf "$app.new" "$app.old"
    mv "$1" "$app.new" || fail "can't move AeroSpace.app into $apps"
    if [[ -e $app ]]; then mv "$app" "$app.old"; fi
    mv "$app.new" "$app"
    rm -rf "$app.old"
    codesign --verify --deep --strict "$app" || fail "$app isn't validly signed after the move"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app" ||
        true
    say "Installed AeroSpace $version at $app."
}

link_cli() {
    mkdir -p "$bin" || fail "can't create $bin"
    if [[ -d $bin/aerospace && ! -L $bin/aerospace ]]; then
        fail "can't link $bin/aerospace: it's a folder"
    fi
    ln -sfn "$cli" "$bin/aerospace"
    say "Linked $bin/aerospace."

    # `man` looks in ../share/man of each folder on PATH, so these need no MANPATH.
    local pages=$app/Contents/Resources/man/man1 page link
    mkdir -p "$man/man1" || fail "can't create $man/man1"
    for link in "$man"/man1/aerospace*.1; do
        if [[ -L $link && ! -e $link && $(readlink "$link") == "$pages"/* ]]; then rm -f "$link"; fi
    done
    for page in "$pages"/*.1; do
        [[ -e $page ]] || continue
        link=$man/man1/${page##*/}
        if [[ -e $link && ! -L $link ]]; then continue; fi
        ln -sfn "$page" "$link"
    done

    # fish and bash-completion look in these with no setup; zsh only with the folder on fpath.
    local completions=$app/Contents/Resources/shell-completion
    link_completion "$completions/fish/aerospace.fish" "$data/fish/vendor_completions.d/aerospace.fish"
    link_completion "$completions/bash/aerospace" "$data/bash-completion/completions/aerospace"
    link_completion "$completions/zsh/_aerospace" "$data/zsh/site-functions/_aerospace"
}

# link_completion <file> <link>: links <link> to <file> in the app, leaving a file of Eli's own at
# <link>, and removing the link when this version has no <file>.
link_completion() {
    local file=$1 link=$2
    if [[ -e $link && ! -L $link ]]; then return; fi
    if [[ ! -e $file ]]; then
        if [[ -L $link && $(readlink "$link") == "$file" ]]; then rm -f "$link"; fi
        return
    fi
    mkdir -p "${link%/*}" || fail "can't create ${link%/*}"
    ln -sfn "$file" "$link"
}

# Homebrew's upstream cask, and another AeroSpace in /Applications: a copy of this release (dragged
# from its .dmg, with the same signature) is removed; anything else is left, with a word.
other_copies() {
    local old=$old_apps/AeroSpace.app cask="" room dir rooms
    # A cask's folder is named for its token: aerospace, or a pinned one such as aerospace@0.21.3.
    IFS=: read -r -a rooms <<< "$caskrooms"
    for room in "${rooms[@]}"; do
        for dir in "$room"/aerospace "$room"/aerospace@*; do
            if [[ -n $room && -d $dir ]]; then cask=$dir; fi
        done
    done
    if [[ -n $cask ]]; then
        say ""
        say "Homebrew's ${cask##*/} cask (upstream AeroSpace, $cask) is still installed, and its own"
        say "aerospace command with it. Quit AeroSpace, run \`brew uninstall --cask ${cask##*/}\` and take it"
        say "out of your Brewfile, then open $app."
    elif [[ -e $old && $(cd "$old_apps" && pwd -P) != "$(cd "$apps" && pwd -P)" ]]; then
        if [[ $after != *cdhash* && $(requirement "$old") == "$after" ]] &&
            mv "$old" "$old_apps/.AeroSpace.app.removing.$$" 2> /dev/null; then
            if rm -rf "$old_apps/.AeroSpace.app.removing.$$" 2> /dev/null; then
                say "Removed the older copy at $old."
            else
                say "aerospace: removing the older copy at $old needs sudo for some of it; what's left is at $old_apps/.AeroSpace.app.removing.$$" >&2
            fi
        else
            say ""
            say "Another AeroSpace is at $old. Quit AeroSpace, remove it (rm -rf '$old'), then open $app."
        fi
    fi
}

# Whether macOS will ask for the Accessibility permission again: an ad hoc build, or a signature
# other than the one replaced.
permission_notes() {
    if [[ $after == *cdhash* ]]; then
        say ""
        say "This build is signed ad hoc, not with a Developer ID, so macOS asks for AeroSpace's"
        say "Accessibility permission again after every install."
    fi
    if [[ $after == *cdhash* || $before != "$after" ]]; then
        say ""
        say "macOS hasn't given this signature of AeroSpace the Accessibility permission yet, so grant it once:"
        say "open $app, and when it asks, turn AeroSpace on in System Settings > Privacy & Security >"
        say "Accessibility. If an AeroSpace is already listed there, remove it with - first. Updates signed"
        say "the same way keep the permission."
    fi
}

before=
if [[ -d $app ]]; then before=$(requirement "$app"); fi

case $mode in
    stage)
        staged=$stage_dir/$version
        if is_version "$staged/AeroSpace.app"; then
            say "AeroSpace $version is downloaded already."
        else
            mkdir -p "$stage_dir" || fail "can't create $stage_dir"
            partial=$(mktemp -d "$stage_dir/.partial.XXXXXX") || fail "can't create a folder in $stage_dir"
            download "$partial/AeroSpace.app"
            rm -rf "$staged"
            mv "$partial" "$staged" || fail "can't move the download into $staged"
            partial=
            say "Downloaded AeroSpace $version to $staged."
        fi
        # Only one download is kept: older ones, and any a stopped run left half done.
        for other in "$stage_dir"/* "$stage_dir"/.partial.*; do
            if [[ $other != "$staged" && -d $other ]]; then rm -rf "$other"; fi
        done
        exit 0
        ;;
    swap)
        # The app restarts on what this swaps in, so the notes go to stderr, which it passes on.
        staged=$stage_dir/$version/AeroSpace.app
        is_version "$staged" || fail "$staged isn't a validly signed AeroSpace $version; download it again"
        swap "$staged"
        rm -rf "${staged%/*}"
        after=$(requirement "$app")
        link_cli
        {
            other_copies
            permission_notes
        } >&2
        exit 0
        ;;
esac

replaced=
if is_version "$app"; then
    say "AeroSpace $version is already installed at $app."
else
    download "$tmp/AeroSpace.app"
    swap "$tmp/AeroSpace.app"
    replaced=1
fi
after=$(requirement "$app")
link_cli

case ":$PATH:" in
    *":$bin:"*)
        found=$(command -v aerospace || true)
        if [[ -n $found && $found != "$bin/aerospace" ]]; then
            say ""
            say "\`aerospace\` on your PATH is $found, which comes before $bin/aerospace."
        fi
        ;;
    *)
        say ""
        say "$bin is not on PATH. Add it to your shell's profile to use the aerospace command:"
        say "  export PATH=\"$bin:\$PATH\""
        ;;
esac

other_copies

if [[ -n $replaced ]]; then
    permission_notes
    if pgrep -x "$process" > /dev/null 2>&1; then
        say ""
        say "AeroSpace is still running the version it started with. Quit it and open $app to run $version."
    fi
fi
