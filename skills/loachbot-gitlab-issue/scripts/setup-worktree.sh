#!/usr/bin/env bash
#
# SHARED: each skill installs alone, so every copy must stay identical.
#
# Prepare a dedicated git worktree for one drupal.org merge request or issue, on its
# fork's branch and rebased onto the target branch, and print the worktree path.
#
# Usage: bash scripts/setup-worktree.sh <project> mr|issue <iid>
#
# API calls go to git.drupalcode.org and git to git.drupal.org - two names for one
# service, not interchangeable - so both clone URLs come from the API's ssh_url_to_repo.
#
# issue: /do:fork makes <iid>-issue-branch, but contributors often push <iid>-<slug>, so
# the most recently committed fork branch with that prefix wins. git decides that, not
# the API: GitLab reports commit dates in the committer's offset, and comparing those as
# strings prefers whoever is furthest west. With none, start from the default branch.
# Somebody else's commits on it are never rewritten: a branch carrying any commit whose
# author email is not `git config user.email` is built on as it stands, not rebased, and
# one that would conflict with the target branch is handed back for parking instead.
#
# The fork remote is fork-<mode>-<iid> rather than `fork`: remotes live in the base
# clone's config, shared by every worktree, so one name would be re-pointed by another
# run and a push would land on the wrong fork.
#
# The worktree is recreated every run; the pushed fork branch is the source of truth.
# An earlier run's worktree is removed through teardown-worktree.sh, the same check a
# run ends on, so one whose commits are on no remote is reported, never deleted: an
# interrupted run's unpushed fix exists nowhere else.
# Only the path goes to stdout. remote=, fork_branch=, target_branch=, resumed= and
# remote_sha= go to stderr as soon as they are known, so exits 3 and 5 carry them too: in
# issue mode the fork branch is a guess otherwise. rebased= (false: left unrebased
# because of others' commits) follows on 0 only.
#
# remote_sha= is the fork branch as fetched here, empty when it does not exist yet. The
# caller leases its force-push against that literal SHA, not the remote-tracking ref,
# which any later fetch moves onto somebody else's push and so would let it be
# overwritten. Issue forks are shared, so that somebody is likely.
#
# Exit codes:
#   0  Ready. stdout is the worktree path.
#   3  The rebase onto the target branch conflicted. It has been aborted and the
#      worktree left in place; park rather than working here.
#   4  The branch is checked out by another, still-live worktree, or an earlier run's
#      worktree or branch holds commits on no remote. Stderr names it. It may be the
#      only copy of somebody's work, so this never removes it.
#   5  issue only: the branch carries other contributors' commits, named on stderr, and
#      conflicts with the target branch. Rebasing would rewrite their work, so nothing
#      was rebased; park.
#   7  The merge request's branch lives in the target project itself, not a fork, so
#      its fork remote would be the canonical repository and a force-push would rewrite
#      it. Not this skill's to touch: nothing was fetched or changed.
#   Any other non-zero: the project, merge request or fork could not be read, or the
#   command named in stderr failed; report it.

set -euo pipefail

if [ "$#" -ne 3 ] || { [ "$2" != mr ] && [ "$2" != issue ]; }; then
    echo "usage: bash scripts/setup-worktree.sh <project> mr|issue <iid>" >&2
    exit 64
fi
# The iid becomes a branch and a path, so anything but a number is refused outright.
if ! [[ $3 =~ ^[0-9]+$ ]]; then
    echo "<iid> must be a number: $3" >&2
    exit 64
fi

# Keep stdout for the path alone, so `WT=$(...)` needs no filtering.
exec 3>&1 1>&2

# git's own exit codes include 3 and 4 (`git remote add` exits 3 on an existing remote),
# which the caller would read as a conflict or a live worktree; any unplanned failure is 1.
trap 'echo "failed: $BASH_COMMAND"; exit 1' ERR

HOST=${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}
NAMESPACE=${LOACHBOT_GITLAB_NAMESPACE:-project}
PROJECT=$1
MODE=$2
IID=$3

BRANCH=$MODE-$IID
FORK_REMOTE=fork-$BRANCH
BASE=${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/drupalcode/$PROJECT
HERE=$(cd "$(dirname "$0")" && pwd)
WT=$BASE.worktrees/$BRANCH

api() { glab api --hostname "$HOST" "$@" 2>/dev/null; }
die() {
    echo "$*"
    exit 1
}

UPSTREAM=$(api "projects/$NAMESPACE%2F$PROJECT") || die "cannot read $NAMESPACE/$PROJECT on $HOST"
UPSTREAM_URL=$(printf '%s' "$UPSTREAM" | jq -r '.ssh_url_to_repo // empty')
[ -n "$UPSTREAM_URL" ] || die "$NAMESPACE/$PROJECT has no clone URL"

if [ "$MODE" = mr ]; then
    MR=$(api "projects/$NAMESPACE%2F$PROJECT/merge_requests/$IID") ||
        die "cannot read merge request !$IID in $NAMESPACE/$PROJECT on $HOST"
    FORK_BRANCH=$(printf '%s' "$MR" | jq -r '.source_branch // empty')
    TARGET_BRANCH=$(printf '%s' "$MR" | jq -r '.target_branch // empty')
    FORK="projects/$(printf '%s' "$MR" | jq -r '.source_project_id // empty')"
else
    TARGET_BRANCH=$(printf '%s' "$UPSTREAM" | jq -r '.default_branch // empty')
    # Issue forks live under issue/ whatever namespace the parent sits in.
    FORK="projects/issue%2F$PROJECT-$IID"
fi
[ -n "$TARGET_BRANCH" ] || die "no target branch for $MODE $IID in $NAMESPACE/$PROJECT"

FORK_URL=$(api "$FORK" | jq -r '.ssh_url_to_repo // empty') || FORK_URL=
[ -n "$FORK_URL" ] || die "cannot read the fork ($FORK) for $MODE $IID; for an issue, run ensure-fork.sh"
if [ "$FORK_URL" = "$UPSTREAM_URL" ]; then
    echo "$MODE $IID's branch lives in $NAMESPACE/$PROJECT itself, not a fork; refusing to touch it"
    exit 7
fi

if [ ! -d "$BASE/.git" ]; then
    mkdir -p "$(dirname "$BASE")"
    git clone --origin upstream "$UPSTREAM_URL" "$BASE"
fi

cd "$BASE"

# Before the fork remote is touched: the teardown judges by the remote-tracking refs the
# earlier run left, and removes that run's remote along with its worktree.
if [ -d "$WT" ]; then
    if git -C "$WT" rev-parse --git-dir >/dev/null 2>&1; then
        TEARDOWN=0
        bash "$HERE/teardown-worktree.sh" "$WT" || TEARDOWN=$?
        case $TEARDOWN in
            0) ;;
            7) exit 4 ;;
            *) die "cannot remove the earlier worktree $WT" ;;
        esac
    else
        # A directory git no longer knows as a worktree holds no commits of its own.
        rm -rf "$WT"
    fi
fi
git worktree prune
if git show-ref --verify -q "refs/heads/$BRANCH" &&
    ! git worktree list --porcelain | grep -qxF "branch refs/heads/$BRANCH"; then
    AHEAD=$(git rev-list --count "refs/heads/$BRANCH" --not --remotes)
    if [ "$AHEAD" -ne 0 ]; then
        echo "branch $BRANCH has $AHEAD commit(s) on no remote, and no worktree"
        exit 4
    fi
fi

# A clone made by hand may only have `origin`; add `upstream` beside it, not over it.
# Asked first rather than inferred from a failed set-url, which also fails on a locked
# config and would then misreport it as "remote already exists".
remote() {
    if git remote get-url "$1" >/dev/null 2>&1; then
        git remote set-url "$1" "$2"
    else
        git remote add "$1" "$2"
    fi || die "cannot point remote $1 at $2"
}
remote upstream "$UPSTREAM_URL"
remote "$FORK_REMOTE" "$FORK_URL"

# A shallow clone has no merge base, so the rebase below would replay the target
# branch's entire history (one did: 1,355 commits) instead of the branch's own.
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    git fetch --unshallow --prune upstream
else
    git fetch --prune upstream
fi
git fetch --prune "$FORK_REMOTE"
# Missing, the rebase below would fail and read as a conflict.
git rev-parse --verify --quiet "refs/remotes/upstream/$TARGET_BRANCH" >/dev/null ||
    die "upstream has no branch $TARGET_BRANCH"

# Removing a still-live worktree could discard another run's work: the caller decides.
EXISTING=$(git worktree list --porcelain |
    awk -v b="refs/heads/$BRANCH" '/^worktree /{p=$2} /^branch /{if ($2==b) print p}')
if [ -n "$EXISTING" ] && [ "$EXISTING" != "$WT" ] && [ -d "$EXISTING" ]; then
    echo "branch $BRANCH is checked out at $EXISTING"
    exit 4
fi

RESUMED=true
if [ "$MODE" = issue ]; then
    FORK_BRANCH=$(git for-each-ref --sort=-committerdate --count=1 \
        --format='%(refname:lstrip=3)' "refs/remotes/$FORK_REMOTE/$IID-*")
    if [ -z "$FORK_BRANCH" ]; then
        FORK_BRANCH="$IID-issue-branch"
        RESUMED=false
    fi
fi
[ -n "$FORK_BRANCH" ] || die "merge request !$IID has no source branch"
echo "remote=$FORK_REMOTE"
echo "fork_branch=$FORK_BRANCH"
echo "target_branch=$TARGET_BRANCH"
echo "resumed=$RESUMED"
REMOTE_SHA=
if [ "$RESUMED" = true ]; then
    REMOTE_SHA=$(git rev-parse --verify --quiet "refs/remotes/$FORK_REMOTE/$FORK_BRANCH") ||
        die "$FORK_REMOTE has no branch $FORK_BRANCH"
fi
echo "remote_sha=$REMOTE_SHA"

# issue mode takes whatever branch is newest, often somebody else's, unasked; mr mode is
# a merge request the user chose to rebase. Author email is all git knows of "you", so a
# commit of yours made under another address counts as theirs: it errs toward not
# rewriting. merge-tree answers "would it conflict" without touching any checkout.
REBASE=true
if [ "$MODE" = issue ] && [ "$RESUMED" = true ]; then
    AUTHORS=$(git log --format='%ae' "upstream/$TARGET_BRANCH..$FORK_REMOTE/$FORK_BRANCH")
    ME=$(git config user.email) || ME=
    OTHERS=$(printf '%s\n' "$AUTHORS" | awk -v me="$ME" 'NF && tolower($0) != tolower(me)' | sort -u)
    if [ -n "$OTHERS" ]; then
        REBASE=false
        echo "not rebasing $FORK_BRANCH: it carries commits by $(printf '%s' "$OTHERS" | tr '\n' ' ')"
        MERGE=0
        git merge-tree --write-tree "upstream/$TARGET_BRANCH" "$FORK_REMOTE/$FORK_BRANCH" \
            >/dev/null || MERGE=$?
        case $MERGE in
            0) ;;
            1)
                echo "$FORK_BRANCH conflicts with upstream/$TARGET_BRANCH; it is not ours to rebase"
                exit 5
                ;;
            *) die "git merge-tree failed (exit $MERGE); checking for conflicts needs git 2.38 or later" ;;
        esac
    fi
fi

# May legitimately not exist on a first run.
git branch -D "$BRANCH" >/dev/null 2>&1 || true

# Only a resumed branch has anything to rebase, so only it can conflict. A rebase that
# fails without stopping mid-way (a dirty tree, a bad ref) is not a conflict.
if [ "$RESUMED" = true ]; then
    git worktree add -b "$BRANCH" "$WT" "$FORK_REMOTE/$FORK_BRANCH"
    cd "$WT"
    if [ "$REBASE" = true ] && ! git rebase "upstream/$TARGET_BRANCH"; then
        if [ -d "$(git rev-parse --git-path rebase-merge)" ] ||
            [ -d "$(git rev-parse --git-path rebase-apply)" ] ||
            git rev-parse --verify --quiet REBASE_HEAD >/dev/null; then
            git rebase --abort 2>/dev/null || true
            echo "rebase onto upstream/$TARGET_BRANCH conflicted; aborted"
            exit 3
        fi
        die "rebase onto upstream/$TARGET_BRANCH failed before reaching a conflict"
    fi
else
    git worktree add -b "$BRANCH" "$WT" "upstream/$TARGET_BRANCH"
    cd "$WT"
fi

git submodule sync --recursive
git submodule update --init --recursive

echo "rebased=$REBASE"
echo "$WT" >&3
