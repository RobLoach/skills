#!/usr/bin/env bash
#
# File an approved plan into a drupal.org project's GitLab queue: every issue in plan
# order, then the label notes in reverse.
#
# Usage: bash scripts/file-plan.sh <project> <plan-dir>
#
# <plan-dir> holds one set of files per approved item, numbered 1..N in plan order with
# no gaps:
#   <n>.title    the title, on its first line
#   <n>.md       the body
#   <n>.labels   optional, one label per line
#
# Order is the reason this is a script. `loachbot-gitlab-issue` takes untouched issues
# oldest first, so issues are created 1..N. But GitLab silently drops labels a
# non-member may not set, the only way to add them is a `/do:label` note, and a note
# makes an issue "commented on", which the fixer takes most recently updated first. So
# the notes go last, N..1, and not at all until every issue exists: notes posted before
# a failed run was finished would put the early items behind the late ones.
#
# A body line that reads exactly `Blocked by item <m>` becomes `Blocked by #<iid>` of
# item m, which must come earlier in the plan: the number does not exist until then.
# A body without an `AI-Generated: Yes` line gets one. What was sent is kept as
# <n>.sent.md.
#
# Labels are sent only when the project defines them: an undefined label is created on
# filing, a near-duplicate spelling in somebody else's queue. A `state::` label is never
# sent: triage is the maintainers'. Each one left out is a `skipped label` line on
# stderr.
#
# <n>.filed records what was created, so a second run files only what the first did not
# and can be repeated after a failure. A create that failed may still have landed: look
# at the queue before running again.
#
# Prints one line per item, `<n> <url> iid=<iid> labels=<what GitLab kept>`.
#
# Exit codes:
#   0  Every item is filed, and every label GitLab dropped has its note.
#   1  A create or a label note failed. stderr names it; items already filed are printed.
#   3  The plan directory is malformed. Nothing posted.
#   5  The project or its labels could not be read. Nothing posted.
#   6  The project's queue is not on GitLab, so there is nothing to file against.

set -euo pipefail

if [ "$#" -ne 2 ] || [ ! -d "$2" ]; then
    echo "usage: bash scripts/file-plan.sh <project> <plan-dir>" >&2
    exit 64
fi

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
DIR=$2
ENC="$NAMESPACE%2F$PROJECT"

api() { glab api --hostname "$HOST" "$@"; }

malformed() {
    echo "$1" >&2
    exit 3
}

# --- The plan, checked whole before anything is posted ---------------------------------

COUNT=0
while [ -f "$DIR/$((COUNT + 1)).title" ]; do
    COUNT=$((COUNT + 1))
done
[ "$COUNT" -gt 0 ] || malformed "no 1.title in $DIR"
TITLES=$(find "$DIR" -maxdepth 1 -name '*.title' | wc -l)
[ "$TITLES" -eq "$COUNT" ] || malformed "items in $DIR are not numbered 1..N without gaps"

for n in $(seq 1 "$COUNT"); do
    [ -n "$(head -n 1 "$DIR/$n.title" | tr -d '[:space:]')" ] || malformed "$n.title is empty"
    [ -s "$DIR/$n.md" ] || malformed "$n.md is missing or empty"
    while read -r m; do
        if [ "$m" -lt 1 ] || [ "$m" -ge "$n" ]; then
            malformed "$n.md is blocked by item $m, which is not earlier in the plan"
        fi
    done < <(sed -n 's/^Blocked by item \([0-9][0-9]*\)$/\1/p' "$DIR/$n.md")
done

# --- The project -----------------------------------------------------------------------

META=$(api "projects/$ENC" 2>/dev/null) || META=''
# The path is compared, not just read: a redirect from a renamed or moved project would
# otherwise file the plan somewhere the user never approved.
if [ "$(printf '%s' "${META:-null}" | jq -r '.path_with_namespace // empty')" != "$NAMESPACE/$PROJECT" ]; then
    echo "cannot read $NAMESPACE/$PROJECT on $HOST" >&2
    exit 5
fi
if [ "$(printf '%s' "$META" | jq -r '.issues_enabled')" != "true" ]; then
    echo "$NAMESPACE/$PROJECT keeps its queue on drupal.org: nothing to file against" >&2
    exit 6
fi
echo "filing into $(printf '%s' "$META" | jq -r '.web_url')" >&2

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if ! api --paginate "projects/$ENC/labels?per_page=100" 2>/dev/null |
    jq -r -s 'add | .[].name' >"$TMP/defined" 2>/dev/null; then
    echo "cannot read the labels of $NAMESPACE/$PROJECT" >&2
    exit 5
fi

# --- Create, 1..N ----------------------------------------------------------------------

for n in $(seq 1 "$COUNT"); do
    if [ -s "$DIR/$n.filed" ]; then
        cat "$DIR/$n.filed"
        continue
    fi

    cp "$DIR/$n.md" "$DIR/$n.sent.md"
    while read -r m; do
        iid=$(sed -n 's/.* iid=\([0-9]*\) .*/\1/p' "$DIR/$m.filed")
        sed -i "s/^Blocked by item $m\$/Blocked by #$iid/" "$DIR/$n.sent.md"
    done < <(sed -n 's/^Blocked by item \([0-9][0-9]*\)$/\1/p' "$DIR/$n.md")
    grep -qx 'AI-Generated: Yes' "$DIR/$n.sent.md" ||
        printf '\nAI-Generated: Yes\n' >>"$DIR/$n.sent.md"

    : >"$TMP/want"
    if [ -f "$DIR/$n.labels" ]; then
        while IFS= read -r label || [ -n "$label" ]; do
            [ -n "$label" ] || continue
            case $label in
                state::*) echo "skipped label $n $label: triage is the maintainers'" >&2 ;;
                *)
                    if grep -qxF -- "$label" "$TMP/defined"; then
                        echo "$label" >>"$TMP/want"
                    else
                        echo "skipped label $n $label: the project does not define it" >&2
                    fi
                    ;;
            esac
        done <"$DIR/$n.labels"
    fi

    ARGS=(-f "title=$(head -n 1 "$DIR/$n.title")")
    [ ! -s "$TMP/want" ] || ARGS+=(-f "labels=$(paste -sd, "$TMP/want")")
    RESP=$(api -X POST "projects/$ENC/issues" "${ARGS[@]}" -F "description=@$DIR/$n.sent.md" 2>/dev/null) || RESP=''
    if [ -z "$(printf '%s' "${RESP:-null}" | jq -r '.iid // empty' 2>/dev/null)" ]; then
        echo "creating item $n failed; it may still have landed, so look at the queue before running this again" >&2
        exit 1
    fi

    printf '%s' "$RESP" | jq -r --rawfile want "$TMP/want" \
        '($want | split("\n") | map(select(length > 0))) - (.labels // []) | .[]' >"$DIR/$n.missing"
    printf '%s' "$RESP" | jq -r --arg n "$n" \
        '"\($n) \(.web_url) iid=\(.iid) labels=\(.labels // [] | join(","))"' >"$DIR/$n.filed"
    cat "$DIR/$n.filed"
done

# --- Label notes, N..1 -----------------------------------------------------------------

FAILED=0
for n in $(seq "$COUNT" -1 1); do
    if [ ! -s "$DIR/$n.missing" ] || [ -e "$DIR/$n.noted" ]; then
        continue
    fi
    iid=$(sed -n 's/.* iid=\([0-9]*\) .*/\1/p' "$DIR/$n.filed")
    # Marked before posting: a failed post may still have landed, so it is never retried.
    : >"$DIR/$n.noted"
    if glab issue note "$iid" -R "$HOST/$NAMESPACE/$PROJECT" \
        -m "$(sed 's/.*/\/do:label ~"&"/' "$DIR/$n.missing")" >&2; then
        echo "item $n #$iid: asked drupalbot for $(paste -sd, "$DIR/$n.missing")" >&2
    else
        echo "item $n #$iid: the label note failed and will not be retried; missing $(paste -sd, "$DIR/$n.missing")" >&2
        FAILED=1
    fi
done

[ "$FAILED" -eq 0 ] || exit 1
