#!/usr/bin/env bash
#
# Pick the one draft Pull Request this run works on, and say why every other candidate
# was passed over.
#
# Usage: bash scripts/pick-pr.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]
#        bash scripts/pick-pr.sh <owner>/<repo> <number>
#
# Candidates are open draft PRs you authored and are assigned, most recently updated
# first, account-wide or in <owner>/<repo>. Each `<owner>/<repo>#<number>` names one to
# pass over: an item an earlier run in this session already handled, parked or stopped
# on. The second form judges only the one PR named, by the same rules: how a session
# that picked several up front hands each one to its own run.
#
# A draft is passed over, with one `skipped` line on stderr saying why, when:
#   - its title ends " (Needs Info)" and check-parked.sh finds no answer from you;
#   - fetch-feedback.sh finds nothing to address - no comment of yours without your 🚀,
#     and no review summary left on the head commit - so it is a draft for some other
#     reason, such as work in progress. Asked here, from the API alone, so such a draft
#     never costs a clone and a worktree to find out;
#   - it is no longer an open draft, since search results lag.
#
# Read-only: stripping the " (Needs Info)" suffix from a pick is the caller's write.
#
# Exit codes:
#   0  Picked. Stdout is repo=, number=, url=, parked= and title= lines; for a parked
#      PR a `replies:` line follows, then your answers, one JSON object per line.
#   5  The search or the named PR could not be read; gh's message is on stderr.
#   6  Nothing to pick: no candidates, or every one was passed over (see stderr).

set -euo pipefail

usage() {
    echo "usage: bash scripts/pick-pr.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]" >&2
    echo "       bash scripts/pick-pr.sh <owner>/<repo> <number>" >&2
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

ARGS=(--draft --author=@me --assignee=@me --state=open --sort=updated --limit=30)
[ -z "$REPO" ] || ARGS+=(--repo "$REPO")

if [ -n "$NAMED" ]; then
    if ! FOUND=$(gh pr view "$NAMED" --repo "$REPO" --json number,title,url \
        --jq '[(.number | tostring), .url, .title] | @tsv' 2>"$ERR"); then
        cat "$ERR" >&2
        echo "cannot read $REPO#$NAMED" >&2
        exit 5
    fi
    FOUND="$REPO"$'\t'"$FOUND"
elif ! FOUND=$(gh search prs "${ARGS[@]}" --json number,title,url,repository \
    --jq '.[] | [.repository.nameWithOwner, (.number | tostring), .url, .title] | @tsv' 2>"$ERR"); then
    cat "$ERR" >&2
    echo "cannot search pull requests" >&2
    exit 5
fi

if [ -z "$FOUND" ]; then
    echo "no open draft pull requests authored by and assigned to you${REPO:+ in $REPO}" >&2
    exit 6
fi

SKIPPED=0
skip() {
    SKIPPED=$((SKIPPED + 1))
    echo "skipped $1: $2" >&2
}

while IFS=$'\t' read -r ITEM_REPO NUMBER URL TITLE; do
    [ -n "$NUMBER" ] || continue
    REF="$ITEM_REPO#$NUMBER"
    OWNER=${ITEM_REPO%%/*}
    NAME=${ITEM_REPO#*/}
    case $SKIP in
        *" $(lower "$REF") "*)
            skip "$REF" "already seen in this session"
            continue
            ;;
    esac

    PARKED=false
    REPLIES=
    RC=0
    case $TITLE in
        *' (Needs Info)')
            PARKED=true
            REPLIES=$(bash "$HERE/check-parked.sh" "$OWNER" "$NAME" "$NUMBER" pr 2>"$ERR") || RC=$?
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
        *)
            FEEDBACK=$(bash "$HERE/fetch-feedback.sh" "$OWNER" "$NAME" "$NUMBER" 2>"$ERR") || RC=$?
            if [ "$RC" -ne 0 ]; then
                skip "$REF" "its feedback could not be read ($(tail -n 1 "$ERR")): $URL"
                continue
            fi
            # tojson escapes every quote inside a string value, so an unescaped
            # "handled":false or a closing "on_head":true can only be the key itself.
            if ! printf '%s\n' "$FEEDBACK" |
                grep -qE '"handled":false|^\{"kind":"review".*"on_head":true\}$'; then
                skip "$REF" "a draft with no feedback of yours left to address: $URL"
                continue
            fi
            ;;
    esac

    NOW=$(gh pr view "$NUMBER" --repo "$ITEM_REPO" --json state,isDraft \
        --jq '"\(.state) \(.isDraft)"' 2>/dev/null) || NOW=
    if [ "$NOW" != "OPEN true" ]; then
        skip "$REF" "no longer an open draft"
        continue
    fi

    printf 'repo=%s\nnumber=%s\nurl=%s\nparked=%s\ntitle=%s\n' \
        "$ITEM_REPO" "$NUMBER" "$URL" "$PARKED" "$TITLE"
    if [ "$PARKED" = true ]; then
        printf 'replies:\n%s\n' "$REPLIES"
    fi
    exit 0
done <<<"$FOUND"

echo "nothing to pick: all $SKIPPED candidate(s) were passed over" >&2
exit 6
