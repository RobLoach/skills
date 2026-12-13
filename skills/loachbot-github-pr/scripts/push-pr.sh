#!/usr/bin/env bash
#
# Find where a Pull Request's head can be pushed, and push a worktree's work to it.
#
# Usage: bash scripts/push-pr.sh <owner> <repo> <number> --check
#        bash scripts/push-pr.sh <owner> <repo> <number> <worktree-path> <message-file> [<noted-head>]
#
# The target is read from the Pull Request, not the checkout's tracking config: for a
# fork without maintainer edits `gh pr checkout` tracks refs/pull/<number>/head, which
# takes no push. A same-repository head pushes to `origin`, a fork's to its URL. A
# deleted fork has no head repository, and a fork that is neither yours nor open to
# maintainer edits cannot be pushed to at all. --check says which, before any clone.
#
# Staging is the caller's. What is staged is committed with <message-file>, one line.
# With nothing staged and HEAD still the Pull Request's head, no code changed and
# nothing is pushed: an empty commit would only restart CI.
#
# <noted-head> is for after a rebase, which a plain push cannot follow: the push is
# forced, but leased against the head the caller read before rebasing. Not against
# origin/<branch>, which any fetch since moves onto a human's push and would let it be
# overwritten.
#
# Exit codes:
#   0  --check: `push_url=` and `push_ref=` are printed. Otherwise pushed, and
#      `pushed=<sha>` is printed.
#   3  The push was refused because the head moved: somebody else pushed. Nothing was
#      pushed.
#   5  The Pull Request or the logged-in user could not be read (gh's message is on
#      stderr). Nothing was committed or pushed.
#   6  Nothing staged and nothing new to push.
#   7  Nothing here can push to the Pull Request: its fork is gone, or it is somebody
#      else's and does not allow maintainer edits. Stderr says which.
#   Any other non-zero: the commit or the push failed; git's message is on stderr.

set -euo pipefail

usage() {
    echo "usage: bash scripts/push-pr.sh <owner> <repo> <number> --check" >&2
    echo "       bash scripts/push-pr.sh <owner> <repo> <number> <worktree-path> <message-file> [<noted-head>]" >&2
    exit 64
}

if [ "$#" -lt 4 ] || [ "$#" -gt 6 ]; then
    usage
fi
OWNER=$1
REPO=$2
NUMBER=$3
CHECK=false
if [ "$4" = --check ]; then
    [ "$#" -eq 4 ] || usage
    CHECK=true
else
    [ "$#" -ge 5 ] || usage
    WT=$4
    MESSAGE=$5
    NOTED=${6:-}
    if [ ! -s "$MESSAGE" ]; then
        echo "no commit message in $MESSAGE" >&2
        exit 64
    fi
fi

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

if ! ME=$(gh api user --jq '.login') || [ -z "$ME" ]; then
    echo "cannot read the logged-in user" >&2
    exit 5
fi
# "-" stands in for a missing owner or repository: tab is whitespace to `read`, which
# would fold an empty field away and shift the next one into its place.
if ! HEAD_INFO=$(gh pr view "$NUMBER" --repo "$OWNER/$REPO" \
    --json headRepositoryOwner,headRepository,headRefName,headRefOid,maintainerCanModify,isCrossRepository \
    --jq '[.isCrossRepository, .maintainerCanModify, (.headRepositoryOwner.login // "-"),
           (.headRepository.name // "-"), .headRefOid, .headRefName] | @tsv') || [ -z "$HEAD_INFO" ]; then
    echo "cannot read $OWNER/$REPO#$NUMBER" >&2
    exit 5
fi
IFS=$'\t' read -r CROSS CAN_MODIFY HEAD_OWNER HEAD_REPO HEAD_OID HEAD_BRANCH <<<"$HEAD_INFO"

if [ "$CROSS" = false ]; then
    PUSH_URL=origin
elif [ "$HEAD_REPO" = - ]; then
    echo "the fork $OWNER/$REPO#$NUMBER came from is gone" >&2
    exit 7
elif [ "$CAN_MODIFY" != true ] && [ "$(lower "$HEAD_OWNER")" != "$(lower "$ME")" ]; then
    echo "$HEAD_OWNER/$HEAD_REPO is not yours and does not allow maintainer edits" >&2
    exit 7
else
    PUSH_URL="https://github.com/$HEAD_OWNER/$HEAD_REPO.git"
fi
PUSH_REF="refs/heads/$HEAD_BRANCH"

if [ "$CHECK" = true ]; then
    echo "push_url=$PUSH_URL"
    echo "push_ref=$PUSH_REF"
    exit 0
fi

cd "$WT"

if ! git diff --cached --quiet; then
    git commit -q -F "$MESSAGE"
elif [ -z "$NOTED" ] && [ "$(git rev-parse HEAD)" = "$HEAD_OID" ]; then
    echo "nothing staged, and HEAD is already the Pull Request's head" >&2
    exit 6
fi

LEASE=()
[ -z "$NOTED" ] || LEASE=("--force-with-lease=$PUSH_REF:$NOTED")
if ! ERR=$(LC_ALL=C git push "${LEASE[@]}" "$PUSH_URL" "HEAD:$PUSH_REF" 2>&1); then
    printf '%s\n' "$ERR" >&2
    case $ERR in
        *"stale info"* | *"fetch first"* | *"non-fast-forward"*)
            echo "the Pull Request's head moved; nothing pushed" >&2
            exit 3
            ;;
    esac
    exit 1
fi
echo "pushed=$(git rev-parse HEAD)"
