#!/usr/bin/env bash
#
# Commit what is staged in an issue's worktree, push it to fix/issue-<number>, and make
# sure a Pull Request exists for it.
#
# Usage: bash scripts/push-fix.sh <owner> <repo> <number> <worktree-path> <message-file> <body-file> [<remote-sha>]
#
# <message-file> holds one line: the commit message, and the Pull Request's title when
# one is opened. <body-file> is the Pull Request's description. Staging is the caller's:
# only it knows which files the fix meant to change.
#
# Nothing staged is not always nothing to do. A run that stopped on pending CI already
# pushed its fix, so a resumed branch with commits of its own is pushed again and its
# Pull Request reused; only a branch with neither is "no code change was needed".
#
# The push is forced, since setup's rebase rewrites history, but leased against
# <remote-sha>: setup's `remote_sha=` the first time, this script's own `pushed=` after
# that. Never origin/fix/issue-<number>, which any fetch since moves onto a human's
# push and would let it be overwritten. Left out, the lease is "must not exist yet".
#
# An open Pull Request from an earlier run is reused. `--head` stays a bare branch name
# (the `<owner>:<branch>` form matches nothing here), which also matches a fork's
# same-named branch, so cross-repository ones are left out. A failed read is not "no
# Pull Request": it would open a duplicate.
#
# Exit codes:
#   0  Pushed. Stdout is `pushed=<sha>`, `pr_number=<n>` and `pr_url=<url>`.
#   3  The lease was refused: somebody else pushed to the branch. Nothing was pushed.
#   5  A read failed: the default branch, the branch's own commits, or the open Pull
#      Requests. Stderr says which, and `pushed=` is printed if the push had happened.
#   6  Nothing staged and the branch has no commits of its own. Nothing was pushed.
#   7  The worktree is not on fix/issue-<number>, the only branch that is this
#      script's to rewrite. Nothing was committed or pushed.
#   Any other non-zero: the commit, the push or the create failed; git's or gh's
#      message is on stderr.

set -euo pipefail

if [ "$#" -lt 6 ] || [ "$#" -gt 7 ]; then
    echo "usage: bash scripts/push-fix.sh <owner> <repo> <number> <worktree-path> <message-file> <body-file> [<remote-sha>]" >&2
    exit 64
fi

OWNER=$1
REPO=$2
NUMBER=$3
WT=$4
MESSAGE=$5
BODY=$6
REMOTE_SHA=${7:-}
BRANCH="fix/issue-$NUMBER"

if [ ! -s "$MESSAGE" ] || [ ! -f "$BODY" ]; then
    echo "missing $MESSAGE or $BODY" >&2
    exit 64
fi

cd "$WT"

if [ "$(git branch --show-current)" != "$BRANCH" ]; then
    echo "$WT is not on $BRANCH; refusing to push" >&2
    exit 7
fi

if ! DEFAULT=$(gh repo view "$OWNER/$REPO" --json defaultBranchRef --jq '.defaultBranchRef.name') ||
    [ -z "$DEFAULT" ]; then
    echo "cannot read the default branch of $OWNER/$REPO; nothing committed or pushed" >&2
    exit 5
fi

if ! git diff --cached --quiet; then
    git commit -q -F "$MESSAGE"
elif ! AHEAD=$(git rev-list --count "origin/$DEFAULT..HEAD"); then
    echo "cannot count the commits on $BRANCH; nothing pushed" >&2
    exit 5
elif [ "$AHEAD" -eq 0 ]; then
    echo "nothing staged, and $BRANCH has no commits of its own" >&2
    exit 6
else
    echo "nothing new staged: $BRANCH already carries an earlier run's fix" >&2
fi

if ! ERR=$(LC_ALL=C git push --force-with-lease="refs/heads/$BRANCH:$REMOTE_SHA" \
    origin "HEAD:refs/heads/$BRANCH" 2>&1); then
    printf '%s\n' "$ERR" >&2
    case $ERR in
        *"stale info"*)
            echo "somebody else pushed to $BRANCH; nothing pushed" >&2
            exit 3
            ;;
    esac
    exit 1
fi
echo "pushed=$(git rev-parse HEAD)"

if ! PR_NUMBER=$(gh pr list --repo "$OWNER/$REPO" --head "$BRANCH" --state open \
    --json number,isCrossRepository --jq 'map(select(.isCrossRepository | not))[0].number // ""'); then
    echo "pushed, but the open Pull Requests could not be listed; none was opened" >&2
    exit 5
fi
if [ -z "$PR_NUMBER" ]; then
    PR_URL=$(gh pr create --repo "$OWNER/$REPO" --head "$BRANCH" --base "$DEFAULT" \
        --title "$(head -n 1 "$MESSAGE")" --body-file "$BODY" --assignee @me)
    PR_NUMBER=${PR_URL##*/}
fi
case $PR_NUMBER in
    '' | *[!0-9]*)
        echo "pushed, but no Pull Request number came back (got '$PR_NUMBER')" >&2
        exit 1
        ;;
esac
echo "pr_number=$PR_NUMBER"
echo "pr_url=https://github.com/$OWNER/$REPO/pull/$PR_NUMBER"
