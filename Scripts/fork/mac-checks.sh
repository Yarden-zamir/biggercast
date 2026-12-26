#!/bin/bash
# Runs Fork CI's lint and tests for one commit on a personal Mac. See docs/fork.md#checks-on-your-own-mac.
set -euo pipefail
cd "$(dirname "$0")/../.."

# Exit 75 tells kitshn to use another machine, and in the end GitHub.
not_here() {
    echo "Not on this Mac: $1"
    [[ -z "${KITSHN_WHY:-}" ]] || echo "$1" > "$KITSHN_WHY"
    exit 75
}

export PATH="/opt/homebrew/bin:$PATH"
for tool in swiftlint node; do
    command -v "$tool" > /dev/null || not_here "$tool is missing"
done
(GITHUB_ENV=/dev/null Scripts/select-xcode.sh > /dev/null 2>&1) || not_here "Xcode 27 is missing"
if ioreg -r -k AppleClamshellState -d 4 | grep -q '"AppleClamshellState" = Yes' &&
    pmset -g batt | grep -q "'Battery Power'"; then
    not_here "the lid is closed on battery"
fi

# The tests run inside the Debug app, so two runs at once would share its state.
# The kernel drops the lock with this process, so a killed run never blocks the next one.
exec 9> /tmp/tinycast-tests.lock
lockf -s -t 600 9 || not_here "another Tinycast test run is active"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# A clone of its own, because the tags fetched below must not reach the checkout's shared store.
commit="$(git rev-parse HEAD)"
git clone --quiet --shared --no-checkout . "$work/tinycast"
cd "$work/tinycast"
git checkout --quiet --detach "$commit"
if ! git -c user.name=checks -c user.email=checks@localhost merge --quiet --no-edit origin/main; then
    echo "::error::This branch conflicts with main. Merge main into it."
    exit 1
fi
git fetch --quiet --tags https://github.com/abue-ammar/tinycast.git

env_file="$work/env"
GITHUB_ENV="$env_file" Scripts/select-xcode.sh
DEVELOPER_DIR="$(sed -n 's/^DEVELOPER_DIR=//p' "$env_file")"
export DEVELOPER_DIR

# Closed for both, or a program they leave behind would keep the lock.
Scripts/lint.sh 9>&-
if ! caffeinate -i xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/DerivedData -quiet \
    CODE_SIGN_IDENTITY=- COMPILER_INDEX_STORE_ENABLE=NO 9>&- 2>&1 | tee "$work/test.log"; then
    # Shown on the lines of the pull request. The paths in the log start with this clone's folder.
    sed -nE 's|^.*/tinycast/([^:]+):([0-9]+):([0-9]+:)? error: (.*)$|::error file=\1,line=\2::\4|p' \
        "$work/test.log" | sort -u | head -50
    exit 1
fi
echo "✓ Lint and tests passed"
