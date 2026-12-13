#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Find the open merge request for a fork's branch, or open one.
#
# Usage: bash scripts/open-mr.sh <project> <fork-id> <fork-branch> <target-branch> <title-file> <description-file>
#
# <fork-id> is the fork's numeric project id: ensure-fork.sh's `fork_id`, or a picked
# merge request's `source_project_id`. The merge request is created on the fork, with
# target_project_id set to the project: created on the project instead, it would merge
# the project into itself. Nothing is created unless the project's id and the list of
# open merge requests were read, so a failed read never opens a duplicate or a
# fork-into-itself merge request. Not a draft: reviewers go by the issue's `state::`
# label, and nobody reviews a draft.
#
# Exit codes:
#   0  `mr_iid=<n>` is printed, with `created=true` or `created=false`.
#   5  The project or the open merge requests could not be read. Nothing was created.
#   Any other non-zero: the create failed, or answered without an iid. It may have
#      landed all the same; a later run's lookup finds it.

set -euo pipefail

if [ "$#" -ne 6 ]; then
    echo "usage: bash scripts/open-mr.sh <project> <fork-id> <fork-branch> <target-branch> <title-file> <description-file>" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
FORK_ID=$2
FORK_BRANCH=$3
TARGET_BRANCH=$4
TITLE_FILE=$5
DESCRIPTION_FILE=$6

case $FORK_ID in
    '' | *[!0-9]*)
        echo "<fork-id> must be a numeric project id: $FORK_ID" >&2
        exit 64
        ;;
esac
if [ ! -s "$TITLE_FILE" ] || [ ! -s "$DESCRIPTION_FILE" ]; then
    echo "missing $TITLE_FILE or $DESCRIPTION_FILE" >&2
    exit 64
fi

api() { glab api --hostname "$HOST" "$@"; }

TARGET=$(api "projects/$NAMESPACE%2F$PROJECT" 2>/dev/null) || TARGET=''
TARGET_ID=$(printf '%s' "${TARGET:-null}" | jq -r '.id // empty' 2>/dev/null) || TARGET_ID=''
case $TARGET_ID in
    '' | *[!0-9]*)
        echo "cannot read $NAMESPACE/$PROJECT on $HOST; nothing created" >&2
        exit 5
        ;;
esac

OPEN=$(api "projects/$NAMESPACE%2F$PROJECT/merge_requests?source_branch=$FORK_BRANCH&state=opened" 2>/dev/null) || OPEN=''
if [ "$(printf '%s' "${OPEN:-null}" | jq -r 'type' 2>/dev/null)" != array ]; then
    echo "cannot list the open merge requests of $NAMESPACE/$PROJECT; nothing created" >&2
    exit 5
fi

MR_IID=$(printf '%s' "$OPEN" | jq -r '.[0].iid // empty')
CREATED=false
if [ -z "$MR_IID" ]; then
    CREATED=true
    MR_IID=$(api -X POST "projects/$FORK_ID/merge_requests" \
        -f "source_branch=$FORK_BRANCH" \
        -f "target_branch=$TARGET_BRANCH" \
        -f "target_project_id=$TARGET_ID" \
        -f "title=$(head -n 1 "$TITLE_FILE")" \
        -F "description=@$DESCRIPTION_FILE" | jq -r '.iid // empty') || MR_IID=''
fi
case $MR_IID in
    '' | *[!0-9]*)
        echo "the merge request was not confirmed created; do not retry blindly, it may have landed" >&2
        exit 1
        ;;
esac
echo "mr_iid=$MR_IID"
echo "created=$CREATED"
