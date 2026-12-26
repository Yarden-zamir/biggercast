#!/bin/bash
# Exercises install.sh against a throwaway certificate and a dummy app in a scratch folder.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
scratch="$(mktemp -d)"
keychain="$scratch/test.keychain-db"
export TINYCAST_FORK_BUNDLE_ID="dev.tinycast.fork.installtest"
# codesign finds an identity only through the search list, which is put back on exit.
search_list=()
while IFS= read -r line; do search_list+=("$(echo "$line" | tr -d ' "')"); done < <(security list-keychains -d user)
cleanup() {
    security list-keychains -d user -s "${search_list[@]}"
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$scratch"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

make_identity() {
    local name="$1" dir="$scratch/$2"
    mkdir -p "$dir"
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$dir/key.pem" -out "$dir/cert.pem" \
        -subj "/CN=$name" -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
    security import "$dir/cert.pem" -k "$keychain" >/dev/null
    security import "$dir/key.pem" -k "$keychain" -T /usr/bin/codesign >/dev/null
    openssl x509 -in "$dir/cert.pem" -outform der | shasum -a 256 | cut -d' ' -f1
}

# A minimal bundle: any signed Mach-O works as the executable.
make_app() {
    local version="$1" identity="$2"
    local out="$scratch/build-$version-$3"
    local app="$out/Tinycast.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    echo "$version" >"$app/Contents/Resources/version.txt"
    cp /usr/bin/true "$app/Contents/MacOS/Tinycast"
    cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$TINYCAST_FORK_BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>Tinycast</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
    if [[ "$identity" == - ]]; then
        codesign --force --sign - "$app" 2>/dev/null
    else
        codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none "$app" 2>/dev/null
    fi
    (cd "$out" && ditto -c -k --keepParent Tinycast.app "$out/Tinycast.zip")
    printf '%s' "$out/Tinycast.zip"
}

installed_version() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$scratch/apps/Tinycast.app/Contents/Info.plist"
}

run() {
    "$here/install.sh" --app-dir "$scratch/apps" --state-dir "$scratch/state" --cert-sha256 "$fork_cert" \
        --no-launch "$@"
}

security create-keychain -p test "$keychain"
security unlock-keychain -p test "$keychain"
security list-keychains -d user -s "$keychain" "${search_list[@]}"
fork_cert="$(make_identity "Install Test Fork" fork)"
make_identity "Install Test Other" other >/dev/null

v1="$(make_app 1.0.0 "Install Test Fork" a)"
v2="$(make_app 2.0.0 "Install Test Fork" a)"
other="$(make_app 3.0.0 "Install Test Other" b)"
adhoc="$(make_app 4.0.0 - c)"

run --zip "$v1" >/dev/null
[[ "$(installed_version)" == 1.0.0 ]] || fail "first install"
pass "installs into an empty folder"

mkdir -p "$scratch/apps/.Tinycast.app.new/leftover"
run --zip "$v2" >/dev/null
[[ "$(installed_version)" == 2.0.0 ]] || fail "update"
[[ "$(run --list | wc -l | tr -d ' ')" == 1 ]] || fail "one app kept for rollback"
[[ ! -e "$scratch/apps/.Tinycast.app.new" ]] || fail "staging folder left behind"
pass "updates over a stale staging folder and keeps the old app"

if run --zip "$other" >/dev/null 2>&1; then fail "accepted another certificate"; fi
[[ "$(installed_version)" == 2.0.0 ]] || fail "refusal changed the app"
pass "refuses a build signed by another certificate"

if run --zip "$adhoc" >/dev/null 2>&1; then fail "accepted an ad-hoc build"; fi
[[ "$(installed_version)" == 2.0.0 ]] || fail "ad-hoc refusal changed the app"
pass "refuses an ad-hoc build"

run --rollback >/dev/null
[[ "$(installed_version)" == 1.0.0 ]] || fail "rollback"
[[ -z "$(run --list)" ]] || fail "rollback left its backup listed"
pass "rolls back to the replaced app"

if run --rollback >/dev/null 2>&1; then fail "rolled back with nothing kept"; fi
pass "refuses a rollback with nothing kept"

for version in 1 2 3 4 5; do
    run --zip "$(make_app "5.0.$version" "Install Test Fork" "d$version")" >/dev/null
done
[[ "$(run --list | wc -l | tr -d ' ')" == 3 ]] || fail "keeps three backups"
pass "keeps only the three newest replaced apps"

# A stand-in curl serves the release, in the locale where bash 3.2 misreads a name before "…".
mkdir -p "$scratch/bin"
download="$(make_app 6.0.0 "Install Test Fork" e)"
cat >"$scratch/bin/curl" <<EOF
#!/bin/bash
case "\${*: -1}" in
    */releases/latest) echo '{"tag_name": "fork-v6"}' ;;
    *.sha256) shasum -a 256 "$download" >"\$3" ;;
    *.zip) cp "$download" "\$3" ;;
    *) exit 22 ;;
esac
EOF
chmod +x "$scratch/bin/curl"
PATH="$scratch/bin:$PATH" LC_ALL=en_US.UTF-8 run >/dev/null
[[ "$(installed_version)" == 6.0.0 ]] || fail "download"
pass "downloads and installs the latest release"

echo "All install checks passed."
