#!/usr/bin/env bash
#
# Find the open merge request for an issue fork's branch, or open one.
#
# Usage: bash scripts/open-mr.sh <project> <issue-iid> <fork-branch> <target-branch> <title-file> <description-file>
#
# The merge request is created on the fork, issue/<project>-<issue-iid>, with
# target_project_id set to the project: created on the project instead, it would merge
# the project into itself. Nothing is created unless both project ids and the list of
# open merge requests were read, so a failed read never opens a duplicate or a
# fork-into-itself merge request. Not a draft: reviewers go by the issue's `state::`
# label, and nobody reviews a draft.
#
# Exit codes:
#   0  `mr_iid=<n>` is printed, with `created=true` or `created=false`.
#   5  The project, the fork or the open merge requests could not be read. Nothing was
#      created.
#   Any other non-zero: the create failed, or answered without an iid. It may have
#      landed all the same; a later run's lookup finds it.

set -euo pipefail

if [ "$#" -ne 6 ]; then
    echo "usage: bash scripts/open-mr.sh <project> <issue-iid> <fork-branch> <target-branch> <title-file> <description-file>" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
IID=$2
FORK_BRANCH=$3
TARGET_BRANCH=$4
TITLE_FILE=$5
DESCRIPTION_FILE=$6

if [ ! -s "$TITLE_FILE" ] || [ ! -s "$DESCRIPTION_FILE" ]; then
    echo "missing $TITLE_FILE or $DESCRIPTION_FILE" >&2
    exit 64
fi

api() { glab api --hostname "$HOST" "$@"; }

# <description> <endpoint>: prints a project's numeric id, or exits 5.
project_id() {
    local json id
    json=$(api "$2" 2>/dev/null) || json=''
    id=$(printf '%s' "${json:-null}" | jq -r '.id // empty' 2>/dev/null) || id=''
    case $id in
        '' | *[!0-9]*)
            echo "cannot read $1 on $HOST; nothing created" >&2
            exit 5
            ;;
    esac
    printf '%s' "$id"
}

TARGET_ID=$(project_id "$NAMESPACE/$PROJECT" "projects/$NAMESPACE%2F$PROJECT")
FORK_ID=$(project_id "the fork issue/$PROJECT-$IID" "projects/issue%2F$PROJECT-$IID")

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
