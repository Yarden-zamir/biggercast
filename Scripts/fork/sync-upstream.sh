#!/bin/bash
# Merges upstream main into a branch off fork main and opens a pull request. See docs/fork.md.
set -euo pipefail

FORK="Yarden-zamir/biggercast"
UPSTREAM_URL="${TINYCAST_UPSTREAM_URL:-https://github.com/abue-ammar/tinycast.git}"
SUBJECT="chore(sync): merge abue-ammar/tinycast main"
push=true
[[ "${1:-}" == "--no-push" ]] && push=false

cd "$(git rev-parse --show-toplevel)"
[[ -z "$(git status --porcelain)" ]] || { echo "sync-upstream: the checkout has changes; commit or move them first." >&2; exit 1; }
git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "$UPSTREAM_URL"
[[ "$(git remote get-url upstream)" == "$UPSTREAM_URL" ]] || { echo "sync-upstream: remote upstream is not $UPSTREAM_URL." >&2; exit 1; }
git fetch --quiet origin main
git fetch --quiet --tags upstream main
upstream="$(git rev-parse upstream/main)"

branch="$(git branch --show-current)"
if [[ "$branch" == fork-sync/* ]] && git merge-base --is-ancestor "$upstream" HEAD; then
    # A rerun after resolving conflicts on this branch: the merge is done, so publish it.
    echo "Continuing $branch."
elif git merge-base --is-ancestor "$upstream" origin/main; then
    echo "Fork main already holds upstream ${upstream:0:12}."
    exit 0
else
    branch="fork-sync/$(date -u +%Y%m%d)-${upstream:0:7}"
    git switch --quiet -c "$branch" origin/main
    if ! git merge --no-ff --no-edit -m "$SUBJECT" upstream/main; then
        echo
        echo "Conflicts on $branch. Resolve them, commit the merge, then run this script again:"
        git diff --name-only --diff-filter=U | sed 's/^/  /'
        exit 2
    fi
fi

# A workflow that is new to the fork would run on this pull request and on main before anyone could
# disable it, so the sync branch drops it. Upstream changes to it later show as conflicts to resolve.
new_workflows="$(git diff --name-only --diff-filter=A origin/main HEAD -- .github/workflows | grep -v '/fork-' || true)"
if [[ -n "$new_workflows" ]]; then
    echo "Dropping workflows upstream added:"
    echo "$new_workflows" | sed 's/^/  /'
    echo "$new_workflows" | xargs git rm --quiet
    git commit --quiet -m "chore(sync): drop upstream's new workflows" \
        -m "The fork runs only fork-*.yml workflows. See docs/fork.md."
fi

$push || { echo "Merged on $branch; not pushed (--no-push)."; exit 0; }
git push --quiet -u origin "$branch"
if gh pr view "$branch" -R "$FORK" >/dev/null 2>&1; then
    echo "Updated the open pull request for $branch."
    exit 0
fi
gh pr create -R "$FORK" --base main --head "$branch" --title "$SUBJECT" --body "Merges abue-ammar/tinycast main at ${upstream:0:12} into the fork. Fork CI checks the merged tree.

Upstream commits: https://github.com/abue-ammar/tinycast/compare/$(git merge-base origin/main upstream/main)...$upstream"
