#!/bin/bash
# Tests, builds and signs one tagged commit on a personal Mac, into release/ of the checkout.
# See docs/fork.md#fork-release. Needs the signing keys in its environment and the tag in KITSHN_TAG.
set -euo pipefail

# Out of the environment before anything runs, so neither the tests nor the build can read them.
p12_base64="${FORK_SIGNING_P12_BASE64:?}"
p12_password="${FORK_SIGNING_P12_PASSWORD:?}"
unset FORK_SIGNING_P12_BASE64 FORK_SIGNING_P12_PASSWORD
tag="${KITSHN_TAG:?}"

source "$(dirname "$0")/mac-env.sh"
lint_and_test
FORK_SIGNING_P12_BASE64="$p12_base64" FORK_SIGNING_P12_PASSWORD="$p12_password" \
    Scripts/fork/build-release.sh "$tag" "$checkout/release" 9>&-
