#!/usr/bin/env bash
#
# Pick the one merge request this run works on, with everything Step 1 has to know about
# it, and say why every other candidate was passed over.
#
# Usage: bash scripts/pick-mr.sh [project] [<project>!<iid>...]
#        bash scripts/pick-mr.sh <project> <iid>
#
# The first form searches your open merge requests with find-mrs.sh; each
# `<project>!<iid>` names one to pass over: an item an earlier run in this session
# already handled, parked or stopped on. The second judges one merge request the user
# named, whoever wrote it, by the same guards.
#
# Searched candidates are taken in this order, each tier most recently updated first:
#   1. a job failing (forgiven ones included, `failing=?` too), or a conflict GitLab
#      has confirmed;
#   2. nothing failing, but behind its target with GitLab's merge check never run
#      (`conflicts=?`): only a local rebase can tell.
# One with nothing failing and no conflict is not work, and is counted, not listed. A
# named merge request skips this triage: the user asked for it.
#
# Every candidate, named or found, then has to pass:
#   - a title ending " (Needs Info)" needs an answer (check-parked-mr.sh);
#   - its branch must live in a fork (mr-issue-ref.sh); a fork that is not an issue fork
#     has no issue, and is picked with `issue: null`;
#   - its issue must be readable (read-issue.sh) and still open to work: an unreadable
#     issue fails closed, because a force-push resets a reviewed-and-tested status, and
#     one at `state::blocked` is parked there, waiting on a person.
# Each one that does not is a `skipped` line on stderr with the reason.
#
# Emits one JSON object for the pick: ref, project, iid, title, web_url, author, mine,
# draft, source_branch, target_branch, source_project_id, tier (1, 2, or "named"),
# failing, behind, conflicts (null when named), parked, replies [{author, created_at,
# body}], issue_ref, issue (read-issue.sh's object, or null).
#
# Exit codes:
#   0  Picked. JSON on stdout.
#   5  The authenticated user, the search, or a named merge request could not be read.
#   6  Nothing to pick: no open merge requests, none needing work, or every candidate
#      was passed over (see stderr).

set -euo pipefail

usage() {
    echo "usage: bash scripts/pick-mr.sh [project] [<project>!<iid>...]" >&2
    echo "       bash scripts/pick-mr.sh <project> <iid>" >&2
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
        *'!'*) SKIP+="$NAMESPACE/${ARG#"$NAMESPACE/"} " ;;
        '' | *[!0-9]*) [ -z "$PROJECT" ] || usage; PROJECT=$ARG ;;
        *) [ -z "$NAMED" ] || usage; NAMED=$ARG ;;
    esac
done
if [ -n "$NAMED" ] && [ -z "$PROJECT" ]; then
    usage
fi

api() { glab api --hostname "$HOST" "$@"; }

ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT

if ! ME=$(api user 2>/dev/null | jq -r '.username // empty') || [ -z "$ME" ]; then
    echo "cannot read the authenticated user from $HOST" >&2
    exit 5
fi

# Candidate lines: tier, ref, failing, behind, conflicts.
CLEAN=0
if [ -n "$NAMED" ]; then
    CANDIDATES="named"$'\t'"$NAMESPACE/$PROJECT!$NAMED"$'\t'"-"$'\t'"-"$'\t'"-"
else
    RC=0
    if [ -n "$PROJECT" ]; then
        LIST=$(bash "$HERE/find-mrs.sh" "$PROJECT") || RC=$?
    else
        LIST=$(bash "$HERE/find-mrs.sh") || RC=$?
    fi
    case $RC in
        0) ;;
        6) exit 6 ;;
        *) exit 5 ;;
    esac
    TRIAGED=$(printf '%s\n' "$LIST" | awk -F'\t' '
        {
            failing = $4; sub(/^failing=/, "", failing)
            behind = $5; sub(/^behind=/, "", behind)
            conflicts = $6; sub(/^conflicts=/, "", conflicts)
            tier = 0
            if (failing != "0" || conflicts == "yes") tier = 1
            else if (conflicts == "?" && behind != "0") tier = 2
            print tier "\t" $1 "\t" failing "\t" behind "\t" conflicts
        }')
    CLEAN=$(printf '%s\n' "$TRIAGED" | awk -F'\t' '$1 == 0' | wc -l | tr -d ' ')
    # Stable, so each tier keeps find-mrs.sh's most-recently-updated order.
    CANDIDATES=$(printf '%s\n' "$TRIAGED" | awk -F'\t' '$1 == 1'; printf '%s\n' "$TRIAGED" | awk -F'\t' '$1 == 2')
fi

SKIPPED=0
skip() {
    SKIPPED=$((SKIPPED + 1))
    echo "skipped $1: $2" >&2
}

while IFS=$'\t' read -r TIER REF FAILING BEHIND CONFLICTS; do
    [ -n "$REF" ] || continue
    case $SKIP in
        *" $REF "*)
            skip "$REF" "already seen in this session"
            continue
            ;;
    esac
    ITEM=${REF#"$NAMESPACE/"}
    ITEM_PROJECT=${ITEM%%!*}
    IID=${ITEM##*!}

    MR=$(api "projects/$NAMESPACE%2F$ITEM_PROJECT/merge_requests/$IID" 2>/dev/null) || MR=''
    if [ "$(printf '%s' "${MR:-null}" | jq -r '.iid // empty' 2>/dev/null)" = "" ]; then
        if [ -n "$NAMED" ]; then
            echo "cannot read merge request !$IID in $NAMESPACE/$ITEM_PROJECT on $HOST" >&2
            exit 5
        fi
        skip "$REF" "it could not be read"
        continue
    fi
    URL=$(printf '%s' "$MR" | jq -r '.web_url')

    PARKED=false
    REPLIES=
    case $(printf '%s' "$MR" | jq -r '.title') in
        *' (Needs Info)')
            PARKED=true
            RC=0
            REPLIES=$(bash "$HERE/check-parked-mr.sh" "$ITEM_PROJECT" "$IID" 2>"$ERR") || RC=$?
            case $RC in
                0) ;;
                6)
                    skip "$REF" "parked, waiting on an answer: $URL"
                    continue
                    ;;
                *)
                    skip "$REF" "titled (Needs Info), but $(tail -n 1 "$ERR"); check it by hand: $URL"
                    continue
                    ;;
            esac
            ;;
    esac

    RC=0
    ISSUE_REF=$(bash "$HERE/mr-issue-ref.sh" "$ITEM_PROJECT" "$IID" 2>"$ERR") || RC=$?
    case $RC in
        0) ;;
        6) ISSUE_REF= ;;
        7)
            skip "$REF" "its branch lives in $NAMESPACE/$ITEM_PROJECT itself, not a fork; pushing would rewrite the canonical repository"
            continue
            ;;
        *)
            skip "$REF" "its fork could not be read, so its issue cannot be checked"
            continue
            ;;
    esac

    ISSUE=null
    if [ -n "$ISSUE_REF" ]; then
        RC=0
        ISSUE=$(bash "$HERE/read-issue.sh" "$ITEM_PROJECT" "$ISSUE_REF" 2>"$ERR") || RC=$?
        if [ "$RC" -ne 0 ]; then
            skip "$REF" "its issue $ISSUE_REF could not be checked ($(tail -n 1 "$ERR"))"
            continue
        fi
        if [ "$(printf '%s' "$ISSUE" | jq -r '.actionable')" != true ]; then
            skip "$REF" "its issue is $(printf '%s' "$ISSUE" | jq -r '.status'): $(printf '%s' "$ISSUE" | jq -r '.url')"
            continue
        fi
        if [ "$(printf '%s' "$ISSUE" | jq -r '.labels | index("state::blocked") != null')" = true ]; then
            skip "$REF" "its issue is state::blocked, waiting on a person: $(printf '%s' "$ISSUE" | jq -r '.url')"
            continue
        fi
    fi

    # Replies and the issue travel on stdin: one argument is capped at 128 KiB on Linux,
    # and an issue summary can be longer.
    {
        printf '%s\n' "$MR"
        printf '%s\n' "$ISSUE"
        printf '%s\n' "$REPLIES" | jq -sc '.'
    } | jq -s \
        --arg ref "$REF" --arg project "$ITEM_PROJECT" --arg me "$ME" --arg tier "$TIER" \
        --arg failing "$FAILING" --arg behind "$BEHIND" --arg conflicts "$CONFLICTS" \
        --arg issue_ref "$ISSUE_REF" --argjson parked "$PARKED" '
        def num: if test("^[0-9]+$") then tonumber elif . == "-" then null else . end;
        .[0] as $mr
        | {
            ref: $ref,
            project: $project,
            iid: $mr.iid,
            title: $mr.title,
            web_url: $mr.web_url,
            author: $mr.author.username,
            mine: ($mr.author.username == $me),
            draft: ($mr.draft // false),
            source_branch: $mr.source_branch,
            target_branch: $mr.target_branch,
            source_project_id: $mr.source_project_id,
            tier: ($tier | num),
            failing: ($failing | num),
            behind: ($behind | num),
            conflicts: (if $conflicts == "-" then null else $conflicts end),
            parked: $parked,
            replies: .[2],
            issue_ref: (if $issue_ref == "" then null else $issue_ref end),
            issue: .[1]
        }'
    exit 0
done <<<"$CANDIDATES"

if [ "$CLEAN" -gt 0 ]; then
    echo "$CLEAN merge request(s) have nothing failing and no conflict: left alone" >&2
fi
echo "nothing to pick: $SKIPPED candidate(s) passed over" >&2
exit 6
