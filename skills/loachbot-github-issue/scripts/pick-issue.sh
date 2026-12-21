#!/usr/bin/env bash
#
# Pick the one issue this run works on, and say why every other candidate was passed over.
#
# Usage: bash scripts/pick-issue.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]
#        bash scripts/pick-issue.sh <owner>/<repo> <number>
#
# Candidates are open issues you created and are assigned, account-wide or in
# <owner>/<repo>. Each `<owner>/<repo>#<number>` names one to pass over: an item an
# earlier run in this session already handled, parked or stopped on. The second form
# judges only the one issue named, by the same rules: how a session that picked several
# up front hands each one to its own run.
#
# Order: issues somebody has commented on come first, most recently updated first, so a
# comment still bumps an issue to the front. Issues nobody has touched follow oldest
# first, which is the order a planner filed them in; "most recently updated" alone would
# work a fresh plan backwards.
#
# An issue is passed over, with one `skipped` line on stderr saying why, when:
#   - its title ends " (Needs Info)" and check-parked.sh finds no answer from you;
#   - its body says "Blocked by #n" or "Depends on #n" and #n is still open, or cannot
#     be read: a dependency that cannot be confirmed closed is not closed;
#   - it is no longer open and assigned to you, since search results lag.
#
# Read-only: stripping the " (Needs Info)" suffix from a pick is the caller's write.
#
# Exit codes:
#   0  Picked. Stdout is repo=, number=, url=, parked= and title= lines; for a parked
#      issue a `replies:` line follows, then your answers, one JSON object per line.
#   5  The logged-in user, the search or the named issue could not be read; gh's
#      message is on stderr.
#   6  Nothing to pick: no candidates, or every one was passed over (see stderr).

set -euo pipefail

usage() {
    echo "usage: bash scripts/pick-issue.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]" >&2
    echo "       bash scripts/pick-issue.sh <owner>/<repo> <number>" >&2
    exit 64
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

REPO=
NAMED=
SKIP=' '
for ARG in "$@"; do
    case $ARG in
        */*'#'*) SKIP+="$(lower "$ARG") " ;;
        */*) [ -z "$REPO" ] || usage; REPO=$ARG ;;
        *[!0-9]* | '') usage ;;
        *) [ -z "$NAMED" ] || usage; NAMED=$ARG ;;
    esac
done
[ -z "$NAMED" ] || [ -n "$REPO" ] || usage

HERE=$(cd "$(dirname "$0")" && pwd)
ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT

if ! ME=$(gh api user --jq '.login' 2>"$ERR") || [ -z "$ME" ]; then
    cat "$ERR" >&2
    echo "cannot read the logged-in user" >&2
    exit 5
fi

ARGS=(--author=@me --assignee=@me --state=open --sort=updated --limit=30)
[ -z "$REPO" ] || ARGS+=(--repo "$REPO")

# A "-" stands in for no blockers: tab is whitespace to `read`, which would fold an
# empty field away and shift the title into its place.
ORDER='(map(select(.commentsCount > 0)) + (map(select(.commentsCount == 0)) | sort_by(.createdAt)))
       | .[]
       | [.repository.nameWithOwner, (.number | tostring), .url,
          ([(.body // "")
            | scan("(?i)(?:blocked by|depends on):?\\s+((?:#[0-9]+(?:\\s*(?:,|and|&)\\s*)?)+)")
            | .[0] | scan("[0-9]+")] | unique | join(",") | if . == "" then "-" else . end),
          .title]
       | @tsv'

if [ -n "$NAMED" ]; then
    # The REST read, reshaped as one search result so the same order and rules apply.
    if ! FOUND=$(gh api "repos/$REPO/issues/$NAMED" \
        --jq "[select(.pull_request == null)
               | {repository: {nameWithOwner: (.repository_url | sub(\".*/repos/\"; \"\"))},
                  number, title, url: .html_url, body, commentsCount: .comments,
                  createdAt: .created_at}] | $ORDER" 2>"$ERR"); then
        cat "$ERR" >&2
        echo "cannot read $REPO#$NAMED" >&2
        exit 5
    fi
elif ! FOUND=$(gh search issues "${ARGS[@]}" \
    --json number,title,url,repository,body,commentsCount,createdAt \
    --jq "$ORDER" 2>"$ERR"); then
    cat "$ERR" >&2
    echo "cannot search issues" >&2
    exit 5
fi

if [ -z "$FOUND" ]; then
    if [ -n "$NAMED" ]; then
        echo "skipped $REPO#$NAMED: not an issue" >&2
    else
        echo "no open issues created by and assigned to you${REPO:+ in $REPO}" >&2
    fi
    exit 6
fi

SKIPPED=0
skip() {
    SKIPPED=$((SKIPPED + 1))
    echo "skipped $1: $2" >&2
}

while IFS=$'\t' read -r ITEM_REPO NUMBER URL BLOCKERS TITLE; do
    [ -n "$NUMBER" ] || continue
    REF="$ITEM_REPO#$NUMBER"
    case $SKIP in
        *" $(lower "$REF") "*)
            skip "$REF" "already seen in this session"
            continue
            ;;
    esac

    PARKED=false
    REPLIES=
    case $TITLE in
        *' (Needs Info)')
            PARKED=true
            RC=0
            REPLIES=$(bash "$HERE/check-parked.sh" "${ITEM_REPO%%/*}" "${ITEM_REPO#*/}" "$NUMBER" 2>"$ERR") || RC=$?
            case $RC in
                0) ;;
                6)
                    skip "$REF" "parked, waiting on your answer: $URL"
                    continue
                    ;;
                *)
                    skip "$REF" "titled (Needs Info), but $(tail -n 1 "$ERR"); check it by hand: $URL"
                    continue
                    ;;
            esac
            ;;
    esac

    OPEN_BLOCKER=
    if [ "$BLOCKERS" != - ]; then
        for BLOCKER in ${BLOCKERS//,/ }; do
            STATE=$(gh api "repos/$ITEM_REPO/issues/$BLOCKER" --jq '.state' 2>/dev/null) || STATE=unreadable
            if [ "$STATE" != closed ]; then
                OPEN_BLOCKER="#$BLOCKER ($STATE)"
                break
            fi
        done
    fi
    if [ -n "$OPEN_BLOCKER" ]; then
        skip "$REF" "blocked by $OPEN_BLOCKER"
        continue
    fi

    NOW=$(gh api "repos/$ITEM_REPO/issues/$NUMBER" \
        --jq '"\(.state) ,\([.assignees[].login] | join(",")),"' 2>/dev/null) || NOW=
    case $(lower "$NOW") in
        "open "*",$(lower "$ME"),"*) ;;
        *)
            skip "$REF" "no longer open and assigned to you"
            continue
            ;;
    esac

    printf 'repo=%s\nnumber=%s\nurl=%s\nparked=%s\ntitle=%s\n' \
        "$ITEM_REPO" "$NUMBER" "$URL" "$PARKED" "$TITLE"
    if [ "$PARKED" = true ]; then
        printf 'replies:\n%s\n' "$REPLIES"
    fi
    exit 0
done <<<"$FOUND"

echo "nothing to pick: all $SKIPPED candidate(s) were passed over" >&2
exit 6
