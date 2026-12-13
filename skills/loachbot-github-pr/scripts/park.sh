#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Park an issue or Pull Request on a question, or lift the park once it is answered.
#
# Usage: bash scripts/park.sh <owner> <repo> <number> <question-file>
#        bash scripts/park.sh <owner> <repo> <number> --lift
#
# Parking posts the question, then appends " (Needs Info)" to the title. In that order:
# check-parked.sh treats anything after the rename as the reply, so renaming first would
# let the question un-park its own item in a loop. The question is posted as you, so it
# ends with a <!-- loachbot:parked --> marker, which GitHub hides and which is how a
# later run tells its own question from your instructions; the marker is added here.
#
# The title is read before anything is posted, and never retyped by the caller: one
# with backticks in it would run as a command. Issues and Pull Requests share these
# endpoints. --lift strips the suffix and posts nothing.
#
# Exit codes:
#   0  Parked: `question=<url>` and `title=<new title>` are printed. Or lifted: `title=`.
#   5  The title could not be read (gh's message is on stderr). Nothing was posted.
#   Any other non-zero: a write failed. Stderr says whether the question was posted;
#      when it was, running this again would post it twice.

set -euo pipefail

if [ "$#" -ne 4 ] || [ -z "$4" ]; then
    echo "usage: bash scripts/park.sh <owner> <repo> <number> <question-file>|--lift" >&2
    exit 64
fi

OWNER=$1
REPO=$2
NUMBER=$3
ITEM="repos/$OWNER/$REPO/issues/$NUMBER"
SUFFIX=' (Needs Info)'

if [ "$4" != --lift ] && [ ! -s "$4" ]; then
    echo "no question in $4" >&2
    exit 64
fi

if ! TITLE=$(gh api "$ITEM" --jq '.title') || [ -z "$TITLE" ]; then
    echo "cannot read the title of $OWNER/$REPO#$NUMBER; nothing posted" >&2
    exit 5
fi
BARE=${TITLE%"$SUFFIX"}

if [ "$4" = --lift ]; then
    if [ "$BARE" != "$TITLE" ]; then
        gh api -X PATCH "$ITEM" -f title="$BARE" >/dev/null
    fi
    echo "title=$BARE"
    exit 0
fi

BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT
cat "$4" >"$BODY"
grep -qF '<!-- loachbot:parked -->' "$BODY" || printf '\n\n<!-- loachbot:parked -->\n' >>"$BODY"

if ! URL=$(gh api -X POST "$ITEM/comments" -F "body=@$BODY" --jq '.html_url'); then
    echo "the question was not posted, and the title is unchanged" >&2
    exit 1
fi
if ! gh api -X PATCH "$ITEM" -f title="$BARE$SUFFIX" >/dev/null; then
    echo "the question was posted ($URL) but the title was not renamed: do not post it again" >&2
    exit 1
fi
echo "question=$URL"
echo "title=$BARE$SUFFIX"
