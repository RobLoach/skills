#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Append one line about a finished run to the local run log.
#
# Usage: bash scripts/log-run.sh <skill> <done|parked|stopped|nothing> [<link>] < note
#
# A run's report exists only in the conversation it ran in. This keeps one line of it -
# when, which skill, how it ended, the item, and what the user does next - in
# <projects dir>/.loachbot/runs.tsv, where `loachbot-status` and a later session can
# read it: an overnight run of ten leaves ten lines. The note is read from stdin, so
# text the agent composed never passes through the shell; tabs and newlines in it are
# flattened to spaces.
#
# The log is a convenience, never a reason to fail a run: a line that cannot be written
# is reported on stderr and the exit is still 0.

set -uo pipefail

case "${2:-}" in
    done | parked | stopped | nothing) ;;
    *)
        echo "usage: bash scripts/log-run.sh <skill> <done|parked|stopped|nothing> [<link>] < note" >&2
        exit 64
        ;;
esac

DIR=${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/.loachbot
NOTE=
[ -t 0 ] || NOTE=$(tr '\t\n' '  ' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//')

if mkdir -p "$DIR" 2>/dev/null &&
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "${3:-}" "$NOTE" >>"$DIR/runs.tsv"; then
    echo "logged to $DIR/runs.tsv"
else
    echo "could not write $DIR/runs.tsv; the run itself is unaffected" >&2
fi
