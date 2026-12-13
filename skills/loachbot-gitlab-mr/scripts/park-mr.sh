#!/usr/bin/env bash
#
# Park a merge request on a question, or lift the park once it is answered.
#
# Usage: bash scripts/park-mr.sh <project> <mr-iid> <question-file>
#        bash scripts/park-mr.sh <project> <mr-iid> --lift
#
# The GitHub skills' park.sh does the same with `gh`; keep the two in step by hand.
#
# Parking posts the question, then appends " (Needs Info)" to the title. In that order:
# check-parked-mr.sh treats anything after the rename as the reply, so renaming first
# would un-park the merge request with its own question. The note is not resolvable, so
# it never counts as an open review thread, and it ends with `AI-Generated: Yes`, which
# is added here when the file lacks it. The issue's state labels are left alone.
#
# The title is read before anything is posted, and never retyped by the caller: one
# with backticks in it would run as a command. --lift strips the suffix and posts
# nothing.
#
# Exit codes:
#   0  Parked, or lifted: `title=<new title>` is printed.
#   5  The title could not be read. Nothing was posted.
#   Any other non-zero: a write failed. Stderr says whether the question was posted;
#      when it was, running this again would post it twice.

set -euo pipefail

if [ "$#" -ne 3 ] || [ -z "$3" ]; then
    echo "usage: bash scripts/park-mr.sh <project> <mr-iid> <question-file>|--lift" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
IID=$2
REPO="$HOST/$NAMESPACE/$PROJECT"
SUFFIX=' (Needs Info)'

if [ "$3" != --lift ] && [ ! -s "$3" ]; then
    echo "no question in $3" >&2
    exit 64
fi

MR=$(glab api --hostname "$HOST" "projects/$NAMESPACE%2F$PROJECT/merge_requests/$IID" 2>/dev/null) || MR=''
TITLE=$(printf '%s' "${MR:-null}" | jq -r '.title // empty' 2>/dev/null) || TITLE=''
if [ -z "$TITLE" ]; then
    echo "cannot read the title of !$IID in $NAMESPACE/$PROJECT on $HOST; nothing posted" >&2
    exit 5
fi
BARE=${TITLE%"$SUFFIX"}

if [ "$3" = --lift ]; then
    if [ "$BARE" != "$TITLE" ]; then
        glab mr update "$IID" -R "$REPO" --title "$BARE" >/dev/null
    fi
    echo "title=$BARE"
    exit 0
fi

QUESTION=$(cat "$3")
case $QUESTION in
    *'AI-Generated: Yes'*) ;;
    *) QUESTION+=$'\n\nAI-Generated: Yes' ;;
esac

if ! glab mr note create "$IID" -R "$REPO" --resolvable=false -m "$QUESTION" >/dev/null; then
    echo "the question was not posted, and the title is unchanged" >&2
    exit 1
fi
if ! glab mr update "$IID" -R "$REPO" --title "$BARE$SUFFIX" >/dev/null; then
    echo "the question was posted but the title was not renamed: do not post it again" >&2
    exit 1
fi
echo "title=$BARE$SUFFIX"
