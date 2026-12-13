#!/usr/bin/env bash
#
# Pick the one drupal.org issue this run works on, from the open issues you reported,
# and say why every candidate ahead of it was passed over.
#
# Usage: bash scripts/find-issues.sh [project] [<project>#<iid>...]
#        bash scripts/find-issues.sh <project> <iid>
#
# The second form judges one issue the user named, whoever reported it, by the same
# rules. Each `<project>#<iid>` in the first names one to pass over: an item an earlier
# run in this session already handled, parked or stopped on.
#
# Prints the pick as kind=, project=, iid=, url=, mrs=, labels= and title= lines, where
# kind is one of:
#
#   resume  assigned to you, at an open state: an earlier run stopped before an MR.
#   parked  assigned to you and `state::blocked`, and check-parked-issue.sh found
#           replies, printed after a `replies:` line, one JSON object each. Whether
#           they answer the question is the caller's to read; when they do not, it
#           runs this again with the issue named as one to pass over.
#   ready   unassigned, at an open state.
#
# Unfinished work comes first: resume, then parked, then ready. Within a kind, issues
# somebody has commented on come first, most recently updated first, so a comment still
# bumps an issue to the front; untouched ones follow oldest first, which is the order a
# planner filed them in. "Most recently updated" alone would work a fresh plan backwards.
#
# Only issues you reported: claiming somebody else's queue uninvited is not this skill's
# call. "Open state" is an allowlist - no `state::` label, `state::accepted` or
# `state::needsWork` - so a label nobody has invented yet is left alone, not guessed at.
#
# A candidate is passed over, with one `skipped` line on stderr saying why, when:
#   - resume or ready, and it has an open merge request: that is loachbot-gitlab-mr's
#     work. A parked issue keeps its merge request: the question was this skill's, so
#     the answer is too;
#   - ready, and its description says "Blocked by #n" or "Depends on #n" while #n is
#     open or unreadable: a dependency that cannot be confirmed closed is not closed;
#   - parked, and nobody has answered, or `state::blocked` was applied by hand.
#
# Exit codes:
#   0  Picked, and printed.
#   5  The authenticated user or the issue search could not be read.
#   6  Nothing to pick up: no candidates, or every one was passed over (see stderr).

set -euo pipefail

usage() {
    echo "usage: bash scripts/find-issues.sh [project] [<project>#<iid>...]" >&2
    echo "       bash scripts/find-issues.sh <project> <iid>" >&2
    exit 64
}

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
HERE=$(cd "$(dirname "$0")" && pwd)

PROJECT=
NAMED=
SKIP=' '
for ARG in "$@"; do
    case $ARG in
        *'#'*) SKIP+="$NAMESPACE/${ARG#"$NAMESPACE/"} " ;;
        '' | *[!0-9]*) [ -z "$PROJECT" ] || usage; PROJECT=$ARG ;;
        *) [ -z "$NAMED" ] || usage; NAMED=$ARG ;;
    esac
done
if [ -n "$NAMED" ] && [ -z "$PROJECT" ]; then
    usage
fi

SCOPE=$NAMESPACE/
# A named project is asked directly: in the global search, issues elsewhere could push
# this project's off the page.
ENDPOINT="issues?scope=all&"
if [ -n "$PROJECT" ]; then
    SCOPE="$NAMESPACE/$PROJECT#"
    ENDPOINT="projects/$NAMESPACE%2F$PROJECT/issues?"
fi

api() { glab api --hostname "$HOST" "$@"; }

USER_JSON=$(api user 2>/dev/null) || USER_JSON=''
ME=$(printf '%s' "${USER_JSON:-null}" | jq -r '.username // empty')
MY_ID=$(printf '%s' "${USER_JSON:-null}" | jq -r '.id // empty')
if [ -z "$ME" ] || [ -z "$MY_ID" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

if [ -n "$NAMED" ]; then
    QUERY="iids%5B%5D=$NAMED&per_page=1"
else
    QUERY="author_id=$MY_ID&state=opened&order_by=updated_at&sort=desc&per_page=100"
fi

# --paginate prints one array per page; slurp them into one.
ISSUES=$(api --paginate "$ENDPOINT$QUERY" 2>/dev/null | jq -sc 'add') || ISSUES=''
if [ "$(printf '%s' "${ISSUES:-null}" | jq -r 'type')" != "array" ]; then
    echo "cannot search issues on $HOST" >&2
    exit 5
fi

# One line per issue: kind, ref, project id, iid, merge request count, blockers, url,
# labels, title. An issue that is no candidate at all has kind "none" and, in place of
# the title, the reason; only a named issue's reason is worth printing. "-" stands in
# for no blockers and no labels: tab is whitespace to `read`, which would fold an empty
# field away and shift the title into its place.
FOUND=$(printf '%s' "$ISSUES" | jq -r --arg me "$ME" --arg scope "$SCOPE" '
    def rank: if . == "resume" then 0 elif . == "parked" then 1 elif . == "ready" then 2 else 3 end;
    [.[]
     | select(.references.full | startswith($scope))
     | . as $i
     | [$i.labels[] | select(startswith("state::"))] as $state
     | [$i.assignees[].username] as $who
     | ($state | all(IN("state::accepted", "state::needsWork"))) as $open_state
     | (($who | index($me)) != null) as $mine
     | (if $i.state != "opened" then ["none", "it is \($i.state)"]
        elif $mine and ($state | index("state::blocked")) != null then ["parked", $i.title]
        elif $mine and $open_state then ["resume", $i.title]
        elif ($who | length) == 0 and $open_state then ["ready", $i.title]
        elif $open_state then ["none", "it is assigned to \($who | join(", "))"]
        else ["none", "it is at \($state | join(", ")), which is not waiting on code"] end) as $k
     | {kind: $k[0], text: $k[1], i: $i,
        blockers: ([($i.description // "")
                    | scan("(?i)(?:blocked by|depends on):?\\s+((?:#[0-9]+(?:\\s*(?:,|and|&)\\s*)?)+)")
                    | .[0] | scan("[0-9]+")] | unique | join(",") | if . == "" then "-" else . end)}]
    | group_by(.kind | rank)
    | map((map(select(.i.user_notes_count > 0)) | sort_by(.i.updated_at) | reverse)
          + (map(select(.i.user_notes_count == 0)) | sort_by(.i.created_at)))
    | add // []
    | .[]
    | [.kind, .i.references.full, (.i.project_id | tostring), (.i.iid | tostring),
       (.i.merge_requests_count | tostring), .blockers, .i.web_url,
       (.i.labels | join(",") | if . == "" then "-" else . end), .text]
    | @tsv')

if [ -z "$FOUND" ]; then
    if [ -n "$NAMED" ]; then
        echo "no issue #$NAMED in $NAMESPACE/$PROJECT on $HOST" >&2
    else
        echo "no open issues of yours to pick up" >&2
    fi
    exit 6
fi

SKIPPED=0
skip() {
    SKIPPED=$((SKIPPED + 1))
    echo "skipped $1: $2" >&2
}

while IFS=$'\t' read -r KIND REF PID IID MRS BLOCKERS URL LABELS TEXT; do
    [ -n "$KIND" ] || continue
    [ "$LABELS" != - ] || LABELS=
    if [ "$KIND" = none ]; then
        [ -z "$NAMED" ] || skip "$REF" "$TEXT"
        continue
    fi
    case $SKIP in
        *" $REF "*)
            skip "$REF" "already seen in this session"
            continue
            ;;
    esac

    ITEM_PROJECT=${REF#"$NAMESPACE/"}
    ITEM_PROJECT=${ITEM_PROJECT%%#*}
    REPLIES=
    if [ "$KIND" = parked ]; then
        RC=0
        REPLIES=$(bash "$HERE/check-parked-issue.sh" "$ITEM_PROJECT" "$IID" 2>/dev/null) || RC=$?
        case $RC in
            0) ;;
            6)
                skip "$REF" "parked, waiting on an answer: $URL"
                continue
                ;;
            *)
                skip "$REF" "state::blocked, but not by a parking question of yours; check it by hand: $URL"
                continue
                ;;
        esac
    elif [ "$MRS" != 0 ]; then
        OPEN_MR=$(api "projects/$PID/issues/$IID/related_merge_requests" 2>/dev/null |
            jq -r '[.[] | select(.state == "opened") | .references.full] | join(", ")') ||
            OPEN_MR=unreadable
        if [ "$OPEN_MR" = unreadable ]; then
            skip "$REF" "its merge requests could not be read"
            continue
        elif [ -n "$OPEN_MR" ]; then
            skip "$REF" "has an open merge request, $OPEN_MR: loachbot-gitlab-mr's work"
            continue
        fi
    fi

    if [ "$KIND" = ready ] && [ "$BLOCKERS" != - ]; then
        OPEN_BLOCKER=
        for BLOCKER in ${BLOCKERS//,/ }; do
            STATE=$(api "projects/$PID/issues/$BLOCKER" 2>/dev/null | jq -r '.state // empty') ||
                STATE=
            if [ "$STATE" != closed ]; then
                OPEN_BLOCKER="#$BLOCKER (${STATE:-unreadable})"
                break
            fi
        done
        if [ -n "$OPEN_BLOCKER" ]; then
            skip "$REF" "blocked by $OPEN_BLOCKER"
            continue
        fi
    fi

    printf 'kind=%s\nproject=%s\niid=%s\nurl=%s\nmrs=%s\nlabels=%s\ntitle=%s\n' \
        "$KIND" "$ITEM_PROJECT" "$IID" "$URL" "$MRS" "$LABELS" "$TEXT"
    if [ "$KIND" = parked ]; then
        printf 'replies:\n%s\n' "$REPLIES"
    fi
    exit 0
done <<<"$FOUND"

echo "nothing to pick up: $SKIPPED candidate(s) passed over" >&2
exit 6
