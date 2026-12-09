#!/usr/bin/env bash
#
# Read everything the handback decision turns on, in one call.
#
# Usage: bash scripts/handback-ready.sh <project> <mr-iid> [issue-iid]
#
# Prints, one per line:
#   open_threads=<n>           resolvable discussions nobody has resolved
#   draft=<true|false>
#   author=<username>          the merge request's
#   mine=<true|false>          whether that is you
#   issue_assigned_to_me=<true|false>   only with [issue-iid]
#
# A partial answer would read as permission - no open threads, not a draft - so any
# failed read fails the whole call and prints nothing.
#
# Exit codes:
#   0  Printed.
#   5  The merge request, its discussions, your own user or the issue could not be
#      read; stderr says which. Nothing is known: post nothing.

set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ] || ! [[ $2 =~ ^[0-9]+$ ]] ||
    { [ "$#" -eq 3 ] && ! [[ $3 =~ ^[0-9]+$ ]]; }; then
    echo "usage: bash scripts/handback-ready.sh <project> <mr-iid> [issue-iid]" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
IID=$2
ISSUE=${3:-}
MR_PATH="projects/$NAMESPACE%2F$PROJECT/merge_requests/$IID"

api() { glab api --hostname "$HOST" "$@"; }

if ! ME=$(api user 2>/dev/null | jq -r '.username // empty') || [ -z "$ME" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

MR=$(api "$MR_PATH" 2>/dev/null) || MR=''
AUTHOR=$(printf '%s' "${MR:-null}" | jq -r '.author.username // empty' 2>/dev/null) || AUTHOR=
if [ -z "$AUTHOR" ]; then
    echo "cannot read merge request !$IID in $NAMESPACE/$PROJECT on $HOST" >&2
    exit 5
fi
DRAFT=$(printf '%s' "$MR" | jq -r '.draft // false')

# --paginate prints one array per page; slurp them into one.
if ! OPEN=$(api --paginate "$MR_PATH/discussions?per_page=100" 2>/dev/null |
    jq -s 'add // [] | map(select(.notes[0].resolvable and (.notes[0].resolved | not))) | length') ||
    ! [[ $OPEN =~ ^[0-9]+$ ]]; then
    echo "cannot read the discussions of !$IID in $NAMESPACE/$PROJECT on $HOST" >&2
    exit 5
fi

ASSIGNED=
if [ -n "$ISSUE" ]; then
    if ! ASSIGNED=$(api "projects/$NAMESPACE%2F$PROJECT/issues/$ISSUE" 2>/dev/null |
        jq -r --arg me "$ME" '[.assignees[].username] | index($me) != null') ||
        { [ "$ASSIGNED" != true ] && [ "$ASSIGNED" != false ]; }; then
        echo "cannot read issue #$ISSUE in $NAMESPACE/$PROJECT on $HOST" >&2
        exit 5
    fi
fi

echo "open_threads=$OPEN"
echo "draft=$DRAFT"
echo "author=$AUTHOR"
if [ "$AUTHOR" = "$ME" ]; then echo "mine=true"; else echo "mine=false"; fi
[ -z "$ISSUE" ] || echo "issue_assigned_to_me=$ASSIGNED"
