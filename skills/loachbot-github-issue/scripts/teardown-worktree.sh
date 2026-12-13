#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Remove a run's worktree, its local branch and its fork remote, unless the worktree
# holds commits that exist nowhere else.
#
# Usage: bash scripts/teardown-worktree.sh <worktree-path> [<pushed-sha>]
#
# Every way of removing a worktree at the end of a run is forced, so the one question
# worth asking first is whether HEAD carries commits no remote has. A commit counts as
# safe when a remote-tracking ref reaches it, or when it is a rebase's copy of one: a
# run that rebased and then pushed nothing (a parked run, a clean rebase with nothing to
# fix) holds rewritten commits, not new work. Copies are told by patch id against the
# same-named branch on origin and every branch of the worktree's fork remote.
#
# <pushed-sha> is for a push that went to a URL rather than a named remote (a fork's
# Pull Request): git records no remote-tracking ref for it, so the caller says what it
# pushed. Uncommitted files are not kept: a run stages what it means to keep, and what
# is left is test output.
#
# The base clone is the path with `.worktrees/<name>` cut off, the layout every setup
# script here uses, and the remote is `fork-<name>`, which only the drupal.org setup
# creates.
#
# Exit codes:
#   0  Removed, or already gone.
#   7  Kept, and nothing was changed: stderr says whether it holds commits on no remote
#      (with the count), could not be read, or is not a LoachBot worktree at all.
#   Any other non-zero: the git command named on stderr failed part-way.

set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || [ -z "$1" ]; then
    echo "usage: bash scripts/teardown-worktree.sh <worktree-path> [<pushed-sha>]" >&2
    exit 64
fi

WT=${1%/}
PUSHED=${2:-}
PARENT=$(dirname "$WT")
NAME=$(basename "$WT")
BASE=${PARENT%.worktrees}

if [ "$BASE" = "$PARENT" ] || [ ! -e "$BASE/.git" ]; then
    echo "kept $WT: not a worktree under a base clone's .worktrees directory" >&2
    exit 7
fi

BRANCH=
if [ -d "$WT" ]; then
    SAFE=(--remotes)
    [ -z "$PUSHED" ] || SAFE+=("$PUSHED")
    if ! LOCAL=$(git -C "$WT" rev-list HEAD --not "${SAFE[@]}" 2>/dev/null); then
        echo "kept $WT: its commits could not be read" >&2
        exit 7
    fi
    BRANCH=$(git -C "$WT" branch --show-current)

    if [ -n "$LOCAL" ]; then
        THEIRS=("--remotes=fork-$NAME")
        [ -z "$PUSHED" ] || THEIRS+=("$PUSHED")
        if [ -n "$BRANCH" ] && git -C "$WT" rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null; then
            THEIRS+=("refs/remotes/origin/$BRANCH")
        fi
        KNOWN=$(git -C "$WT" log -p "${THEIRS[@]}" --not HEAD | git patch-id --stable | cut -d' ' -f1)
        MINE=$(git -C "$WT" log -p HEAD --not "${SAFE[@]}" | git patch-id --stable)
        AHEAD=0
        for SHA in $LOCAL; do
            # A commit with no patch id (a merge, an empty commit) cannot be matched,
            # so it counts as work.
            ID=$(printf '%s\n' "$MINE" | awk -v sha="$SHA" '$2 == sha {print $1}')
            if [ -z "$ID" ] || ! printf '%s\n' "$KNOWN" | grep -qxF "$ID"; then
                AHEAD=$((AHEAD + 1))
            fi
        done
        if [ "$AHEAD" -ne 0 ]; then
            echo "kept $WT: $AHEAD commit(s) on no remote" >&2
            exit 7
        fi
    fi

    git -C "$BASE" worktree remove --force "$WT"
fi

git -C "$BASE" worktree prune
if [ -n "$BRANCH" ]; then
    git -C "$BASE" branch -q -D "$BRANCH"
fi
if git -C "$BASE" remote get-url "fork-$NAME" >/dev/null 2>&1; then
    git -C "$BASE" remote remove "fork-$NAME"
fi
echo "removed $WT"
