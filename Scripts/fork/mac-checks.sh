#!/bin/bash
# Runs Fork CI's lint and tests for one commit on a personal Mac. See docs/fork.md#checks-on-your-own-mac.
set -euo pipefail
source "$(dirname "$0")/mac-env.sh"

if ! git -c user.name=checks -c user.email=checks@localhost merge --quiet --no-edit origin/main; then
    echo "::error::This branch conflicts with main. Merge main into it."
    exit 1
fi
lint_and_test
