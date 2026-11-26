#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Decide whether a " (Needs Info)"-parked issue or Pull Request has been answered.
#
# Usage: bash scripts/check-parked.sh <owner> <repo> <number> [pr]
#
# A parking run comments first and renames second, so a reply is anything after the
# newest parking rename. `pr` also counts inline review comments and review summaries.
# Only your own replies count: on a public repository anyone can comment, and a reply
# here becomes the fix's instructions. The bot posts as you, so its own comments carry
# <!-- loachbot:parked --> or <!-- loachbot:reply --> markers, which drop them here.
#
# Exit codes:
#   0  Answered. Your replies are printed, one JSON object per line.
#   6  Parked, but you have not answered yet. Skip the item.
#   5  Nothing to measure replies against: either the item or the logged-in user could
#      not be read, or no parking rename exists because the suffix was added by hand.
#      Which one is named on stderr. Skip the item and mention it to the user.

set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo "usage: bash scripts/check-parked.sh <owner> <repo> <number> [pr]" >&2
    exit 64
fi

OWNER=$1
REPO=$2
NUMBER=$3
KIND=${4:-issue}

# gh's own message (a 404, an expired token) is the useful part of a failed read, so it
# is kept and printed rather than discarded.
ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT

if ! AUTHOR=$(gh api user --jq '.login' 2>"$ERR") || [ -z "$AUTHOR" ]; then
    cat "$ERR" >&2
    echo "cannot read the logged-in user" >&2
    exit 5
fi
export AUTHOR

MINE='def mine: .user.login == env.AUTHOR and ((.body // "") | test("<!-- loachbot:(parked|reply) -->") | not);'

# <description> <endpoint> <jq filter>: prints the filtered result, or exits 5.
read_api() {
    if ! gh api --paginate "$2" --jq "$MINE $3" 2>"$ERR"; then
        cat "$ERR" >&2
        echo "cannot read the $1 of $OWNER/$REPO#$NUMBER" >&2
        exit 5
    fi
}

RENAMES=$(read_api events "repos/$OWNER/$REPO/issues/$NUMBER/events" \
    '.[] | select(.event == "renamed" and (.rename.to | endswith("(Needs Info)"))) | .created_at')

# Guard on the timestamp: every string sorts after an empty one, so an unparked
# item would return its entire comment history below and read as a pile of replies.
PARKED=$(printf '%s' "$RENAMES" | tail -1)
if [ -z "$PARKED" ]; then
    echo "no parking rename found" >&2
    exit 5
fi
export PARKED

REPLIES=$(read_api comments "repos/$OWNER/$REPO/issues/$NUMBER/comments" \
    '.[] | select(.created_at > env.PARKED and mine) | {author: .user.login, created_at, body}')

INLINE=
REVIEWS=
if [ "$KIND" = "pr" ]; then
    INLINE=$(read_api "review comments" "repos/$OWNER/$REPO/pulls/$NUMBER/comments" \
        '.[] | select(.created_at > env.PARKED and mine) | {author: .user.login, created_at, path, body}')
    # A review summary is where an answer often goes, and it is neither kind of comment.
    # An empty body is a bare approval or the shell around inline comments counted above.
    REVIEWS=$(read_api reviews "repos/$OWNER/$REPO/pulls/$NUMBER/reviews" \
        '.[] | select(.submitted_at != null and .submitted_at > env.PARKED and (.body // "") != "" and mine)
             | {author: .user.login, created_at: .submitted_at, body}')
fi

if [ -z "$REPLIES$INLINE$REVIEWS" ]; then
    echo "parked and still unanswered" >&2
    exit 6
fi

printf '%s\n' "$REPLIES" "$INLINE" "$REVIEWS" | sed '/^$/d'
