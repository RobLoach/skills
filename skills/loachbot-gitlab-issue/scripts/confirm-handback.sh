#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Confirm that drupalbot acted on a handback comment the caller has already posted.
#
# Usage: bash scripts/confirm-handback.sh <project> <issue-iid>
#
# /do: commands are queued for drupalbot rather than answered: the comment lands at once
# and the label follows seconds later, or never. Posts nothing; waits until the issue
# carries `state::needsReview` and is not assigned to you. Polls every 5s for up to 96
# polls by default, and for at most 8 minutes whatever LOACHBOT_HANDBACK_POLL and
# LOACHBOT_HANDBACK_MAX_POLLS say: a call killed by its tool timeout ends with no exit
# code.
#
# Exit codes:
#   0  Handed back. The assignees and labels are printed.
#   5  The authenticated user could not be read, so nothing was confirmed.
#   6  Not at needs-review and unassigned within the wait. The handback comment is
#      public: do not post it again.

set -euo pipefail

if [ "$#" -ne 2 ] || ! [[ $2 =~ ^[0-9]+$ ]]; then
    echo "usage: bash scripts/confirm-handback.sh <project> <issue-iid>" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
IID=$2
LABEL=state::needsReview

POLL_SECONDS=${LOACHBOT_HANDBACK_POLL:-5}
MAX_POLLS=${LOACHBOT_HANDBACK_MAX_POLLS:-96}
DEADLINE=480

# A non-number would surface mid-wait as a `seq` or `sleep` error.
case "$MAX_POLLS" in
    '' | *[!0-9]* | 0 | 0*) echo "LOACHBOT_HANDBACK_MAX_POLLS must be an integer >= 1" >&2; exit 64 ;;
esac
# Capped so one sleep cannot carry the call past the deadline into its tool timeout.
case "$POLL_SECONDS" in
    '' | *[!0-9]* | ???*) echo "LOACHBOT_HANDBACK_POLL must be an integer from 0 to 30" >&2; exit 64 ;;
esac
if [ "$POLL_SECONDS" -gt 30 ]; then
    echo "LOACHBOT_HANDBACK_POLL must be an integer from 0 to 30" >&2
    exit 64
fi

api() { glab api --hostname "$HOST" "$@"; }

# Without a username every issue reads as "not assigned to you", and this would confirm
# without drupalbot having done a thing.
if ! ME=$(api user 2>/dev/null | jq -r '.username // empty') || [ -z "$ME" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

# One line, "done|pending assignees=[...] labels=[...]", or "unread" when the read failed.
state() {
    local json
    json=$(api "projects/$NAMESPACE%2F$PROJECT/issues/$IID" 2>/dev/null) || json=''
    printf '%s' "${json:-null}" | jq -r --arg me "$ME" --arg label "$LABEL" '
        if type != "object" then "unread"
        else
            [.assignees[].username] as $who
            | (.labels // []) as $labels
            | "\(if ($who | index($me)) == null and ($labels | index($label)) != null
                 then "done" else "pending" end)" +
              " assignees=[\($who | join(","))] labels=[\($labels | join(","))]"
        end'
}

# The first look is immediate: on a rerun drupalbot has usually long since acted.
STATE=$(state)
POLLS=0
while :; do
    case $STATE in
        done*)
            echo "${STATE#done }"
            exit 0
            ;;
    esac
    POLLS=$((POLLS + 1))
    if [ "$POLLS" -gt "$MAX_POLLS" ] || [ "$SECONDS" -ge "$DEADLINE" ]; then
        break
    fi
    sleep "$POLL_SECONDS"
    STATE=$(state)
done

echo "drupalbot has not finished the handback on #$IID: ${STATE#* }" >&2
exit 6
