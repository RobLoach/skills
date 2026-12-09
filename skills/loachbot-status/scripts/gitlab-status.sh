#!/usr/bin/env bash
#
# List what the GitLab skills have left open on drupal.org, sorted by whose move it is.
#
# Usage: bash scripts/gitlab-status.sh
#
# Three list calls and nothing else: issues assigned to you, merge requests you
# authored, and merge requests naming you reviewer. Read-only. It reads only what a list
# returns, so it does not look inside pipelines: `bash scripts/find-mrs.sh` in
# loachbot-gitlab-mr is the per-job view.
#
# Prints one line per item, `<kind>\t<reference>\t<url>\t<title>`, where <kind> is:
#   answer    parked: an issue you hold at state::blocked, or a merge request of yours
#             renamed " (Needs Info)". A question is waiting; one already answered still
#             shows here until the next fixer run un-parks it.
#   threads   a merge request of yours with unresolved review threads. The MR Fixer will
#             not hand it back for review until you have dealt with them.
#   conflict  a merge request of yours GitLab says cannot be merged: MR Fixer work.
#   review    somebody else's merge request naming you reviewer.
#   claimed   an issue still assigned to you and not parked: a run in flight, or one
#             that stopped before handing back.
#   open      any other open merge request of yours, waiting on a maintainer.
#
# Exit codes:
#   0  Items printed.
#   5  The authenticated user or a list could not be read. Nothing is printed, since
#      half a status reads as "nothing else is waiting".
#   6  Nothing open: no issue assigned to you, no merge request by you or for you.

set -euo pipefail

if [ "$#" -ne 0 ]; then
    echo "usage: bash scripts/gitlab-status.sh" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}

api() { glab api --hostname "$HOST" "$@"; }

USER_JSON=$(api user 2>/dev/null) || USER_JSON=''
ME=$(printf '%s' "${USER_JSON:-null}" | jq -r '.username // empty')
MY_ID=$(printf '%s' "${USER_JSON:-null}" | jq -r '.id // empty')
if [ -z "$ME" ] || [ -z "$MY_ID" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

# list <what, for the error> <endpoint>
list() {
    local page
    page=$(api "$2" 2>/dev/null) || page=''
    if [ "$(printf '%s' "${page:-null}" | jq -r 'type' 2>/dev/null)" != "array" ]; then
        echo "cannot list $1 on $HOST" >&2
        exit 5
    fi
    printf '%s' "$page"
}

COMMON='state=opened&scope=all&order_by=updated_at&sort=desc&per_page=100'
ISSUES=$(list "your assigned issues" "issues?assignee_id=$MY_ID&$COMMON")
MINE=$(list "your merge requests" "merge_requests?author_id=$MY_ID&$COMMON")
REVIEWS=$(list "merge requests to review" "merge_requests?reviewer_id=$MY_ID&$COMMON")

LINES=$(jq -rn --argjson issues "$ISSUES" --argjson mine "$MINE" --argjson reviews "$REVIEWS" \
    --arg me "$ME" --arg scope "$NAMESPACE/" '
    def here: map(select(.references.full | startswith($scope)));
    def line(kind): [kind, .references.full, .web_url, .title] | @tsv;
    def parked: .title | endswith(" (Needs Info)");
    def blocked: .labels | index("state::blocked") != null;
    def threads: .blocking_discussions_resolved == false;
    def conflict: .has_conflicts == true or .merge_status == "cannot_be_merged";
    ($issues | here) as $i | ($mine | here) as $m
    | ($reviews | here | map(select(.author.username != $me))) as $r
    | ($i | map(select(blocked) | line("answer")))
    + ($m | map(select(parked) | line("answer")))
    + ($m | map(select((parked | not) and threads) | line("threads")))
    + ($m | map(select((parked | not) and (threads | not) and conflict) | line("conflict")))
    + ($r | map(line("review")))
    + ($i | map(select(blocked | not) | line("claimed")))
    + ($m | map(select((parked or threads or conflict) | not) | line("open")))
    | .[]')

if [ -z "$LINES" ]; then
    echo "nothing open on $HOST" >&2
    exit 6
fi
printf '%s\n' "$LINES"
