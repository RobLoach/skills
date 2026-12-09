#!/usr/bin/env bash
#
# List what LoachBot runs left behind on this machine, and remove what is provably safe.
#
# Usage: bash scripts/cleanup.sh [--apply]
#
# Every run makes a worktree, a branch, often a remote, sometimes a DDEV project or a
# database container, and a run that stops early leaves them. This looks only at base
# clones under LOACHBOT_PROJECTS_DIR (default ~/Projects) that have a `<base>.worktrees`
# directory beside them, which is the mark a LoachBot run leaves. Local only: no fetch,
# no push, no API call.
#
# "Safe" is decided without asking the remote whether the work was merged, because it
# does not need to be: a worktree with nothing uncommitted and no commit missing from
# every remote-tracking ref holds nothing that a later run cannot check out again. So:
#
#   worktree   kept when it has uncommitted changes, a commit on no remote, a rebase in
#              progress, or was touched in the last LOACHBOT_CLEANUP_MIN_AGE minutes
#              (default 60) - a run may be working in it. Its branch and its
#              `fork-<name>` remote go with it.
#   branch     a leftover fix/issue-<n>, issue-<n>, mr-<n>, plan-<id> or port-<…> with no
#              worktree. Kept when it has a commit on no remote. Any other branch name
#              is never touched: it is not provably a run's.
#   remote     a fork-issue-<n> or fork-mr-<n> with no worktree and no kept branch.
#   ddev       a DDEV project whose directory is a worktree here that is gone or going.
#   container  a `loachbot-db-<worktree>` container with no kept worktree of that name.
#
# The remote check is why a branch pushed by URL (a fork Pull Request) is kept: no
# remote-tracking ref records the push. Kept is the safe mistake.
#
# Prints one line per item: `<remove|keep>\t<kind>\t<name>\t<base clone>\t<why>`. With
# --apply the same judgement is made again and each `remove` line becomes `removed` or
# `failed`.
#
# Exit codes:
#   0  Items printed; with --apply, everything marked remove was removed.
#   1  --apply could not remove something; its `failed` line says what.
#   6  Nothing left behind: no LoachBot worktree, branch, remote, project or container.

set -uo pipefail

APPLY=false
case "${1:-}" in
    '') ;;
    --apply) APPLY=true ;;
    *)
        echo "usage: bash scripts/cleanup.sh [--apply]" >&2
        exit 64
        ;;
esac
[ "$#" -le 1 ] || { echo "usage: bash scripts/cleanup.sh [--apply]" >&2; exit 64; }

ROOT=${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}
MIN_AGE=${LOACHBOT_CLEANUP_MIN_AGE:-60}
case $MIN_AGE in
    '' | *[!0-9]*)
        echo "LOACHBOT_CLEANUP_MIN_AGE must be a whole number of minutes" >&2
        exit 64
        ;;
esac

PRINTED=0
FAILED=0
# Worktree paths and basenames that stay, for the ddev and container checks.
KEPT_PATHS=$'\n'
KEPT_NAMES=$'\n'

line() {
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5"
    PRINTED=$((PRINTED + 1))
}

# act <kind> <name> <base> <why> <command...>: list it, or with --apply do it.
act() {
    local kind=$1 name=$2 base=$3 why=$4
    shift 4
    if [ "$APPLY" != true ]; then
        line remove "$kind" "$name" "$base" "$why"
    elif "$@" >/dev/null 2>&1; then
        line removed "$kind" "$name" "$base" "$why"
    else
        line failed "$kind" "$name" "$base" "could not run: $*"
        FAILED=$((FAILED + 1))
    fi
}

is_run_branch() {
    case $1 in
        fix/issue-[0-9]* | issue-[0-9]* | mr-[0-9]* | plan-* | port-[0-9]*) return 0 ;;
    esac
    return 1
}

# Why a worktree must stay, or nothing when it may go.
worktree_reason() {
    local wt=$1 gitdir unpushed
    if [ -n "$(git -C "$wt" status --porcelain 2>/dev/null | head -n 1)" ]; then
        echo "uncommitted changes"
        return
    fi
    gitdir=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || {
        echo "git cannot read it"
        return
    }
    if [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]; then
        echo "a rebase is in progress"
        return
    fi
    unpushed=$(git -C "$wt" rev-list --count HEAD --not --remotes 2>/dev/null) || unpushed=unknown
    if [ "$unpushed" != 0 ]; then
        echo "$unpushed commit(s) on no remote"
        return
    fi
    if [ "$MIN_AGE" -gt 0 ] && [ -n "$(find "$gitdir" -maxdepth 1 -mmin "-$MIN_AGE" 2>/dev/null | head -n 1)" ]; then
        echo "touched in the last $MIN_AGE minutes; a run may be using it"
    fi
}

clean_base() {
    local base=$1 trees=$1.worktrees
    local path='' branch='' prunable=false reason name
    local checked_out=$'\n' kept_branches=$'\n'
    local -a paths=() branches=() gone=()

    # One block per worktree, ended by a blank line.
    while IFS= read -r row || [ -n "$row" ]; do
        case $row in
            "worktree "*) path=${row#worktree } ;;
            "branch refs/heads/"*) branch=${row#branch refs/heads/} ;;
            prunable*) prunable=true ;;
            '')
                if [ -n "$path" ]; then
                    [ -z "$branch" ] || checked_out+="$branch"$'\n'
                    case $path in
                        "$trees"/*)
                            paths+=("$path")
                            branches+=("$branch")
                            gone+=("$prunable")
                            ;;
                    esac
                fi
                path='' branch='' prunable=false
                ;;
        esac
    done < <(git -C "$base" worktree list --porcelain 2>/dev/null; echo)

    local i
    for i in "${!paths[@]}"; do
        path=${paths[$i]} branch=${branches[$i]} name=$(basename "${paths[$i]}")
        if [ "${gone[$i]}" = true ] || [ ! -d "$path" ]; then
            act worktree "$path" "$base" "its directory is already gone" git -C "$base" worktree prune
            continue
        fi
        reason=$(worktree_reason "$path")
        if [ -n "$reason" ]; then
            line keep worktree "$path" "$base" "$reason"
            KEPT_PATHS+="$path"$'\n'
            KEPT_NAMES+="$name"$'\n'
            [ -z "$branch" ] || kept_branches+="$branch"$'\n'
            continue
        fi
        act worktree "$path" "$base" "clean, and every commit is on a remote" \
            git -C "$base" worktree remove --force "$path"
        # The branch and remote are the worktree's, and were judged with it.
        if [ "$APPLY" = true ] && [ ! -d "$path" ]; then
            [ -z "$branch" ] || git -C "$base" branch -D "$branch" >/dev/null 2>&1 || true
            git -C "$base" remote remove "fork-$name" >/dev/null 2>&1 || true
            checked_out=${checked_out//$'\n'"$branch"$'\n'/$'\n'}
        fi
    done

    # Without --apply the branches of removable worktrees still read as checked out,
    # which is right: their worktree's line already speaks for them.
    while IFS= read -r branch; do
        [ -n "$branch" ] || continue
        is_run_branch "$branch" || continue
        case $checked_out in *$'\n'"$branch"$'\n'*) continue ;; esac
        reason=$(git -C "$base" rev-list --count "refs/heads/$branch" --not --remotes 2>/dev/null) || reason=unknown
        if [ "$reason" != 0 ]; then
            line keep branch "$branch" "$base" "$reason commit(s) on no remote"
            kept_branches+="$branch"$'\n'
        else
            act branch "$branch" "$base" "no worktree, and every commit is on a remote" \
                git -C "$base" branch -D "$branch"
        fi
    done < <(git -C "$base" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null)

    local remote
    while IFS= read -r remote; do
        case $remote in
            fork-issue-[0-9]* | fork-mr-[0-9]*) ;;
            *) continue ;;
        esac
        name=${remote#fork-}
        [ ! -d "$trees/$name" ] || continue
        case $kept_branches in
            *$'\n'"$name"$'\n'*)
                line keep remote "$remote" "$base" "the kept branch $name was pushed to it"
                continue
                ;;
        esac
        act remote "$remote" "$base" "no worktree or branch uses it" git -C "$base" remote remove "$remote"
    done < <(git -C "$base" remote 2>/dev/null)
}

if [ -d "$ROOT" ]; then
    while IFS= read -r TREES; do
        BASE=${TREES%.worktrees}
        [ -d "$BASE/.git" ] || continue
        clean_base "$BASE"
    done < <(find "$ROOT" -mindepth 2 -maxdepth 2 -type d -name '*.worktrees' 2>/dev/null | sort)
fi

# With its directory already gone, `ddev delete` may refuse; unlisting is what is left.
ddev_remove() { ddev delete -Oy "$1" || ddev stop --unlist "$1"; }

# DDEV keeps a project registered, containers and all, after its directory is deleted.
if command -v ddev >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    while IFS=$'\t' read -r NAME APPROOT; do
        [ -n "$NAME" ] || continue
        case $APPROOT in "$ROOT"/*.worktrees/*) ;; *) continue ;; esac
        case $KEPT_PATHS in
            *$'\n'"$APPROOT"$'\n'*)
                line keep ddev "$NAME" "$APPROOT" "its worktree is kept"
                continue
                ;;
        esac
        # -O skips the snapshot: the site was a throwaway.
        act ddev "$NAME" "$APPROOT" "its worktree is gone or going" ddev_remove "$NAME"
    done < <(ddev list -j 2>/dev/null | jq -r '.raw[]? | [.name, .approot] | @tsv' 2>/dev/null)
fi

if command -v docker >/dev/null 2>&1; then
    while IFS= read -r NAME; do
        case $NAME in loachbot-db-?*) ;; *) continue ;; esac
        case $KEPT_NAMES in
            *$'\n'"${NAME#loachbot-db-}"$'\n'*)
                line keep container "$NAME" - "its worktree is kept"
                continue
                ;;
        esac
        act container "$NAME" - "no kept worktree is named ${NAME#loachbot-db-}" docker rm -f "$NAME"
    done < <(docker ps -a --filter 'name=loachbot-db-' --format '{{.Names}}' 2>/dev/null)
fi

if [ "$PRINTED" -eq 0 ]; then
    echo "nothing left behind under $ROOT" >&2
    exit 6
fi
[ "$FAILED" -eq 0 ] || exit 1
