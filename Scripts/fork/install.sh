#!/bin/bash
# Installs or updates the fork's Tinycast, keeping the replaced app for --rollback. See docs/fork.md.
set -euo pipefail

REPO="Yarden-zamir/biggercast"
BUNDLE_ID="${TINYCAST_FORK_BUNDLE_ID:-com.abueammar.tinycast}"
APP_NAME="Tinycast.app"
CERT_URL="https://raw.githubusercontent.com/$REPO/main/Scripts/fork/signing-cert.sha256"
# Beside the script in a checkout; fetched from fork main when run through curl.
CERT_SHA256="$(cat "$(dirname "$0")/signing-cert.sha256" 2>/dev/null || curl -fsSL "$CERT_URL" 2>/dev/null || true)"

app_dir="/Applications"
state_dir="$HOME/Library/Application Support/Tinycast Fork"
tag=""
zip=""
launch=true
mode=install
keep=3

usage() {
    cat <<EOF
Usage: install.sh [options]
  --tag <tag>          install this fork release (default: the newest release, which must be a fork one)
  --zip <file>         install a local build zip instead of downloading one
  --rollback           put back the app the last install replaced
  --list               list the apps kept for rollback
  --app-dir <dir>      where Tinycast.app lives (default: /Applications)
  --state-dir <dir>    where replaced apps are kept (default: ~/Library/Application Support/Tinycast Fork)
  --cert-sha256 <hex>  accept this signing certificate instead of the pinned one
  --no-launch          leave Tinycast closed afterwards
EOF
}

value() { [[ $# -ge 2 && -n "$2" ]] || { echo "install.sh: $1 needs a value" >&2; exit 2; }; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --tag) value "$@"; tag="$2"; shift 2 ;;
        --zip) value "$@"; zip="$2"; shift 2 ;;
        --rollback) mode=rollback; shift ;;
        --list) mode=list; shift ;;
        --app-dir) value "$@"; app_dir="$2"; shift 2 ;;
        --state-dir) value "$@"; state_dir="$2"; shift 2 ;;
        --cert-sha256) value "$@"; CERT_SHA256="$2"; shift 2 ;;
        --no-launch) launch=false; shift ;;
        -h | --help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

target="$app_dir/$APP_NAME"
staged="$app_dir/.$APP_NAME.new"
backups="$state_dir/Rollback"
work="$(mktemp -d)"
backup=""
trap 'rm -rf "$work"' EXIT

say() { printf '%s\n' "$*"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

# Every running copy, wherever it was opened from.
running_paths() {
    lsappinfo list 2>/dev/null | awk -v id="\"$BUNDLE_ID\"" '
        /bundleID=/ { found = index($0, id) > 0 }
        found && /bundle path=/ { sub(/.*bundle path="/, ""); sub(/".*/, ""); print; found = 0 }'
}

# A normal quit hands back the HID key mappings; a kill would leave them on until the next launch.
quit_app() {
    local paths
    paths="$(running_paths)"
    [[ -n "$paths" ]] || return 0
    while IFS= read -r path; do
        [[ "$path" == "$target" ]] || die "Tinycast is running from $path, not $target. Quit it first."
    done <<<"$paths"
    say "Quitting Tinycast…"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 40); do
        [[ -z "$(running_paths)" ]] && return 0
        sleep 0.5
    done
    die "Tinycast did not quit. Quit it from its menu, then run this again."
}

launch_app() {
    $launch || return 0
    open "$target"
    for _ in $(seq 1 20); do
        [[ -n "$(running_paths)" ]] && { say "Tinycast is running."; return 0; }
        sleep 0.5
    done
    die "Tinycast did not start. Run install.sh --rollback to put the previous app back."
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
version_of() { printf '%s (%s)' "$(plist_value "$1" CFBundleShortVersionString)" "$(plist_value "$1" CFBundleVersion)"; }

verify_app() {
    local app="$1"
    [[ "$(plist_value "$app" CFBundleIdentifier)" == "$BUNDLE_ID" ]] || die "$app is not $BUNDLE_ID."
    codesign --verify --deep --strict "$app" || die "$app fails code signature verification."
    [[ -n "$CERT_SHA256" ]] || die "No pinned signing certificate (Scripts/fork/signing-cert.sha256)."
    rm -f "$work"/cert*
    (cd "$work" && codesign -d --extract-certificates="$work/cert" "$app" 2>/dev/null) || true
    [[ -f "$work/cert0" ]] || die "$app has no signing certificate (an ad-hoc build?)."
    local actual
    actual="$(shasum -a 256 "$work/cert0" | cut -d' ' -f1)"
    [[ "$actual" == "$CERT_SHA256" ]] || die "$app is signed by certificate $actual, not the fork's $CERT_SHA256."
}

download_release() {
    local api="https://api.github.com/repos/$REPO/releases" json
    if [[ -n "$tag" ]]; then
        json="$(curl -fsSL "$api/tags/$tag")" || die "No fork release $tag."
    else
        json="$(curl -fsSL "$api/latest")" || die "Could not read the fork's latest release."
    fi
    tag="$(/usr/bin/plutil -extract tag_name raw -o - - <<<"$json")"
    [[ "$tag" == fork-* ]] || die "Release $tag is not a fork release."
    local base="https://github.com/$REPO/releases/download/$tag"
    say "Downloading ${tag}…"
    curl -fsSL -o "$work/Tinycast.zip" "$base/Tinycast-$tag.zip"
    curl -fsSL -o "$work/Tinycast.zip.sha256" "$base/Tinycast-$tag.zip.sha256"
    local expected actual
    expected="$(cut -d' ' -f1 "$work/Tinycast.zip.sha256")"
    actual="$(shasum -a 256 "$work/Tinycast.zip" | cut -d' ' -f1)"
    [[ "$expected" == "$actual" ]] || die "Checksum mismatch for Tinycast-$tag.zip."
    zip="$work/Tinycast.zip"
}

# Puts the replaced app back if anything fails between removing it and finishing the swap.
restore_on_failure() {
    [[ -n "$backup" && ! -d "$target" ]] || return 0
    ditto -x -k "$backup" "$app_dir" && say "Put back the previous app after a failure."
}

new_backup_path() {
    local stamp path n=0
    stamp="$(date +%Y%m%d-%H%M%S)"
    path="$backups/$stamp.zip"
    while [[ -e "$path" ]]; do n=$((n + 1)); path="$backups/$stamp-$n.zip"; done
    printf '%s' "$path"
}

refuse_homebrew_copy() {
    local prefix
    prefix="$(brew --prefix 2>/dev/null || true)"
    [[ -z "$prefix" || ! -d "$prefix/Caskroom/tinycast" ]] ||
        die "Homebrew's tinycast cask is installed; brew would replace or delete this app. Run: brew uninstall --cask tinycast"
}

install() {
    refuse_homebrew_copy
    [[ -n "$zip" ]] || download_release
    mkdir -p "$work/expanded"
    ditto -x -k "$zip" "$work/expanded"
    local app
    app="$(find "$work/expanded" -maxdepth 2 -name "$APP_NAME" -type d | head -n1)"
    [[ -n "$app" ]] || die "No $APP_NAME in $zip."
    xattr -dr com.apple.quarantine "$app" 2>/dev/null || true
    verify_app "$app"

    # Staged and checked beside the destination before anything is quit or removed.
    mkdir -p "$app_dir" "$backups"
    rm -rf "$staged"
    ditto "$app" "$staged"
    verify_app "$staged"

    quit_app
    trap 'restore_on_failure; rm -rf "$staged" "$work"' EXIT
    if [[ -d "$target" ]]; then
        backup="$(new_backup_path)"
        say "Keeping $(version_of "$target") for rollback in $backup"
        ditto -c -k --keepParent "$target" "$backup"
        rm -rf "$target"
    fi
    mv "$staged" "$target"
    backup=""
    say "Installed $(version_of "$target") at $target"
    prune "$backups"
    launch_app
}

rollback() {
    local newest
    newest="$(find "$backups" -mindepth 1 -maxdepth 1 -name '*.zip' 2>/dev/null | sort | tail -n1)"
    [[ -n "$newest" ]] || die "Nothing to roll back to in $backups."
    mkdir -p "$work/previous"
    ditto -x -k "$newest" "$work/previous"
    [[ -d "$work/previous/$APP_NAME" ]] || die "$newest holds no $APP_NAME."
    quit_app
    if [[ -d "$target" ]]; then
        mkdir -p "$state_dir/RolledBack"
        local kept
        kept="$state_dir/RolledBack/$(basename "$(new_backup_path)")"
        ditto -c -k --keepParent "$target" "$kept"
        rm -rf "$target"
        prune "$state_dir/RolledBack"
    fi
    mv "$work/previous/$APP_NAME" "$target"
    rm -f "$newest"
    say "Rolled back to $(version_of "$target")"
    launch_app
}

prune() {
    find "$1" -mindepth 1 -maxdepth 1 -name '*.zip' | sort -r | tail -n "+$((keep + 1))" |
        while IFS= read -r old; do rm -f "$old"; done
}

case "$mode" in
    install) install ;;
    rollback) rollback ;;
    list)
        find "$backups" -mindepth 1 -maxdepth 1 -name '*.zip' 2>/dev/null | sort |
            while IFS= read -r kept; do say "$(basename "$kept" .zip)"; done
        ;;
esac
