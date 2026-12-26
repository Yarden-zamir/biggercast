#!/bin/bash
# build-release.sh <tag> <output folder>: builds, signs and zips the checked out commit.
# The tag is fork-v<upstream version>-<build>.0-<commit>, and the signing keys are in the environment.
set -euo pipefail
cd "$(dirname "$0")/../.."
tag="$1"
output="$2"

if [[ ! "$tag" =~ ^fork-v([0-9.]+)-([0-9]+)\.[0-9]+-([0-9a-f]{7})$ ]]; then
    echo "::error::$tag is not a fork release tag."
    exit 1
fi
version="${BASH_REMATCH[1]}"
build="${BASH_REMATCH[2]}"
commit="${BASH_REMATCH[3]}"
if [[ "$(git rev-parse HEAD)" != "$commit"* ]]; then
    echo "::error::$tag names another commit than the one checked out."
    exit 1
fi
p12_base64="$FORK_SIGNING_P12_BASE64"
p12_password="$FORK_SIGNING_P12_PASSWORD"
unset FORK_SIGNING_P12_BASE64 FORK_SIGNING_P12_PASSWORD

# Ad hoc first: the build itself never sees the key, and only the finished app is signed with it.
xcodebuild build -project Tinycast.xcodeproj -scheme Tinycast -configuration Release \
    -destination "platform=macOS,arch=arm64" -derivedDataPath build/Release -quiet \
    CODE_SIGN_IDENTITY=- MARKETING_VERSION="$version" \
    CURRENT_PROJECT_VERSION="$((100000 + build))" COMPILER_INDEX_STORE_ENABLE=NO
app=build/Release/Build/Products/Release/Tinycast.app

secrets="$(mktemp -d)"
keychain="$secrets/signing.keychain-db"
# codesign finds an identity only through the search list, which is put back whatever happens.
search_list=()
while IFS= read -r line; do
    search_list+=("$(sed -E 's/^[[:space:]]*"(.*)"$/\1/' <<< "$line")")
done < <(security list-keychains -d user)
cleanup() {
    security list-keychains -d user -s "${search_list[@]}"
    security delete-keychain "$keychain" 2> /dev/null || true
    rm -rf "$secrets"
}
trap cleanup EXIT

keychain_password="$(uuidgen)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
base64 --decode <<< "$p12_base64" > "$secrets/fork.p12"
security import "$secrets/fork.p12" -k "$keychain" -P "$p12_password" -T /usr/bin/codesign > /dev/null
rm "$secrets/fork.p12"
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" "${search_list[@]}"

# Inside out, each with the entitlements and options the build gave it.
sign() {
    codesign --force --timestamp=none --sign "Tinycast Fork" --keychain "$keychain" \
        --options runtime --preserve-metadata=entitlements --identifier "$2" "$1"
}
for helper in "$app"/Contents/Helpers/*; do sign "$helper" "$(basename "$helper")"; done
sign "$app" "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"

codesign --verify --deep --strict "$app"
codesign -d --extract-certificates="$secrets/cert" "$app" 2> /dev/null
if [[ "$(shasum -a 256 "$secrets/cert0" | cut -d' ' -f1)" != "$(cat Scripts/fork/signing-cert.sha256)" ]]; then
    echo "::error::The app is not signed with the pinned certificate."
    exit 1
fi

mkdir -p "$output"
ditto -c -k --keepParent "$app" "$output/Tinycast-$tag.zip"
(cd "$output" && shasum -a 256 "Tinycast-$tag.zip" > "Tinycast-$tag.zip.sha256")
echo "✓ $output/Tinycast-$tag.zip"
