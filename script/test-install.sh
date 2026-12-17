#!/usr/bin/env bash
# Tests install.sh against releases made here, with stand-in apps, served from file:// URLs.
# Nothing outside a temporary folder is touched: no ~/Applications, no ~/.local/bin, no
# LaunchServices entry for AeroSpace's real bundle identifier. dev-docs/release.md.
set -euo pipefail
cd "$(dirname "$0")/.."

script=$PWD/install.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/aerospace-test-install.XXXXXX")
trap 'rm -rf "$work"' EXIT
test_id=bobko.aerospace.install-test
same='designated => identifier "bobko.aerospace.install-test"'
other='designated => identifier "bobko.aerospace.install-test" or identifier "bobko.aerospace.other"'

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
# The completion test runs fish, Eli's shell; CI installs it.
fish=$(command -v fish) || fail 'needs fish (brew install fish)'

# A stand-in AeroSpace.app: real Mach-O binaries, so codesign seals them as nested code.
# requirement: a designated requirement (a stable signature, as a Developer ID's), or "" for
# plain ad hoc, whose requirement is the code's hash.
fake_app() {
    local dir=$1 version=$2 requirement=$3
    local app=$dir/AeroSpace.app
    local completions=$app/Contents/Resources/shell-completion
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources/man/man1" \
        "$completions/fish" "$completions/zsh" "$completions/bash"
    cp /usr/bin/true "$app/Contents/MacOS/AeroSpace"
    cp /bin/echo "$app/Contents/Helpers/aerospace"
    codesign --remove-signature "$app/Contents/MacOS/AeroSpace" "$app/Contents/Helpers/aerospace"
    echo "page" > "$app/Contents/Resources/man/man1/aerospace.1"
    echo "page" > "$app/Contents/Resources/man/man1/aerospace-focus.1"
    echo "complete -c aerospace -f -a install-test-completion-$version" > "$completions/fish/aerospace.fish"
    echo "#compdef aerospace" > "$completions/zsh/_aerospace"
    echo "complete -W install-test-completion aerospace" > "$completions/bash/aerospace"
    cat > "$app/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AeroSpace</string>
<key>CFBundleIdentifier</key><string>$test_id</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
</dict></plist>
EOF
    codesign --sign - "$app/Contents/Helpers/aerospace"
    if [[ -n $requirement ]]; then
        codesign --sign - -r="$requirement" "$app"
    else
        codesign --sign - "$app"
    fi
}

# make_dmg <stage> <release> <version>: the release's download/v<version>/aerospace-<version>-macos.dmg
# of <stage> and its .sha256, and api/latest.json naming it the latest. hdiutil create now and then
# fails with "Resource busy", so it's tried up to five times.
make_dmg() {
    local stage=$1 release=$2 version=$3 attempt
    local files=$release/download/v$version name=aerospace-$version-macos.dmg
    mkdir -p "$files" "$release/api"
    for attempt in 1 2 3 4 5; do
        if hdiutil create -volname AeroSpace -srcfolder "$stage" -format UDZO -ov "$files/$name" > /dev/null 2>&1; then
            break
        fi
        ((attempt < 5)) || fail "hdiutil create failed for $name"
        sleep "$attempt"
    done
    (cd "$files" && shasum -a 256 "$name" > "$name.sha256")
    printf '{"tag_name": "v%s", "assets": []}\n' "$version" > "$release/api/latest.json"
}

# A release of a stand-in app (see fake_app), made once per version, requirement and name.
make_release() {
    local version=$1 requirement=$2
    local dir=$work/release-$version-${3:-same}
    if [[ -d $dir ]]; then echo "$dir"; return; fi
    mkdir -p "$dir/stage"
    fake_app "$dir/stage" "$version" "$requirement"
    ln -s /Applications "$dir/stage/Applications"
    make_dmg "$dir/stage" "$dir" "$version"
    echo "$dir"
}

# install <root> <release> [VAR=value...]: runs install.sh with its folders in <root>.
install() {
    local root=$1 release=$2
    shift 2
    mkdir -p "$root/home" "$root/old-apps"
    env -i HOME="$root/home" TMPDIR="$root" PATH="${TEST_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}" \
        AEROSPACE_RELEASE_URL="file://$release/api/latest.json" \
        AEROSPACE_DOWNLOAD_URL="file://$release/download" \
        AEROSPACE_OLD_APP_DIR="$root/old-apps" \
        AEROSPACE_CASKROOMS="$root/caskroom" \
        AEROSPACE_PROCESS_NAME="aerospace-install-test-$$" \
        AEROSPACE_BUNDLE_ID=$test_id \
        "$@" bash "$script" > "$root/out" 2>&1
}

app_version() { plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist"; }
said() { grep -Fq -- "$2" "$1/out" || fail "$3: install.sh didn't say \"$2\":"$'\n'"$(cat "$1/out")"; }
not_said() { ! grep -Fq -- "$2" "$1/out" || fail "$3: install.sh said \"$2\":"$'\n'"$(cat "$1/out")"; }

passed=0
run() {
    local name=$1
    "$name"
    passed=$((passed + 1))
    echo "ok: $name"
}

# completes <root> <version>: fish, as on Eli's Macs with ~/.local/bin on PATH and no config of
# its own, completes `aerospace ` with the stand-in completion of <version>.
completes() {
    local root=$1 version=$2 got
    got=$(cd "$root" && env -i HOME="$root/home" PATH="$root/home/.local/bin:/usr/bin:/bin" "$fish" -c 'complete -C "aerospace "') ||
        fail "fish failed: $got"
    [[ $got == "install-test-completion-$version" ]] || fail "fish completed \`aerospace \` with: $got"
}

it_installs_the_latest_release_and_links_the_cli_man_pages_and_completions() {
    local root=$work/latest release
    release=$(make_release 9.9.9 "$same")
    install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    local app=$root/home/Applications/AeroSpace.app
    [[ $(app_version "$app") == 9.9.9 ]] || fail 'not 9.9.9'
    [[ $(readlink "$root/home/.local/bin/aerospace") == "$app/Contents/Helpers/aerospace" ]] || fail 'no CLI link'
    [[ $(readlink "$root/home/.local/share/man/man1/aerospace-focus.1") == "$app/Contents/Resources/man/man1/aerospace-focus.1" ]] ||
        fail 'no man page link'
    local completions=$app/Contents/Resources/shell-completion data=$root/home/.local/share
    [[ $(readlink "$data/fish/vendor_completions.d/aerospace.fish") == "$completions/fish/aerospace.fish" ]] ||
        fail 'no fish completion link'
    [[ $(readlink "$data/bash-completion/completions/aerospace") == "$completions/bash/aerospace" ]] ||
        fail 'no bash completion link'
    [[ $(readlink "$data/zsh/site-functions/_aerospace") == "$completions/zsh/_aerospace" ]] ||
        fail 'no zsh completion link'
    completes "$root" 9.9.9
    said "$root" "Installed AeroSpace 9.9.9 at $app." 'first install'
    said "$root" 'grant it once' 'first install'
    said "$root" "$root/home/.local/bin is not on PATH" 'first install'
    not_said "$root" 'ad hoc' 'first install'
    not_said "$root" 'still running' 'first install'

    install "$root" "$release" || fail "second run failed: $(cat "$root/out")"
    said "$root" "AeroSpace 9.9.9 is already installed at $app." 'second run'
    not_said "$root" 'Downloading' 'second run'
    not_said "$root" 'grant it once' 'second run'
    completes "$root" 9.9.9
}

it_updates_an_older_install_and_keeps_the_permission_of_the_same_signature() {
    local root=$work/update release
    mkdir -p "$root/home/Applications" "$root/home/.local/share/man/man1"
    fake_app "$root/home/Applications" 9.9.8 "$same"
    # A page the older version had and this one doesn't, and a page of another tool.
    ln -s "$root/home/Applications/AeroSpace.app/Contents/Resources/man/man1/aerospace-gone.1" \
        "$root/home/.local/share/man/man1/aerospace-gone.1"
    echo mine > "$root/home/.local/share/man/man1/aerospace-mine.1"
    release=$(make_release 9.9.9 "$same")
    install "$root" "$release" || fail "update failed: $(cat "$root/out")"
    [[ $(app_version "$root/home/Applications/AeroSpace.app") == 9.9.9 ]] || fail 'not updated'
    [[ ! -e $root/home/Applications/AeroSpace.app.old && ! -e $root/home/Applications/AeroSpace.app.new ]] ||
        fail 'left the swap behind'
    [[ ! -L $root/home/.local/share/man/man1/aerospace-gone.1 ]] || fail "kept the old version's page"
    [[ $(cat "$root/home/.local/share/man/man1/aerospace-mine.1") == mine ]] || fail "touched a file it didn't link"
    not_said "$root" 'grant it once' 'same signature'
}

it_keeps_the_completions_linked_through_an_update_and_leaves_files_of_elis_own() {
    local root=$work/completions
    local data=$root/home/.local/share completions=$root/home/Applications/AeroSpace.app/Contents/Resources/shell-completion
    install "$root" "$(make_release 9.9.8 "$same")" || fail "install of 9.9.8 failed: $(cat "$root/out")"
    completes "$root" 9.9.8
    install "$root" "$(make_release 9.9.9 "$same")" || fail "update failed: $(cat "$root/out")"
    completes "$root" 9.9.9

    # A version without the zsh completion, and a bash completion of Eli's own.
    local release=$work/completions-release stage=$work/completions-release/stage
    mkdir -p "$stage"
    fake_app "$stage" 9.9.10 "$same"
    rm "$stage/AeroSpace.app/Contents/Resources/shell-completion/zsh/_aerospace"
    codesign --force --sign - -r="$same" "$stage/AeroSpace.app" 2> /dev/null
    make_dmg "$stage" "$release" 9.9.10
    rm "$data/bash-completion/completions/aerospace"
    echo mine > "$data/bash-completion/completions/aerospace"
    install "$root" "$release" || fail "update to 9.9.10 failed: $(cat "$root/out")"
    completes "$root" 9.9.10
    [[ ! -L $data/zsh/site-functions/_aerospace ]] || fail "kept the link to the zsh completion 9.9.10 hasn't"
    [[ $(cat "$data/bash-completion/completions/aerospace") == mine ]] || fail "replaced Eli's bash completion"
    [[ $(readlink "$data/fish/vendor_completions.d/aerospace.fish") == "$completions/fish/aerospace.fish" ]] ||
        fail 'no fish completion link'
}

it_says_to_grant_the_permission_when_the_signature_changes() {
    local root=$work/resign release
    mkdir -p "$root/home/Applications"
    fake_app "$root/home/Applications" 9.9.8 "$other"
    release=$(make_release 9.9.9 "$same")
    install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    said "$root" 'grant it once' 'another signature'
}

it_says_an_ad_hoc_build_needs_the_permission_after_every_install() {
    local root=$work/adhoc release
    release=$(make_release 9.9.9 "" adhoc)
    install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    said "$root" 'signed ad hoc' 'ad hoc'
    said "$root" 'grant it once' 'ad hoc'
}

it_installs_nothing_from_a_download_that_fails_its_checksum() {
    local root=$work/damaged release
    release=$work/damaged-release
    ditto "$(make_release 9.9.9 "$same")" "$release"
    printf '%064d  aerospace-9.9.9-macos.dmg\n' 0 > "$release/download/v9.9.9/aerospace-9.9.9-macos.dmg.sha256"
    if install "$root" "$release"; then fail 'a damaged download installed'; fi
    said "$root" "doesn't match its checksum" 'damaged'
    [[ ! -e $root/home/Applications/AeroSpace.app && ! -e $root/home/.local/bin/aerospace ]] || fail 'installed something'
}

it_refuses_an_app_that_isnt_validly_signed() {
    local root=$work/unsigned release=$work/unsigned-release
    local stage=$release/stage
    mkdir -p "$stage"
    fake_app "$stage" 9.9.9 "$same"
    echo tampered >> "$stage/AeroSpace.app/Contents/Resources/man/man1/aerospace.1"
    make_dmg "$stage" "$release" 9.9.9
    if install "$root" "$release"; then fail 'a tampered app installed'; fi
    said "$root" "isn't a validly signed AeroSpace 9.9.9" 'tampered'
    [[ ! -e $root/home/Applications/AeroSpace.app ]] || fail 'installed something'
}

it_removes_a_copy_of_the_fork_in_applications_and_leaves_any_other() {
    local root=$work/copies release
    release=$(make_release 9.9.9 "$same")
    mkdir -p "$root/old-apps"
    fake_app "$root/old-apps" 9.9.8 "$same"
    install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    [[ ! -e $root/old-apps/AeroSpace.app ]] || fail "left the fork's copy in Applications"
    said "$root" "Removed the older copy at $root/old-apps/AeroSpace.app." 'fork copy'

    local root2=$work/copies-other
    mkdir -p "$root2/old-apps"
    fake_app "$root2/old-apps" 9.9.8 "$other"
    install "$root2" "$release" || fail "install failed: $(cat "$root2/out")"
    [[ -d $root2/old-apps/AeroSpace.app ]] || fail 'removed an AeroSpace it should have left'
    said "$root2" "Another AeroSpace is at $root2/old-apps/AeroSpace.app" 'other copy'
}

it_says_to_uninstall_homebrews_cask_and_leaves_it() {
    local root=$work/cask release
    release=$(make_release 9.9.9 "$same")
    mkdir -p "$root/caskroom/aerospace/0.21.3-beta" "$root/old-apps"
    fake_app "$root/old-apps" 0.21.3 "$other"
    install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    [[ -d $root/old-apps/AeroSpace.app ]] || fail "removed Homebrew's app"
    said "$root" 'brew uninstall --cask aerospace`' 'cask'

    # A pinned cask, as the work Mac's nikitabobko/tap/aerospace@0.21.3.
    local root2=$work/cask-pinned
    mkdir -p "$root2/caskroom/aerospace@0.21.3/0.21.3" "$root2/old-apps"
    fake_app "$root2/old-apps" 0.21.3 "$other"
    install "$root2" "$release" || fail "install failed: $(cat "$root2/out")"
    [[ -d $root2/old-apps/AeroSpace.app ]] || fail "removed Homebrew's app"
    said "$root2" 'brew uninstall --cask aerospace@0.21.3`' 'pinned cask'
    not_said "$root2" 'Another AeroSpace' 'pinned cask'
}

it_leaves_a_running_aerospace_running_and_says_it_is_the_old_version() {
    local root=$work/running release pid
    release=$(make_release 9.9.9 "$same")
    mkdir -p "$root"
    # A link, not a copy: macOS kills a copy of a system binary that runs from elsewhere.
    ln -s /bin/sleep "$root/aerospace-install-test-$$"
    "$root/aerospace-install-test-$$" 60 &
    pid=$!
    install "$root" "$release" || { kill "$pid"; fail "install failed: $(cat "$root/out")"; }
    kill -0 "$pid" 2> /dev/null || fail 'the running process stopped'
    kill "$pid"
    wait "$pid" 2> /dev/null || true
    said "$root" 'AeroSpace is still running the version it started with' 'running'
}

it_says_which_aerospace_comes_first_on_path() {
    local root=$work/path release
    release=$(make_release 9.9.9 "$same")
    mkdir -p "$root/brew-bin"
    cp /bin/echo "$root/brew-bin/aerospace"
    TEST_PATH="$root/brew-bin:$root/home/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" install "$root" "$release" ||
        fail "install failed: $(cat "$root/out")"
    said "$root" "\`aerospace\` on your PATH is $root/brew-bin/aerospace" 'path'
    not_said "$root" 'is not on PATH' 'path'
}

# machine <root> <uname -s> <uname -m> <hw.optional.arm64>: a PATH whose uname and sysctl say so.
machine() {
    local dir=$1/machine
    mkdir -p "$dir"
    # shellcheck disable=SC2016 # $1 is the stand-in's
    printf '#!/bin/sh\ncase $1 in -s) echo %s ;; -m) echo %s ;; esac\n' "$2" "$3" > "$dir/uname"
    printf '#!/bin/sh\necho %s\n' "$4" > "$dir/sysctl"
    chmod +x "$dir/uname" "$dir/sysctl"
    echo "$dir:/usr/bin:/bin:/usr/sbin:/sbin"
}

it_skips_other_machines_installing_nothing_and_succeeds() {
    local root release case os arch arm64
    release=$(make_release 9.9.9 "$same")
    for case in Linux/x86_64/0 Darwin/x86_64/0 Linux/aarch64/0; do
        IFS=/ read -r os arch arm64 <<< "$case"
        root=$work/skip-$os-$arch
        mkdir -p "$root"
        TEST_PATH=$(machine "$root" "$os" "$arch" "$arm64") install "$root" "$release" ||
            fail "$case: exited non-zero: $(cat "$root/out")"
        [[ $(cat "$root/out") == "aerospace: macOS on Apple silicon only; skipping install on $os/$arch." ]] ||
            fail "$case said: $(cat "$root/out")"
        [[ ! -e $root/home/Applications ]] || fail "$case: installed something"
    done
}

it_installs_from_a_shell_under_rosetta() {
    local root=$work/rosetta release
    release=$(make_release 9.9.9 "$same")
    mkdir -p "$root"
    TEST_PATH=$(machine "$root" Darwin x86_64 1) install "$root" "$release" || fail "install failed: $(cat "$root/out")"
    [[ -d $root/home/Applications/AeroSpace.app ]] || fail 'installed nothing'
}

it_installs_a_given_version() {
    local root=$work/given release
    release=$(make_release 9.9.9 "$same")
    rm "$release/api/latest.json"
    install "$root" "$release" AEROSPACE_VERSION=9.9.9 || fail "install failed: $(cat "$root/out")"
    [[ $(app_version "$root/home/Applications/AeroSpace.app") == 9.9.9 ]] || fail 'not 9.9.9'
}

# The app's updates: stage <root> <release> <version> and swap <root> <release> <version>, as
# InstalledRelease runs install.sh, with the download beside the app in <root>/stage.
update() {
    local mode=$1 root=$2 release=$3 version=$4
    install "$root" "$release" AEROSPACE_UPDATE="$mode" AEROSPACE_VERSION="$version" AEROSPACE_STAGE_DIR="$root/stage"
}

it_stages_a_release_and_leaves_the_installed_app_alone() {
    local root=$work/stage release=$work/stage-release
    mkdir -p "$root/home/Applications" "$root/stage/9.9.7/AeroSpace.app" "$root/stage/.partial.left"
    fake_app "$root/home/Applications" 9.9.8 "$same"
    ditto "$(make_release 9.9.9 "$same")" "$release"
    update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
    [[ $(app_version "$root/stage/9.9.9/AeroSpace.app") == 9.9.9 ]] || fail 'staged nothing'
    [[ $(app_version "$root/home/Applications/AeroSpace.app") == 9.9.8 ]] || fail 'touched the installed app'
    [[ ! -e $root/stage/9.9.7 && ! -e $root/stage/.partial.left ]] || fail 'kept an older or unfinished download'
    [[ -z $(find "$root/stage" -maxdepth 1 -name '.partial.*') ]] || fail 'left its partial folder'
    [[ ! -e $root/home/.local/bin/aerospace ]] || fail 'linked the CLI'
    said "$root" "Downloaded AeroSpace 9.9.9 to $root/stage/9.9.9." 'stage'

    rm "$release/download/v9.9.9/aerospace-9.9.9-macos.dmg"
    update stage "$root" "$release" 9.9.9 || fail "second stage failed: $(cat "$root/out")"
    said "$root" 'AeroSpace 9.9.9 is downloaded already.' 'second stage'
}

it_stages_nothing_from_a_download_that_fails_its_checksum() {
    local root=$work/stage-damaged release=$work/stage-damaged-release
    ditto "$(make_release 9.9.9 "$same")" "$release"
    printf '%064d  aerospace-9.9.9-macos.dmg\n' 0 > "$release/download/v9.9.9/aerospace-9.9.9-macos.dmg.sha256"
    if update stage "$root" "$release" 9.9.9; then fail 'a damaged download staged'; fi
    said "$root" "doesn't match its checksum" 'damaged'
    [[ ! -e $root/stage/9.9.9 ]] || fail 'staged a damaged download'
    [[ -z $(find "$root/stage" -maxdepth 1 -name '.partial.*') ]] || fail 'left its partial folder'
}

it_swaps_a_staged_release_in_and_passes_its_notes_on_stderr() {
    local root=$work/swap release pid
    mkdir -p "$root/home/Applications" "$root/old-apps"
    fake_app "$root/home/Applications" 9.9.8 "$same"
    fake_app "$root/old-apps" 9.9.8 "$same"
    release=$(make_release 9.9.9 "$same")
    update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
    ln -s /bin/sleep "$root/aerospace-install-test-$$"
    "$root/aerospace-install-test-$$" 60 &
    pid=$!
    install "$root" "$release" AEROSPACE_UPDATE=swap AEROSPACE_VERSION=9.9.9 AEROSPACE_STAGE_DIR="$root/stage" \
        2> "$root/err" || { kill "$pid"; fail "swap failed: $(cat "$root/out")"; }
    kill "$pid"
    wait "$pid" 2> /dev/null || true
    local app=$root/home/Applications/AeroSpace.app
    [[ $(app_version "$app") == 9.9.9 ]] || fail 'not swapped in'
    [[ ! -e $root/stage/9.9.9 ]] || fail 'kept the download'
    [[ $(readlink "$root/home/.local/bin/aerospace") == "$app/Contents/Helpers/aerospace" ]] || fail 'no CLI link'
    [[ $(readlink "$root/home/.local/share/fish/vendor_completions.d/aerospace.fish") == "$app/Contents/Resources/shell-completion/fish/aerospace.fish" ]] ||
        fail 'no completion link'
    [[ ! -e $root/old-apps/AeroSpace.app ]] || fail "left the fork's copy in Applications"
    said "$root" "Removed the older copy at $root/old-apps/AeroSpace.app." 'swap'
    not_said "$root" 'still running' 'swap'
    not_said "$root" 'is not on PATH' 'swap'
    not_said "$root" 'grant it once' 'swap'
}

it_says_on_stderr_that_a_swap_to_another_signature_needs_the_permission() {
    local root=$work/swap-resign release
    mkdir -p "$root/home/Applications"
    fake_app "$root/home/Applications" 9.9.8 "$other"
    release=$(make_release 9.9.9 "$same")
    update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
    mkdir -p "$root/home" "$root/old-apps"
    env -i HOME="$root/home" TMPDIR="$root" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        AEROSPACE_OLD_APP_DIR="$root/old-apps" AEROSPACE_CASKROOMS="$root/caskroom" AEROSPACE_BUNDLE_ID=$test_id \
        AEROSPACE_UPDATE=swap AEROSPACE_VERSION=9.9.9 AEROSPACE_STAGE_DIR="$root/stage" \
        bash "$script" > "$root/stdout" 2> "$root/stderr" || fail "swap failed: $(cat "$root/stderr")"
    grep -Fq 'grant it once' "$root/stderr" || fail "the swap didn't say on stderr to grant the permission: $(cat "$root/stderr")"
    ! grep -Fq 'grant it once' "$root/stdout" || fail 'the swap said it on stdout'
}

it_swaps_only_a_validly_signed_download_of_that_version() {
    local root=$work/swap-missing release
    mkdir -p "$root/home/Applications"
    fake_app "$root/home/Applications" 9.9.8 "$same"
    release=$(make_release 9.9.9 "$same")
    if update swap "$root" "$release" 9.9.9; then fail 'swapped in nothing'; fi
    said "$root" "isn't a validly signed AeroSpace 9.9.9; download it again" 'missing'

    update stage "$root" "$release" 9.9.9 || fail "stage failed: $(cat "$root/out")"
    echo tampered >> "$root/stage/9.9.9/AeroSpace.app/Contents/Resources/man/man1/aerospace.1"
    if update swap "$root" "$release" 9.9.9; then fail 'swapped in a tampered download'; fi
    [[ $(app_version "$root/home/Applications/AeroSpace.app") == 9.9.8 ]] || fail 'replaced the installed app'
}

it_needs_a_version_and_a_folder_to_update_and_a_mac_to_do_it_on() {
    local root=$work/update-args release
    release=$(make_release 9.9.9 "$same")
    if install "$root" "$release" AEROSPACE_UPDATE=stage; then fail 'staged without a version'; fi
    said "$root" 'AEROSPACE_UPDATE=stage needs AEROSPACE_VERSION and AEROSPACE_STAGE_DIR' 'no version'
    if install "$root" "$release" AEROSPACE_UPDATE=bogus; then fail 'ran an unknown mode'; fi
    said "$root" 'AEROSPACE_UPDATE is "bogus": stage, swap or unset' 'unknown mode'
    if TEST_PATH=$(machine "$root" Linux x86_64 0) update stage "$root" "$release" 9.9.9; then
        fail 'staged on Linux'
    fi
    said "$root" "can't stage an update on Linux/x86_64" 'linux'
}

run it_installs_the_latest_release_and_links_the_cli_man_pages_and_completions
run it_updates_an_older_install_and_keeps_the_permission_of_the_same_signature
run it_keeps_the_completions_linked_through_an_update_and_leaves_files_of_elis_own
run it_says_to_grant_the_permission_when_the_signature_changes
run it_says_an_ad_hoc_build_needs_the_permission_after_every_install
run it_installs_nothing_from_a_download_that_fails_its_checksum
run it_refuses_an_app_that_isnt_validly_signed
run it_removes_a_copy_of_the_fork_in_applications_and_leaves_any_other
run it_says_to_uninstall_homebrews_cask_and_leaves_it
run it_leaves_a_running_aerospace_running_and_says_it_is_the_old_version
run it_says_which_aerospace_comes_first_on_path
run it_skips_other_machines_installing_nothing_and_succeeds
run it_installs_from_a_shell_under_rosetta
run it_installs_a_given_version
run it_stages_a_release_and_leaves_the_installed_app_alone
run it_stages_nothing_from_a_download_that_fails_its_checksum
run it_swaps_a_staged_release_in_and_passes_its_notes_on_stderr
run it_says_on_stderr_that_a_swap_to_another_signature_needs_the_permission
run it_swaps_only_a_validly_signed_download_of_that_version
run it_needs_a_version_and_a_folder_to_update_and_a_mac_to_do_it_on
echo "test-install: $passed passed"
