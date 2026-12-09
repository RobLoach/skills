#!/usr/bin/env bash
#
# List the open GitHub issues other people filed that nobody has triaged yet.
#
# Usage: bash scripts/github-untriaged.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]
#
# "Untriaged" is: open, not written by you, assigned to nobody, and never commented on
# by you. Every outcome of a triage ends one of those - a comment, an assignment or a
# close - so an issue leaves this list by being triaged and needs no marker of its own.
# The exception is one deliberately left alone, which is what the trailing
# `<owner>/<repo>#<number>` arguments are for: items this session already looked at.
#
# With no <owner>/<repo> the search covers repositories you own, archived ones left
# out. An organisation's repository has to be named: "repositories I can triage" is not
# something the search can express.
#
# Prints one line per issue, newest first:
#   <owner>/<repo>#<number>\t<author>\t<created date>\t<comments>\t<url>\t<title>
# At most 30; when there are more, stderr says how many.
#
# Exit codes:
#   0  Issues printed.
#   5  The logged-in user or the search could not be read; gh's message is on stderr.
#   6  Nothing to triage.

set -euo pipefail

usage() {
    echo "usage: bash scripts/github-untriaged.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]" >&2
    exit 64
}

REPO=
SKIP='[]'
for ARG in "$@"; do
    case $ARG in
        */*'#'*) SKIP=$(jq -c --arg ref "$ARG" '. + [$ref | ascii_downcase]' <<<"$SKIP") ;;
        */*) [ -z "$REPO" ] || usage; REPO=$ARG ;;
        *) usage ;;
    esac
done

if ! ME=$(gh api user --jq '.login') || [ -z "$ME" ]; then
    echo "cannot read the logged-in user" >&2
    exit 5
fi

QUERY="is:issue is:open no:assignee archived:false -author:$ME -commenter:$ME"
if [ -n "$REPO" ]; then
    QUERY+=" repo:$REPO"
else
    QUERY+=" user:$ME"
fi

if ! FOUND=$(gh api -X GET search/issues -f q="$QUERY" -f sort=created -f order=desc -f per_page=30); then
    echo "cannot search issues" >&2
    exit 5
fi

# The search index lags, so the filters are applied again to what came back.
LINES=$(jq -r --arg me "$ME" --argjson skip "$SKIP" '
    .items[]
    | select(.pull_request | not)
    | select(.user.login != $me and (.assignees | length) == 0)
    | (.repository_url | sub("^.*/repos/"; "")) as $repo
    | "\($repo)#\(.number)" as $ref
    | select(($ref | ascii_downcase) as $r | $skip | index($r) | not)
    | [$ref, .user.login, (.created_at | .[0:10]), .comments, .html_url, .title] | @tsv' <<<"$FOUND")

TOTAL=$(jq -r '.total_count // 0' <<<"$FOUND")
[ "$TOTAL" -le 30 ] || echo "showing the newest 30 of $TOTAL" >&2

if [ -z "$LINES" ]; then
    echo "nothing to triage" >&2
    exit 6
fi
printf '%s\n' "$LINES"
