#!/usr/bin/env bash
#
# List the open drupal.org merge requests waiting on your review, most recently updated
# first, leaving out the ones you have already reviewed at their current commit.
#
# Usage: bash scripts/find-reviews.sh [<project>!<iid>...]
#
# "Waiting on you" is reviewer or assignee - projects differ on which they use - and
# never one you wrote. Each `<project>!<iid>` names one to pass over: an item an earlier
# run in this session already reviewed.
#
# A review's summary note ends with the hidden marker `<!-- loachbot:review <sha> -->`,
# the head commit it covered. That is the only memory a later run has: without it,
# "review the next one" picks the same most recently updated merge request every time.
#
# Prints one line per merge request still to review, the first being the one to take:
#   <namespace>/<project>!<iid>\t<author>\treviewed=<never|stale>\t<title>
# `stale` means you reviewed an earlier commit and the author has pushed since. Ones
# reviewed at the current head are `skipped` lines on stderr.
#
# Exit codes:
#   0  Merge requests printed.
#   5  The authenticated user or the search could not be read.
#   6  Nothing to review: none waiting on you, or all reviewed at their current head.

set -euo pipefail

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}

SKIP=' '
for ARG in "$@"; do
    case $ARG in
        *'!'*) SKIP+="$NAMESPACE/${ARG#"$NAMESPACE/"} " ;;
        *)
            echo "usage: bash scripts/find-reviews.sh [<project>!<iid>...]" >&2
            exit 64
            ;;
    esac
done

api() { glab api --hostname "$HOST" "$@"; }

USER_JSON=$(api user 2>/dev/null) || USER_JSON=''
ME=$(printf '%s' "${USER_JSON:-null}" | jq -r '.username // empty')
MY_ID=$(printf '%s' "${USER_JSON:-null}" | jq -r '.id // empty')
if [ -z "$ME" ] || [ -z "$MY_ID" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

LIST='[]'
for ROLE in reviewer_id assignee_id; do
    PAGE=$(api "merge_requests?$ROLE=$MY_ID&state=opened&scope=all&order_by=updated_at&sort=desc&per_page=30" \
        2>/dev/null) || PAGE=''
    if [ "$(printf '%s' "${PAGE:-null}" | jq -r 'type' 2>/dev/null)" != "array" ]; then
        echo "cannot search merge requests by $ROLE on $HOST" >&2
        exit 5
    fi
    LIST=$(printf '%s\n%s' "$LIST" "$PAGE" | jq -sc 'add')
done

CANDIDATES=$(printf '%s' "$LIST" | jq -r --arg me "$ME" --arg scope "$NAMESPACE/" '
    map(select(.author.username != $me and (.references.full | startswith($scope))))
    | unique_by(.references.full) | sort_by(.updated_at) | reverse | .[]
    | [.references.full, (.project_id | tostring), (.iid | tostring), .sha, .author.username, .title]
    | @tsv')

if [ -z "$CANDIDATES" ]; then
    echo "no merge requests are waiting on your review" >&2
    exit 6
fi

PRINTED=0
while IFS=$'\t' read -r REF PID IID SHA AUTHOR TITLE; do
    [ -n "$REF" ] || continue
    case $SKIP in
        *" $REF "*)
            echo "skipped $REF: already seen in this session" >&2
            continue
            ;;
    esac
    # An unreadable note list reads as never reviewed: a second review is the cheaper
    # mistake, and review-context.sh shows the earlier threads before anything is posted.
    LAST=$(api --paginate "projects/$PID/merge_requests/$IID/notes?sort=asc&order_by=created_at&per_page=100" \
        2>/dev/null | jq -rs --arg me "$ME" '
            [add[]? | select(.author.username == $me)
             | (.body | capture("<!-- loachbot:review (?<sha>[0-9a-f]{40}) -->")? | .sha)]
            | last // empty') || LAST=
    if [ -n "$LAST" ] && [ "$LAST" = "$SHA" ]; then
        echo "skipped $REF: already reviewed at its current commit" >&2
        continue
    fi
    REVIEWED=never
    [ -z "$LAST" ] || REVIEWED=stale
    printf '%s\t%s\treviewed=%s\t%s\n' "$REF" "$AUTHOR" "$REVIEWED" "$TITLE"
    PRINTED=$((PRINTED + 1))
done <<<"$CANDIDATES"

if [ "$PRINTED" -eq 0 ]; then
    echo "nothing to review: every merge request waiting on you is reviewed at its current commit" >&2
    exit 6
fi
