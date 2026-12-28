#!/bin/bash
# Succeeds when HEAD differs from <base> in what test-install.sh covers or how it is started.
set -uo pipefail
git diff --quiet "${1:?base}" HEAD -- \
    Scripts/fork/install.sh Scripts/fork/test-install.sh Scripts/fork/signing-cert.sha256 \
    Scripts/fork/installer-changed.sh Scripts/fork/mac-checks.sh .github/workflows/fork-ci.yml
# An error is not "unchanged", so a base that cannot be read runs the check.
[[ $? != 0 ]]
