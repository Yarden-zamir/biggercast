#!/bin/bash
# Disables every active workflow in the fork except fork-*.yml, so upstream jobs never run here.
set -euo pipefail

FORK="Yarden-zamir/biggercast"
status=0
while IFS=$'\t' read -r id path; do
    case "$path" in
        .github/workflows/fork-* | dynamic/*) echo "keep     $path" ;;
        *)
            if gh workflow disable "$id" -R "$FORK"; then
                echo "disabled $path"
            else
                echo "FAILED   $path" >&2
                status=1
            fi
            ;;
    esac
done < <(gh api "repos/$FORK/actions/workflows" --paginate \
    --jq '.workflows[] | select(.state == "active") | [.id, .path] | @tsv')
exit $status
