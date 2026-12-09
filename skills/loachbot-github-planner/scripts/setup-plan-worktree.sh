#!/usr/bin/env bash
#
# Put a detached worktree of a GitHub repository's default branch at
# ~/Projects/<owner>/<repo>.worktrees/plan, to plan against, and print its path.
#
# Usage: bash scripts/setup-plan-worktree.sh <owner> <repo>
#
# The base clone is shared with the other GitHub skills and may be the user's own, so
# its checkout is never touched: whatever is uncommitted or checked out there stays as
# it is. Only `git fetch` runs in it. The worktree is recreated every run, so it never
# holds anything worth keeping.
#
# A first clone is blobless and skips submodules: --recurse-submodules spent minutes on
# ones like libretro-database. The worktree has none either; a plan that needs to read
# one can fetch it with `git -C <worktree-path> submodule update --init <path>`.
#
# base= and default_branch= go to stderr, for the caller's own worktrees off the base.
#
# Exit codes:
#   0  Stdout is the worktree path, and nothing else.
#   5  The existing clone's origin is not <owner>/<repo> (e.g. the user's clone of a
#      fork); its URL is on stderr. Nothing was changed.
#   Any other non-zero: the command named in stderr failed.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "usage: bash scripts/setup-plan-worktree.sh <owner> <repo>" >&2
    exit 64
fi

OWNER=$1
REPO=$2
BASE="${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/$OWNER/$REPO"
WT="$BASE.worktrees/plan"

# stdout is the path alone: git's chatter goes to stderr.
exec 3>&1 1>&2

if [ ! -d "$BASE" ]; then
    gh repo clone "$OWNER/$REPO" "$BASE" -- --filter=blob:none
fi

cd "$BASE"

# SHARED-BLOCK: origin-check
# Everything below fetches, rebases onto and pushes to origin, so a clone of a fork would
# quietly work against the wrong repository. Matched by owner/repo alone, whatever the
# scheme (ssh or https), `.git` suffix or case.
ORIGIN=$(git remote get-url origin 2>/dev/null || true)
FOUND=${ORIGIN%/}
FOUND=${FOUND%.git}
FOUND_REPO=${FOUND##*[:/]}
FOUND=${FOUND%[:/]*}
FOUND="${FOUND##*[:/]}/$FOUND_REPO"
if [ "$(printf '%s' "$FOUND" | tr '[:upper:]' '[:lower:]')" != \
    "$(printf '%s' "$OWNER/$REPO" | tr '[:upper:]' '[:lower:]')" ]; then
    echo "$BASE has origin ${ORIGIN:-(none)}, not $OWNER/$REPO"
    exit 5
fi
# /SHARED-BLOCK: origin-check

DEFAULT=$(gh repo view "$OWNER/$REPO" --json defaultBranchRef --jq '.defaultBranchRef.name')
git fetch origin --prune

git worktree remove --force "$WT" >/dev/null 2>&1 || rm -rf "$WT"
git worktree prune
git worktree add --detach "$WT" "origin/$DEFAULT"

echo "base=$BASE"
echo "default_branch=$DEFAULT"
echo "$WT" >&3
