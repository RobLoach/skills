#!/usr/bin/env bash
#
# Claim a drupal.org issue, and wait until drupalbot has assigned it to you.
#
# Usage: bash scripts/claim-issue.sh <project> <issue-iid>
#
# Posts `/do:assign me`: GitLab's own /assign needs a project role contributors lack.
# /do: commands are queued for drupalbot rather than answered: the comment lands at once
# and the assignment follows seconds later, or never. So this polls, every 5s for up to
# 96 polls by default, and for at most 8 minutes whatever LOACHBOT_CLAIM_POLL and
# LOACHBOT_CLAIM_MAX_POLLS say: a call killed by its tool timeout ends with no exit
# code, and a retry would post again.
#
# /do:assign *adds* an assignee, so the issue is re-read just before posting: one
# claimed since the search is somebody else's, and joining them would read as a takeover.
#
# Exit codes:
#   0  Yours. The assignees and labels are printed.
#   5  The authenticated user or the issue could not be read. Nothing posted.
#   6  drupalbot did not act within the wait, or posting the comment failed and it may
#      have landed anyway. The comment is public: do not post it again.
#   7  Somebody else holds the issue. Nothing posted.

set -euo pipefail

if [ "$#" -ne 2 ] || ! [[ $2 =~ ^[0-9]+$ ]]; then
    echo "usage: bash scripts/claim-issue.sh <project> <issue-iid>" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
IID=$2

POLL_SECONDS=${LOACHBOT_CLAIM_POLL:-5}
MAX_POLLS=${LOACHBOT_CLAIM_MAX_POLLS:-96}
DEADLINE=480

# A non-number would surface mid-wait as a `seq` or `sleep` error after /do: was posted.
case "$MAX_POLLS" in
    '' | *[!0-9]* | 0 | 0*) echo "LOACHBOT_CLAIM_MAX_POLLS must be an integer >= 1" >&2; exit 64 ;;
esac
# Capped so one sleep cannot carry the call past the deadline into its tool timeout.
case "$POLL_SECONDS" in
    '' | *[!0-9]* | ???*) echo "LOACHBOT_CLAIM_POLL must be an integer from 0 to 30" >&2; exit 64 ;;
esac
if [ "$POLL_SECONDS" -gt 30 ]; then
    echo "LOACHBOT_CLAIM_POLL must be an integer from 0 to 30" >&2
    exit 64
fi

api() { glab api --hostname "$HOST" "$@"; }

if ! ME=$(api user 2>/dev/null | jq -r '.username // empty') || [ -z "$ME" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

# One line, "done|pending assignees=[...] labels=[...]", or "unread" when the read
# failed. An unreadable read stays distinct from an empty assignee list: claiming over
# somebody because a dropped connection looked like "unassigned" is the mistake to avoid.
state() {
    local json
    json=$(api "projects/$NAMESPACE%2F$PROJECT/issues/$IID" 2>/dev/null) || json=''
    printf '%s' "${json:-null}" | jq -r --arg me "$ME" '
        if type != "object" then "unread"
        else
            [.assignees[].username] as $who
            | "\(if ($who | index($me)) != null then "done" else "pending" end)" +
              " assignees=[\($who | join(","))] labels=[\(.labels // [] | join(","))]"
        end'
}

STATE=$(state)
case $STATE in
    unread)
        echo "cannot read issue #$IID in $NAMESPACE/$PROJECT on $HOST" >&2
        exit 5
        ;;
    done*)
        echo "already assigned to $ME: ${STATE#done }"
        exit 0
        ;;
    *" assignees=[] "*) ;;
    *)
        echo "issue #$IID is held by somebody else: ${STATE#* }" >&2
        exit 7
        ;;
esac
# A failed post may still have reached the issue, so it is never retried.
if ! glab issue note "$IID" -R "$HOST/$NAMESPACE/$PROJECT" -m "/do:assign me" >&2; then
    echo "posting /do:assign me failed; it may still have landed, so do not post it again" >&2
    exit 6
fi

STATE=unread
for _ in $(seq 1 "$MAX_POLLS"); do
    sleep "$POLL_SECONDS"
    STATE=$(state)
    case $STATE in
        done*)
            echo "${STATE#done }"
            exit 0
            ;;
    esac
    [ "$SECONDS" -lt "$DEADLINE" ] || break
done

echo "drupalbot has not assigned #$IID to you: ${STATE#* }" >&2
exit 6
