#!/usr/bin/env bash
#
# Print the most recent LoachBot runs on this machine, newest first.
#
# Usage: bash scripts/recent-runs.sh [<count>]
#
# Reads <projects dir>/.loachbot/runs.tsv, which each run appends to with log-run.sh:
# time (UTC), skill, how it ended, the item's link, and what the user does next,
# tab-separated. Local only, and only as complete as the runs that reached their
# report: an interrupted run logged nothing. <count> defaults to 20.
#
# Exit codes:
#   0  Runs printed, one per line, in the log's five columns.
#   6  No runs logged on this machine.

set -euo pipefail

COUNT=${1:-20}
case $COUNT in
    '' | *[!0-9]* | 0)
        echo "usage: bash scripts/recent-runs.sh [<count>]" >&2
        exit 64
        ;;
esac

LOG=${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/.loachbot/runs.tsv
if [ ! -s "$LOG" ]; then
    echo "no runs logged in $LOG" >&2
    exit 6
fi
# Reversed with awk: `tac` is absent on macOS.
tail -n "$COUNT" "$LOG" | awk '{line[NR] = $0} END {for (i = NR; i > 0; i--) print line[i]}'
