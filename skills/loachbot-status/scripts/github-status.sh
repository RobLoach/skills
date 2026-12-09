#!/usr/bin/env bash
#
# List what the GitHub skills have left open, sorted by whose move it is.
#
# Usage: bash scripts/github-status.sh [<owner>/<repo>]
#
# Two searches and nothing else: open issues you created and are assigned, and open Pull
# Requests you authored and are assigned - the same sets the fixers pick from - account-
# wide or in <owner>/<repo>. Read-only.
#
# Prints one line per item, `<kind>\t<owner>/<repo>#<number>\t<url>\t<title>`, where
# <kind> is:
#   answer   parked with " (Needs Info)": a question is waiting on you. One you have
#            already answered still shows here until the next fixer run un-parks it.
#   review   a Pull Request marked ready: yours to review, send back to Draft, or merge.
#   draft    a draft Pull Request: the PR Fixer takes it once it has feedback from you.
#   queued   an assigned issue the Issue Fixer has not taken yet.
#
# Exit codes:
#   0  Items printed.
#   5  A search could not be read; gh's message is on stderr. Nothing is printed, since
#      half a status reads as "nothing else is waiting".
#   6  Nothing open: no issue or Pull Request of yours is in the fixers' queues.

set -euo pipefail

if [ "$#" -gt 1 ]; then
    echo "usage: bash scripts/github-status.sh [<owner>/<repo>]" >&2
    exit 64
fi

ARGS=(--author=@me --assignee=@me --state=open --sort=updated --limit=100)
[ "$#" -eq 0 ] || ARGS+=(--repo "$1")

if ! ISSUES=$(gh search issues "${ARGS[@]}" --json number,title,url,repository); then
    echo "cannot search issues" >&2
    exit 5
fi
if ! PRS=$(gh search prs "${ARGS[@]}" --json number,title,url,repository,isDraft); then
    echo "cannot search pull requests" >&2
    exit 5
fi

LINES=$(jq -rn --argjson issues "$ISSUES" --argjson prs "$PRS" '
    def parked: .title | endswith(" (Needs Info)");
    def line(kind): [kind, "\(.repository.nameWithOwner)#\(.number)", .url, .title] | @tsv;
    ($issues + $prs | map(select(parked) | line("answer")))
    + ($prs | map(select((parked | not) and (.isDraft | not)) | line("review")))
    + ($prs | map(select((parked | not) and .isDraft) | line("draft")))
    + ($issues | map(select(parked | not) | line("queued")))
    | .[]')

if [ -z "$LINES" ]; then
    echo "nothing open on GitHub" >&2
    exit 6
fi
printf '%s\n' "$LINES"
