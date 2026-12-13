#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Push a worktree's HEAD to its issue fork's branch, without overwriting anybody.
#
# Usage: bash scripts/push-fork.sh <worktree-path> <fork-remote> <fork-branch> [<remote-sha>]
#
# The push is forced, since a rebase rewrites history, but leased against <remote-sha>:
# setup's `remote_sha=` the first time, this script's own `pushed=` after that. Never the
# remote-tracking ref, which any fetch since moves onto somebody else's push to the
# shared fork, and the force would then overwrite it. Left out, the lease is "must not
# exist yet", which is right for a branch this run is creating.
#
# Only a `fork-…` remote is pushed to: `upstream` is the canonical repository.
#
# Exit codes:
#   0  Pushed. Stdout is `pushed=<sha>`.
#   3  The lease was refused: somebody else pushed to the branch. Nothing was pushed.
#   7  <fork-remote> is not a `fork-…` remote of this clone. Nothing was pushed.
#   Any other non-zero: the push failed; git's message is on stderr.

set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ] || [ -z "$3" ]; then
    echo "usage: bash scripts/push-fork.sh <worktree-path> <fork-remote> <fork-branch> [<remote-sha>]" >&2
    exit 64
fi

WT=$1
REMOTE=$2
BRANCH=$3
REMOTE_SHA=${4:-}

cd "$WT"

case $REMOTE in
    fork-?*) ;;
    *)
        echo "$REMOTE is not a fork remote; refusing to push" >&2
        exit 7
        ;;
esac
if ! git remote get-url "$REMOTE" >/dev/null 2>&1; then
    echo "this clone has no remote $REMOTE; nothing pushed" >&2
    exit 7
fi

if ! ERR=$(LC_ALL=C git push --force-with-lease="refs/heads/$BRANCH:$REMOTE_SHA" \
    "$REMOTE" "HEAD:refs/heads/$BRANCH" 2>&1); then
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
