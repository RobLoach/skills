#!/usr/bin/env bash
#
# Run the skills' scripts against canned API responses, and check the contract each one
# offers the agent: its exit code, what it prints, and what it must never post.
#
# Usage: bash tests/run.sh
#
# tests/bin/ holds a fake `gh` and a fake `glab` that serve fixtures from a per-test
# directory instead of calling out, so nothing here touches the network or an account.
# Needs bash and jq.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$ROOT/tests/bin:$PATH"
chmod +x "$ROOT/tests/bin/gh" "$ROOT/tests/bin/glab" "$ROOT/tests/bin/docker"

TESTS=0
FAILED=0
NAME=
BROKEN=0
OUT=
ERR=
RC=0

key() { printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g'; }

# Start a test: a fresh fixture directory, and the previous test's verdict.
t() {
    verdict
    NAME=$1
    BROKEN=0
    TESTS=$((TESTS + 1))
    FAKE=$(mktemp -d)
    export FAKE
    mkdir -p "$FAKE/gh" "$FAKE/glab"
    : >"$FAKE/calls"
}

verdict() {
    [ -n "$NAME" ] || return 0
    if [ "$BROKEN" -eq 0 ]; then
        echo "ok - $NAME"
    else
        FAILED=$((FAILED + 1))
    fi
    rm -rf "$FAKE"
}

# Fixtures are read from stdin: `gh_is <name or endpoint> <<'JSON'`.
gh_is() { cat >"$FAKE/gh/$(key "$1").json"; }
glab_is() { cat >"$FAKE/glab/$(key "$1").json"; }

# run <skill>/scripts/<name>.sh [args...]
run() {
    OUT=$(bash "$ROOT/skills/$1" "${@:2}" 2>"$FAKE/stderr")
    RC=$?
    ERR=$(cat "$FAKE/stderr")
}

broken() {
    BROKEN=$((BROKEN + 1))
    echo "not ok - $NAME: $1"
    {
        echo "exit: $RC"
        printf '%s\n' "$OUT" | sed 's/^/stdout: /'
        printf '%s\n' "$ERR" | sed 's/^/stderr: /'
    } | sed 's/^/    /'
}

rc() { [ "$RC" -eq "$1" ] || broken "expected exit $1"; }
out_has() { case $OUT in *"$1"*) ;; *) broken "stdout lacks: $1" ;; esac; }
out_lacks() { case $OUT in *"$1"*) broken "stdout has: $1" ;; esac; }
err_has() { case $ERR in *"$1"*) ;; *) broken "stderr lacks: $1" ;; esac; }
called() { grep -qF -- "$1" "$FAKE/calls" || broken "never called: $1"; }
never_called() { ! grep -qF -- "$1" "$FAKE/calls" || broken "must not call: $1"; }
# first_line <n> <expected substring>
line_has() {
    case $(printf '%s\n' "$OUT" | sed -n "${1}p") in
        *"$2"*) ;;
        *) broken "stdout line $1 lacks: $2" ;;
    esac
}

SHA_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# ---------------------------------------------------------------------------------------
# GitHub: pick-issue.sh
# ---------------------------------------------------------------------------------------

PICK_ISSUE=loachbot-github-issue/scripts/pick-issue.sh

github_issue_basics() {
    gh_is user <<'JSON'
{"login": "me"}
JSON
    gh_is search-issues <<'JSON'
[
  {"number": 5, "title": "Newest untouched", "url": "https://x/5", "repository": {"nameWithOwner": "o/r"},
   "body": "", "commentsCount": 0, "createdAt": "2026-01-05T00:00:00Z"},
  {"number": 3, "title": "Oldest `untouched`", "url": "https://x/3", "repository": {"nameWithOwner": "o/r"},
   "body": "", "commentsCount": 0, "createdAt": "2026-01-03T00:00:00Z"},
  {"number": 4, "title": "Blocked", "url": "https://x/4", "repository": {"nameWithOwner": "o/r"},
   "body": "Needs the parser first.\n\nBlocked by #3\n", "commentsCount": 0, "createdAt": "2026-01-01T00:00:00Z"}
]
JSON
    for N in 3 4 5; do
        gh_is "repos/o/r/issues/$N" <<'JSON'
{"state": "open", "title": "x", "assignees": [{"login": "Me"}]}
JSON
    done
}

t "pick-issue takes untouched issues oldest first, and passes over a blocked one"
github_issue_basics
run "$PICK_ISSUE"
rc 0
out_has "number=3"
# shellcheck disable=SC2016  # the backticks are the title, kept literal on purpose
out_has 'title=Oldest `untouched`'
out_has "parked=false"
err_has "skipped o/r#4: blocked by #3 (open)"

t "pick-issue takes a commented-on issue before any untouched one"
github_issue_basics
gh_is search-issues <<'JSON'
[
  {"number": 3, "title": "Untouched", "url": "https://x/3", "repository": {"nameWithOwner": "o/r"},
   "body": "", "commentsCount": 0, "createdAt": "2026-01-03T00:00:00Z"},
  {"number": 9, "title": "Commented", "url": "https://x/9", "repository": {"nameWithOwner": "o/r"},
   "body": "", "commentsCount": 2, "createdAt": "2026-01-09T00:00:00Z"}
]
JSON
gh_is "repos/o/r/issues/9" <<'JSON'
{"state": "open", "assignees": [{"login": "me"}]}
JSON
run "$PICK_ISSUE"
rc 0
out_has "number=9"

t "pick-issue unblocks once the blocker is closed"
github_issue_basics
gh_is "repos/o/r/issues/3" <<'JSON'
{"state": "closed", "assignees": []}
JSON
run "$PICK_ISSUE"
rc 0
out_has "number=4"

t "pick-issue exits 6 when every candidate is passed over, case-insensitively"
github_issue_basics
run "$PICK_ISSUE" o/r "O/R#3" "o/r#5"
rc 6
err_has "skipped o/r#3: already seen in this session"
err_has "nothing to pick"

t "pick-issue exits 5 when the search cannot be read"
gh_is user <<'JSON'
{"login": "me"}
JSON
run "$PICK_ISSUE"
rc 5
err_has "cannot search issues"

parked_issue() {
    gh_is user <<'JSON'
{"login": "me"}
JSON
    gh_is search-issues <<'JSON'
[{"number": 7, "title": "Which format? (Needs Info)", "url": "https://x/7",
  "repository": {"nameWithOwner": "o/r"}, "body": "", "commentsCount": 1, "createdAt": "2026-01-01T00:00:00Z"}]
JSON
    gh_is "repos/o/r/issues/7" <<'JSON'
{"state": "open", "assignees": [{"login": "me"}]}
JSON
    gh_is "repos/o/r/issues/7/events" <<'JSON'
[{"event": "renamed", "rename": {"to": "Which format? (Needs Info)"}, "created_at": "2026-01-02T00:00:00Z"}]
JSON
}

t "pick-issue passes over a parked issue nobody has answered"
parked_issue
gh_is "repos/o/r/issues/7/comments" <<'JSON'
[{"user": {"login": "me"}, "created_at": "2026-01-03T00:00:00Z", "body": "Which one? <!-- loachbot:parked -->"},
 {"user": {"login": "stranger"}, "created_at": "2026-01-04T00:00:00Z", "body": "Use XML"}]
JSON
run "$PICK_ISSUE"
rc 6
err_has "skipped o/r#7: parked, waiting on your answer: https://x/7"

t "pick-issue picks a parked issue once you answered, with the replies"
parked_issue
gh_is "repos/o/r/issues/7/comments" <<'JSON'
[{"user": {"login": "me"}, "created_at": "2026-01-03T00:00:00Z", "body": "Use JSON"}]
JSON
run "$PICK_ISSUE"
rc 0
out_has "parked=true"
out_has "replies:"
out_has "Use JSON"

named_issue() {
    gh_is user <<'JSON'
{"login": "me"}
JSON
    gh_is "repos/o/r/issues/$1" <<JSON
{"number": $1, "title": "Named", "html_url": "https://x/$1", "repository_url": "https://api.github.com/repos/o/r",
 "body": "${2:-}", "comments": 0, "created_at": "2026-01-01T00:00:00Z", "state": "open", "assignees": [{"login": "me"}]}
JSON
}

t "pick-issue judges only the issue named, without searching"
named_issue 8
run "$PICK_ISSUE" o/r 8
rc 0
out_has "repo=o/r"
out_has "number=8"
out_has "url=https://x/8"
never_called "gh search"

t "pick-issue passes over a named issue that is blocked"
named_issue 8 "Blocked by #3"
gh_is "repos/o/r/issues/3" <<'JSON'
{"state": "open"}
JSON
run "$PICK_ISSUE" o/r 8
rc 6
err_has "skipped o/r#8: blocked by #3 (open)"

t "pick-issue exits 6 for a named pull request, and 5 for an unreadable number"
named_issue 8
gh_is "repos/o/r/issues/8" <<'JSON'
{"number": 8, "pull_request": {}, "state": "open"}
JSON
run "$PICK_ISSUE" o/r 8
rc 6
err_has "skipped o/r#8: not an issue"
run "$PICK_ISSUE" o/r 9
rc 5
err_has "cannot read o/r#9"
run "$PICK_ISSUE" 8
rc 64

# ---------------------------------------------------------------------------------------
# GitHub: pick-pr.sh
# ---------------------------------------------------------------------------------------

t "pick-pr passes over a draft with no feedback, without a clone"
gh_is user <<'JSON'
{"login": "me"}
JSON
gh_is search-prs <<'JSON'
[{"number": 1, "title": "Work in progress", "url": "https://x/1", "repository": {"nameWithOwner": "o/r"}},
 {"number": 2, "title": "Has feedback", "url": "https://x/2", "repository": {"nameWithOwner": "o/r"}}]
JSON
for N in 1 2; do
    gh_is "pr-view-$N" <<'JSON'
{"title": "t", "body": "b", "headRefOid": "abc", "state": "OPEN", "isDraft": true}
JSON
    for LIST in "pulls/$N/reviews" "issues/$N/comments" "pulls/$N/comments"; do
        gh_is "repos/o/r/$LIST" <<'JSON'
[]
JSON
    done
done
gh_is "repos/o/r/issues/2/comments" <<'JSON'
[{"id": 11, "user": {"login": "me"}, "created_at": "2026-01-01T00:00:00Z", "html_url": "https://x/c11",
  "body": "Rename this, and \"handled\":false is just text", "reactions": {"rocket": 0}}]
JSON
run loachbot-github-pr/scripts/pick-pr.sh
rc 0
out_has "number=2"
err_has "skipped o/r#1: a draft with no feedback of yours left to address"
never_called "gh repo clone"

t "pick-pr exits 6 when the only feedback is already handled"
gh_is user <<'JSON'
{"login": "me"}
JSON
gh_is search-prs <<'JSON'
[{"number": 2, "title": "Handled", "url": "https://x/2", "repository": {"nameWithOwner": "o/r"}}]
JSON
gh_is pr-view-2 <<'JSON'
{"title": "t", "body": "b", "headRefOid": "abc", "state": "OPEN", "isDraft": true}
JSON
gh_is "repos/o/r/pulls/2/reviews" <<'JSON'
[]
JSON
gh_is "repos/o/r/pulls/2/comments" <<'JSON'
[]
JSON
gh_is "repos/o/r/issues/2/comments" <<'JSON'
[{"id": 11, "user": {"login": "me"}, "created_at": "2026-01-01T00:00:00Z", "html_url": "https://x/c11",
  "body": "Rename this", "reactions": {"rocket": 1}}]
JSON
gh_is "repos/o/r/issues/comments/11/reactions?content=rocket" <<'JSON'
[{"id": 99, "user": {"login": "me"}}]
JSON
run loachbot-github-pr/scripts/pick-pr.sh
rc 6

t "pick-pr judges only the PR named, by the same rules"
gh_is pr-view-2 <<'JSON'
{"number": 2, "title": "Named", "url": "https://x/2", "state": "OPEN", "isDraft": true}
JSON
for LIST in pulls/2/reviews pulls/2/comments; do
    gh_is "repos/o/r/$LIST" <<'JSON'
[]
JSON
done
gh_is "repos/o/r/issues/2/comments" <<'JSON'
[{"id": 11, "user": {"login": "me"}, "created_at": "2026-01-01T00:00:00Z", "html_url": "https://x/c11",
  "body": "Rename this", "reactions": {"rocket": 0}}]
JSON
gh_is user <<'JSON'
{"login": "me"}
JSON
run loachbot-github-pr/scripts/pick-pr.sh o/r 2
rc 0
out_has "number=2"
out_has "url=https://x/2"
never_called "gh search"
gh_is pr-view-2 <<'JSON'
{"number": 2, "title": "Named", "url": "https://x/2", "state": "OPEN", "isDraft": false}
JSON
run loachbot-github-pr/scripts/pick-pr.sh o/r 2
rc 6
err_has "skipped o/r#2: no longer an open draft"
run loachbot-github-pr/scripts/pick-pr.sh o/r 3
rc 5

# ---------------------------------------------------------------------------------------
# GitHub: wait-for-checks.sh
# ---------------------------------------------------------------------------------------

WAIT=loachbot-github-issue/scripts/wait-for-checks.sh
export LOACHBOT_CHECKS_INTERVAL=0 LOACHBOT_CHECKS_SETTLE=0 LOACHBOT_CHECKS_ATTEMPTS=2

checks_are() {
    gh_is pr-view-7 <<JSON
{"headRefOid": "$SHA_A", "statusCheckRollup": [{}]}
JSON
    gh_is pr-checks-7
}

t "wait-for-checks passes at once when the checks settled long ago"
checks_are <<'JSON'
[{"bucket": "pass", "state": "SUCCESS", "startedAt": "2020-01-01T00:00:00Z", "completedAt": "2020-01-01T00:05:00Z"}]
JSON
run "$WAIT" o r 7 "$SHA_A"
rc 0
err_has "nothing has changed for"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = "report: CI passed." ] || broken "last line is not the report"

t "wait-for-checks exits 1 on a failed check"
checks_are <<'JSON'
[{"bucket": "pass", "state": "SUCCESS"}, {"bucket": "fail", "state": "FAILURE"}]
JSON
run "$WAIT" o r 7 "$SHA_A"
rc 1
out_has "report: CI failed."

t "wait-for-checks exits 7 for a check waiting on approval, not 1"
checks_are <<'JSON'
[{"bucket": "fail", "state": "ACTION_REQUIRED"}]
JSON
run "$WAIT" o r 7 "$SHA_A"
rc 7

t "wait-for-checks exits 8 while checks are pending"
checks_are <<'JSON'
[{"bucket": "pending", "state": "IN_PROGRESS"}]
JSON
run "$WAIT" o r 7 "$SHA_A"
rc 8

t "wait-for-checks exits 8, not 0, while the PR head is not the pushed commit"
checks_are <<'JSON'
[{"bucket": "pass", "state": "SUCCESS", "startedAt": "2020-01-01T00:00:00Z", "completedAt": "2020-01-01T00:05:00Z"}]
JSON
run "$WAIT" o r 7 "$SHA_B"
rc 8
err_has "not yet the pushed"

t "wait-for-checks refuses a short SHA"
run "$WAIT" o r 7 abc123
rc 64

# ---------------------------------------------------------------------------------------
# GitLab: find-issues.sh
# ---------------------------------------------------------------------------------------

FIND_ISSUES=loachbot-gitlab-issue/scripts/find-issues.sh
ISSUE_SEARCH='issues?scope=all&author_id=1&state=opened&order_by=updated_at&sort=desc&per_page=100'

gitlab_user() {
    glab_is user <<'JSON'
{"username": "me", "id": 1}
JSON
}

# issue <iid> <created-day> <notes> <mrs> <labels-json> <assignees-json> <description>
issue() {
    jq -n --argjson iid "$1" --arg day "$2" --argjson notes "$3" --argjson mrs "$4" \
        --argjson labels "$5" --argjson who "$6" --arg description "$7" '{
            iid: $iid, title: "Issue \($iid)", state: "opened", labels: $labels,
            assignees: ($who | map({username: .})), project_id: 10,
            references: {full: "project/foo#\($iid)"}, merge_requests_count: $mrs,
            description: $description, web_url: "https://g/\($iid)", user_notes_count: $notes,
            created_at: "2026-01-\($day)T00:00:00Z", updated_at: "2026-02-\($day)T00:00:00Z"}'
}

t "find-issues picks a resume, then the oldest ready issue, and explains each skip"
gitlab_user
{
    issue 5 05 0 0 '[]' '[]' ''
    issue 3 03 0 0 '["category::bug"]' '[]' ''
    issue 6 06 0 1 '[]' '[]' ''
    issue 7 07 0 0 '["state::needsWork"]' '["me"]' ''
    issue 8 01 0 0 '[]' '[]' 'Depends on: #3 and #5'
    issue 9 02 0 0 '["state::needsReview"]' '[]' ''
} | jq -s '.' | glab_is "$ISSUE_SEARCH"
glab_is "projects/10/issues/6/related_merge_requests" <<'JSON'
[{"state": "merged", "references": {"full": "project/foo!1"}},
 {"state": "opened", "references": {"full": "project/foo!2"}}]
JSON
glab_is "projects/10/issues/3" <<'JSON'
{"state": "opened"}
JSON
run "$FIND_ISSUES"
rc 0
line_has 1 "kind=resume"
out_has "project=foo"
out_has "iid=7"
out_has "title=Issue 7"
out_lacks "iid=3"
# With the resume passed over, the oldest ready issue is next, and the skips are explained.
run "$FIND_ISSUES" foo#7
rc 0
line_has 1 "kind=ready"
out_has "iid=3"
out_has "labels=category::bug"
err_has "skipped project/foo#7: already seen in this session"
run "$FIND_ISSUES" foo#7 foo#3 foo#5
rc 6
err_has "skipped project/foo#6: has an open merge request, project/foo!2"
err_has "skipped project/foo#8: blocked by #3 (opened)"

t "find-issues puts a commented-on issue ahead of older untouched ones"
gitlab_user
{
    issue 3 03 0 0 '[]' '[]' ''
    issue 5 05 2 0 '[]' '[]' ''
} | jq -s '.' | glab_is "$ISSUE_SEARCH"
run "$FIND_ISSUES"
rc 0
out_has "iid=5"

t "find-issues says why a named issue cannot be picked up"
gitlab_user
issue 9 02 0 0 '[]' '["bob"]' '' | jq -s '.' | glab_is 'projects/project%2Ffoo/issues?iids%5B%5D=9&per_page=1'
run "$FIND_ISSUES" foo 9
rc 6
err_has "skipped project/foo#9: it is assigned to bob"

t "find-issues exits 5 when the search cannot be read"
gitlab_user
run "$FIND_ISSUES"
rc 5

t "find-issues picks a parked issue only once it has a reply, and prints the replies"
gitlab_user
issue 4 04 1 1 '["state::blocked"]' '["me"]' '' | jq -s '.' | glab_is "$ISSUE_SEARCH"
NOTES='projects/project%2Ffoo/issues/4/notes?sort=asc&order_by=created_at&per_page=100'
glab_is "$NOTES" <<'JSON'
[{"system": false, "author": {"username": "me"}, "created_at": "2026-01-05T00:00:00Z",
  "body": "Which branch?\n\n/do:label ~\"state::blocked\""}]
JSON
run "$FIND_ISSUES"
rc 6
err_has "skipped project/foo#4: parked, waiting on an answer"
glab_is "$NOTES" <<'JSON'
[{"system": false, "author": {"username": "me"}, "created_at": "2026-01-05T00:00:00Z",
  "body": "Which branch?\n\n/do:label ~\"state::blocked\""},
 {"system": false, "author": {"username": "maintainer"}, "created_at": "2026-01-06T00:00:00Z", "body": "2.x"}]
JSON
run "$FIND_ISSUES"
rc 0
line_has 1 "kind=parked"
out_has "mrs=1"
out_has "replies:"
out_has '"author":"maintainer"'
out_lacks "Which branch?"

# ---------------------------------------------------------------------------------------
# GitLab: claim-issue.sh, confirm-handback.sh
# ---------------------------------------------------------------------------------------

t "claim-issue posts nothing when somebody else holds the issue"
gitlab_user
glab_is "projects/project%2Ffoo/issues/3" <<'JSON'
{"assignees": [{"username": "bob"}], "labels": []}
JSON
run loachbot-gitlab-issue/scripts/claim-issue.sh foo 3
rc 7
never_called "issue note"

t "claim-issue posts nothing when the issue cannot be read"
gitlab_user
run loachbot-gitlab-issue/scripts/claim-issue.sh foo 3
rc 5
never_called "issue note"

t "claim-issue posts once, then exits 6 when drupalbot never acts"
gitlab_user
glab_is "projects/project%2Ffoo/issues/3" <<'JSON'
{"assignees": [], "labels": []}
JSON
LOACHBOT_CLAIM_POLL=0 LOACHBOT_CLAIM_MAX_POLLS=2 run loachbot-gitlab-issue/scripts/claim-issue.sh foo 3
rc 6
called "issue note 3 -R git.drupalcode.org/project/foo -m /do:assign me"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"

HANDBACK=loachbot-gitlab-mr/scripts/confirm-handback.sh
export LOACHBOT_HANDBACK_POLL=0 LOACHBOT_HANDBACK_MAX_POLLS=1

t "confirm-handback exits 0 at needs-review and unassigned, and posts nothing"
gitlab_user
glab_is "projects/project%2Ffoo/issues/3" <<'JSON'
{"assignees": [], "labels": ["state::needsReview"]}
JSON
run "$HANDBACK" foo 3
rc 0
never_called "issue note"

t "confirm-handback exits 6 while you are still assigned"
gitlab_user
glab_is "projects/project%2Ffoo/issues/3" <<'JSON'
{"assignees": [{"username": "me"}], "labels": ["state::needsReview"]}
JSON
run "$HANDBACK" foo 3
rc 6

t "confirm-handback exits 5, not 0, without a username to compare"
glab_is "projects/project%2Ffoo/issues/3" <<'JSON'
{"assignees": [], "labels": ["state::needsReview"]}
JSON
run "$HANDBACK" foo 3
rc 5

# ---------------------------------------------------------------------------------------
# GitLab: find-mrs.sh, pick-mr.sh, handback-ready.sh
# ---------------------------------------------------------------------------------------

MR_SEARCH='merge_requests?scope=all&author_id=1&state=opened&order_by=updated_at&sort=desc&per_page=100'

# mr <iid> <source-project> <pipeline-id or null> <pipeline-status> <merge_status> <behind> <title>
mr() {
    jq -n --argjson iid "$1" --argjson source "$2" --argjson pipeline "$3" --arg status "$4" \
        --arg merge "$5" --argjson behind "$6" --arg title "$7" '{
            iid: $iid, project_id: 10, title: $title, references: {full: "project/foo!\($iid)"},
            target_branch: "1.x", source_branch: "\($iid)-fix", source_project_id: $source,
            target_project_id: 10, web_url: "https://g/mr/\($iid)", author: {username: "me"},
            draft: false, merge_status: $merge, has_conflicts: false, diverged_commits_count: $behind,
            head_pipeline: (if $pipeline then {id: $pipeline, project_id: 10, status: $status} else null end)}'
}

# Three merge requests: !1 clean, !2 with a forgiven job red, !3 behind and unchecked.
three_mrs() {
    gitlab_user
    {
        mr 1 21 100 success can_be_merged 5 "Clean"
        mr 2 22 200 success can_be_merged 0 "Forgiven failure"
        mr 3 23 null none unchecked 3 "Behind"
    } | jq -s '.' | glab_is "$MR_SEARCH"
    mr 1 21 100 success can_be_merged 5 "Clean" |
        tee "$FAKE/glab/$(key 'projects/project%2Ffoo/merge_requests/1').json" |
        glab_is 'projects/10/merge_requests/1?include_diverged_commits_count=true'
    mr 2 22 200 success can_be_merged 0 "Forgiven failure" |
        tee "$FAKE/glab/$(key 'projects/project%2Ffoo/merge_requests/2').json" |
        glab_is 'projects/10/merge_requests/2?include_diverged_commits_count=true'
    mr 3 23 null none unchecked 3 "Behind" |
        tee "$FAKE/glab/$(key 'projects/project%2Ffoo/merge_requests/3').json" |
        glab_is 'projects/10/merge_requests/3?include_diverged_commits_count=true'
    glab_is 'projects/10/pipelines/100/jobs?per_page=100' <<'JSON'
[{"id": 1, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
    glab_is 'projects/10/pipelines/200/jobs?per_page=100' <<'JSON'
[{"id": 2, "name": "phpcs", "status": "failed", "allow_failure": true},
 {"id": 3, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
    for P in 100 200; do
        glab_is "projects/10/pipelines/$P/bridges?per_page=100" <<'JSON'
[]
JSON
    done
    for N in 1 2 3; do
        glab_is "projects/2$N" <<JSON
{"path_with_namespace": "issue/foo-55$N"}
JSON
    done
    glab_is 'projects/project%2Ffoo' <<'JSON'
{"id": 10, "issues_enabled": true}
JSON
}

# issue_is <iid> <labels-json>
issue_is() {
    jq -n --argjson iid "$1" --argjson labels "$2" \
        '{iid: $iid, title: "Issue \($iid)", state: "opened", labels: $labels,
          web_url: "https://g/\($iid)", description: "Do the thing."}' |
        glab_is "projects/project%2Ffoo/issues/$1"
}

t "find-mrs counts a forgiven failure, and reports behind and conflicts"
three_mrs
run loachbot-gitlab-mr/scripts/find-mrs.sh
rc 0
line_has 1 "project/foo!1	1.x	pipeline=success	failing=0	behind=5	conflicts=no	Clean"
line_has 2 "project/foo!2	1.x	pipeline=success	failing=1	behind=0	conflicts=no	Forgiven failure"
line_has 3 "project/foo!3	1.x	pipeline=none	failing=0	behind=3	conflicts=?	Behind"

t "pick-mr takes the failing merge request, and leaves the clean one alone"
three_mrs
issue_is 552 '["state::needsWork"]'
run loachbot-gitlab-mr/scripts/pick-mr.sh
rc 0
[ "$(printf '%s' "$OUT" | jq -r '"\(.ref) \(.tier) \(.failing) \(.issue_ref) \(.issue.status) \(.mine)"')" = \
    "project/foo!2 1 1 552 state::needsWork true" ] || broken "wrong pick"

t "pick-mr will not touch a merge request whose issue is RTBC, and moves on"
three_mrs
issue_is 552 '["state::rtbc"]'
issue_is 553 '[]'
run loachbot-gitlab-mr/scripts/pick-mr.sh
rc 0
err_has "skipped project/foo!2: its issue is state::rtbc"
[ "$(printf '%s' "$OUT" | jq -r '"\(.ref) \(.tier) \(.conflicts)"')" = "project/foo!3 2 ?" ] ||
    broken "wrong pick"

t "pick-mr fails closed when the issue cannot be read"
three_mrs
issue_is 553 '["state::blocked"]'
run loachbot-gitlab-mr/scripts/pick-mr.sh
rc 6
err_has "skipped project/foo!2: its issue 552 could not be checked"
err_has "skipped project/foo!3: its issue is state::blocked"
err_has "1 merge request(s) have nothing failing and no conflict"

t "pick-mr judges a named merge request by the same guards, skipping the triage"
three_mrs
issue_is 551 '[]'
run loachbot-gitlab-mr/scripts/pick-mr.sh foo 1
rc 0
[ "$(printf '%s' "$OUT" | jq -r '"\(.ref) \(.tier) \(.failing)"')" = "project/foo!1 named null" ] ||
    broken "wrong pick"

t "pick-mr exits 6 with no open merge requests, 5 when a named one is unreadable"
gitlab_user
glab_is "$MR_SEARCH" <<'JSON'
[]
JSON
run loachbot-gitlab-mr/scripts/pick-mr.sh
rc 6
run loachbot-gitlab-mr/scripts/pick-mr.sh foo 404
rc 5

t "handback-ready reports open threads, draft and assignment in one call"
gitlab_user
mr 2 22 200 success can_be_merged 0 "x" | glab_is 'projects/project%2Ffoo/merge_requests/2'
glab_is 'projects/project%2Ffoo/merge_requests/2/discussions?per_page=100' <<'JSON'
[{"notes": [{"resolvable": true, "resolved": false}]},
 {"notes": [{"resolvable": true, "resolved": true}]},
 {"notes": [{"resolvable": false}]}]
JSON
glab_is 'projects/project%2Ffoo/issues/552' <<'JSON'
{"assignees": [{"username": "me"}]}
JSON
run loachbot-gitlab-mr/scripts/handback-ready.sh foo 2 552
rc 0
out_has "open_threads=1"
out_has "draft=false"
out_has "mine=true"
out_has "issue_assigned_to_me=true"

t "handback-ready prints nothing when a read fails"
gitlab_user
mr 2 22 200 success can_be_merged 0 "x" | glab_is 'projects/project%2Ffoo/merge_requests/2'
run loachbot-gitlab-mr/scripts/handback-ready.sh foo 2 552
rc 5
[ -z "$OUT" ] || broken "printed a partial answer"

# ---------------------------------------------------------------------------------------
# GitLab: read-issue.sh, find-reviews.sh
# ---------------------------------------------------------------------------------------

t "read-issue exits 5 when the project's world cannot be told"
run loachbot-gitlab-review/scripts/read-issue.sh foo 552
rc 5

t "read-issue marks an RTBC issue not actionable"
glab_is 'projects/project%2Ffoo' <<'JSON'
{"id": 10, "issues_enabled": true}
JSON
issue_is 552 '["state::rtbc_please"]'
run loachbot-gitlab-review/scripts/read-issue.sh foo 552
rc 0
[ "$(printf '%s' "$OUT" | jq -r '"\(.source) \(.actionable) \(.writable)"')" = "gitlab false true" ] ||
    broken "wrong verdict"

t "find-reviews leaves out a merge request already reviewed at its head"
gitlab_user
glab_is 'merge_requests?reviewer_id=1&state=opened&scope=all&order_by=updated_at&sort=desc&per_page=30' <<JSON
[{"iid": 4, "project_id": 10, "sha": "$SHA_A", "title": "Reviewed", "updated_at": "2026-01-09T00:00:00Z",
  "author": {"username": "bob"}, "references": {"full": "project/foo!4"}},
 {"iid": 5, "project_id": 10, "sha": "$SHA_B", "title": "Pushed since", "updated_at": "2026-01-08T00:00:00Z",
  "author": {"username": "bob"}, "references": {"full": "project/foo!5"}},
 {"iid": 6, "project_id": 10, "sha": "$SHA_B", "title": "Mine", "updated_at": "2026-01-10T00:00:00Z",
  "author": {"username": "me"}, "references": {"full": "project/foo!6"}}]
JSON
glab_is 'merge_requests?assignee_id=1&state=opened&scope=all&order_by=updated_at&sort=desc&per_page=30' <<'JSON'
[]
JSON
for N in 4 5; do
    glab_is "projects/10/merge_requests/$N/notes?sort=asc&order_by=created_at&per_page=100" <<JSON
[{"author": {"username": "bob"}, "body": "<!-- loachbot:review $SHA_B -->"},
 {"author": {"username": "me"}, "body": "**Looks good**\n\n<!-- loachbot:review $SHA_A -->"},
 {"author": {"username": "me"}, "body": "a later comment, no marker"}]
JSON
done
run loachbot-gitlab-review/scripts/find-reviews.sh
rc 0
line_has 1 "project/foo!5	bob	reviewed=stale	Pushed since"
out_lacks "foo!4"
out_lacks "foo!6"
err_has "skipped project/foo!4: already reviewed at its current commit"

t "find-reviews exits 6 with nothing waiting"
gitlab_user
for ROLE in reviewer_id assignee_id; do
    glab_is "merge_requests?$ROLE=1&state=opened&scope=all&order_by=updated_at&sort=desc&per_page=30" <<'JSON'
[]
JSON
done
run loachbot-gitlab-review/scripts/find-reviews.sh
rc 6

# ---------------------------------------------------------------------------------------
# Status: github-status.sh, gitlab-status.sh
# ---------------------------------------------------------------------------------------

t "github-status sorts items by whose move it is, parked ones first"
gh_is search-issues <<'JSON'
[{"number": 1, "title": "Queued", "url": "https://x/1", "repository": {"nameWithOwner": "o/r"}},
 {"number": 2, "title": "Which? (Needs Info)", "url": "https://x/2", "repository": {"nameWithOwner": "o/r"}}]
JSON
gh_is search-prs <<'JSON'
[{"number": 3, "title": "Ready", "url": "https://x/3", "isDraft": false, "repository": {"nameWithOwner": "o/r"}},
 {"number": 4, "title": "Draft", "url": "https://x/4", "isDraft": true, "repository": {"nameWithOwner": "o/r"}}]
JSON
run loachbot-status/scripts/github-status.sh
rc 0
line_has 1 "answer	o/r#2	https://x/2	Which? (Needs Info)"
line_has 2 "review	o/r#3"
line_has 3 "draft	o/r#4"
line_has 4 "queued	o/r#1"

t "github-status prints nothing when one search fails, and exits 6 when both are empty"
gh_is search-issues <<'JSON'
[{"number": 1, "title": "Queued", "url": "https://x/1", "repository": {"nameWithOwner": "o/r"}}]
JSON
run loachbot-status/scripts/github-status.sh
rc 5
[ -z "$OUT" ] || broken "printed half a status"
for KIND in search-issues search-prs; do
    gh_is "$KIND" <<'JSON'
[]
JSON
done
run loachbot-status/scripts/github-status.sh
rc 6

STATUS_LISTS='state=opened&scope=all&order_by=updated_at&sort=desc&per_page=100'

# status_mr <iid> <author> <title> <threads-resolved> <merge_status>
status_mr() {
    jq -n --argjson iid "$1" --arg author "$2" --arg title "$3" --argjson resolved "$4" --arg merge "$5" '{
        title: $title, web_url: "https://g/mr/\($iid)", references: {full: "project/foo!\($iid)"},
        author: {username: $author}, blocking_discussions_resolved: $resolved,
        has_conflicts: false, merge_status: $merge}'
}

t "gitlab-status names parked, threads, conflict, review, claimed and open"
gitlab_user
glab_is "issues?assignee_id=1&$STATUS_LISTS" <<'JSON'
[{"title": "Claimed", "web_url": "https://g/1", "labels": [], "references": {"full": "project/foo#1"}},
 {"title": "Parked", "web_url": "https://g/2", "labels": ["state::blocked"], "references": {"full": "project/foo#2"}},
 {"title": "Elsewhere", "web_url": "https://g/3", "labels": [], "references": {"full": "other/foo#3"}}]
JSON
{
    status_mr 1 me "Fine" true can_be_merged
    status_mr 2 me "Threads" false can_be_merged
    status_mr 3 me "Conflict" true cannot_be_merged
    status_mr 4 me "Parked (Needs Info)" false cannot_be_merged
} | jq -s '.' | glab_is "merge_requests?author_id=1&$STATUS_LISTS"
{
    status_mr 5 bob "Theirs" true can_be_merged
    status_mr 1 me "Fine" true can_be_merged
} | jq -s '.' | glab_is "merge_requests?reviewer_id=1&$STATUS_LISTS"
run loachbot-status/scripts/gitlab-status.sh
rc 0
line_has 1 "answer	project/foo#2"
line_has 2 "answer	project/foo!4"
line_has 3 "threads	project/foo!2"
line_has 4 "conflict	project/foo!3"
line_has 5 "review	project/foo!5"
line_has 6 "claimed	project/foo#1"
line_has 7 "open	project/foo!1"
out_lacks "other/foo"
[ "$(printf '%s\n' "$OUT" | wc -l)" -eq 7 ] || broken "an item is listed twice"

t "gitlab-status prints nothing when a list fails"
gitlab_user
glab_is "issues?assignee_id=1&$STATUS_LISTS" <<'JSON'
[{"title": "Claimed", "web_url": "https://g/1", "labels": [], "references": {"full": "project/foo#1"}}]
JSON
run loachbot-status/scripts/gitlab-status.sh
rc 5
[ -z "$OUT" ] || broken "printed half a status"

# ---------------------------------------------------------------------------------------
# Cleanup: cleanup.sh, against real git repositories in a temporary directory
# ---------------------------------------------------------------------------------------

CLEANUP=loachbot-cleanup/scripts/cleanup.sh
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# A base clone with four worktrees - pushed, unpushed, dirty and detached - plus a
# leftover branch, a leftover remote, and a branch that is not a run's.
debris() {
    export LOACHBOT_PROJECTS_DIR="$FAKE/projects" LOACHBOT_CLEANUP_MIN_AGE=0
    BASE="$FAKE/projects/o/r"
    git init -q --bare -b main "$FAKE/origin.git"
    git clone -q "$FAKE/origin.git" "$BASE" 2>/dev/null
    git -C "$BASE" commit -q --allow-empty -m one
    git -C "$BASE" push -q origin HEAD:main
    git -C "$BASE" worktree add -q -b fix/issue-1 "$BASE.worktrees/issue-1" origin/main
    git -C "$BASE.worktrees/issue-1" commit -q --allow-empty -m pushed
    git -C "$BASE.worktrees/issue-1" push -q origin HEAD:refs/heads/fix/issue-1
    git -C "$BASE" worktree add -q -b fix/issue-2 "$BASE.worktrees/issue-2" origin/main
    git -C "$BASE.worktrees/issue-2" commit -q --allow-empty -m unpushed
    git -C "$BASE" worktree add -q -b fix/issue-3 "$BASE.worktrees/issue-3" origin/main
    echo stray >"$BASE.worktrees/issue-3/stray.txt"
    git -C "$BASE" worktree add -q --detach "$BASE.worktrees/plan" origin/main
    git -C "$BASE" branch -q mr-9 origin/main
    git -C "$BASE" branch -q my-own-work origin/main
    git -C "$BASE" remote add fork-mr-9 "$FAKE/origin.git"
    git -C "$BASE" remote add fork-issue-2 "$FAKE/origin.git"
    printf 'loachbot-db-issue-1\nloachbot-db-issue-2\n' >"$FAKE/docker-ps"
}

t "cleanup lists what is safe to remove and why the rest is kept, and removes nothing"
debris
run "$CLEANUP"
rc 0
out_has "remove	worktree	$BASE.worktrees/issue-1"
out_has "keep	worktree	$BASE.worktrees/issue-2	$BASE	1 commit(s) on no remote"
out_has "keep	worktree	$BASE.worktrees/issue-3	$BASE	uncommitted changes"
out_has "remove	worktree	$BASE.worktrees/plan"
out_has "remove	branch	mr-9"
out_has "remove	remote	fork-mr-9"
out_has "remove	container	loachbot-db-issue-1"
out_has "keep	container	loachbot-db-issue-2"
out_lacks "my-own-work"
out_lacks "fork-issue-2"
[ -d "$BASE.worktrees/issue-1" ] || broken "removed a worktree without --apply"
never_called "docker rm"

t "cleanup --apply removes only what it listed, and keeps unpushed and dirty work"
debris
run "$CLEANUP" --apply
rc 0
out_has "removed	worktree	$BASE.worktrees/issue-1"
[ ! -d "$BASE.worktrees/issue-1" ] || broken "issue-1 worktree still there"
[ ! -d "$BASE.worktrees/plan" ] || broken "plan worktree still there"
[ -d "$BASE.worktrees/issue-2" ] || broken "removed a worktree with an unpushed commit"
[ -f "$BASE.worktrees/issue-3/stray.txt" ] || broken "removed a worktree with uncommitted changes"
BRANCHES=$(git -C "$BASE" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ')
[ "$BRANCHES" = "fix/issue-2 fix/issue-3 main my-own-work " ] || broken "branches left: $BRANCHES"
[ "$(git -C "$BASE" remote | sort | tr '\n' ' ')" = "fork-issue-2 origin " ] || broken "wrong remotes left"
called "docker rm -f loachbot-db-issue-1"
never_called "docker rm -f loachbot-db-issue-2"

t "cleanup keeps a worktree touched recently, since a run may be in it"
debris
LOACHBOT_CLEANUP_MIN_AGE=60 run "$CLEANUP"
rc 0
out_has "keep	worktree	$BASE.worktrees/issue-1	$BASE	touched in the last 60 minutes"
out_lacks "remove	worktree"

t "cleanup exits 6 with nothing left behind, and ignores a clone no run has used"
export LOACHBOT_PROJECTS_DIR="$FAKE/projects"
git init -q -b main "$FAKE/projects/o/mine"
git -C "$FAKE/projects/o/mine" commit -q --allow-empty -m one
git -C "$FAKE/projects/o/mine" branch -q issue-5
run "$CLEANUP"
rc 6

# ---------------------------------------------------------------------------------------
# Teardown, parking, pushing and opening: the writes a run ends on
# ---------------------------------------------------------------------------------------

TEARDOWN=loachbot-github-issue/scripts/teardown-worktree.sh

# A base clone with one worktree on fix/issue-1, carrying one commit that is on origin.
worktree() {
    BASE="$FAKE/projects/o/r"
    WT="$BASE.worktrees/issue-1"
    git init -q --bare -b main "$FAKE/origin.git"
    git clone -q "$FAKE/origin.git" "$BASE" 2>/dev/null
    echo one >"$BASE/one.txt"
    git -C "$BASE" add one.txt
    git -C "$BASE" commit -q -m one
    git -C "$BASE" push -q origin HEAD:main
    git -C "$BASE" worktree add -q -b fix/issue-1 "$WT" origin/main
    echo fix >"$WT/fix.txt"
    git -C "$WT" add fix.txt
    git -C "$WT" commit -q -m fix
    git -C "$WT" push -q origin HEAD:refs/heads/fix/issue-1
}

t "teardown removes a pushed worktree, its branch and its fork remote"
worktree
git -C "$BASE" remote add fork-issue-1 "$FAKE/origin.git"
echo stray >"$WT/stray.txt"
run "$TEARDOWN" "$WT"
rc 0
[ ! -d "$WT" ] || broken "worktree still there"
[ -z "$(git -C "$BASE" branch --list fix/issue-1)" ] || broken "branch still there"
[ "$(git -C "$BASE" remote | tr '\n' ' ')" = "origin " ] || broken "fork remote still there"
run "$TEARDOWN" "$WT"
rc 0

t "teardown keeps a worktree with a commit on no remote, and changes nothing"
worktree
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
git -C "$WT" commit -q -m more
run "$TEARDOWN" "$WT"
rc 7
err_has "1 commit(s) on no remote"
[ -f "$WT/more.txt" ] || broken "removed unpushed work"
[ -n "$(git -C "$BASE" branch --list fix/issue-1)" ] || broken "deleted the branch"

t "teardown removes a worktree that was rebased and never pushed: copies are not work"
worktree
echo two >"$BASE/two.txt"
git -C "$BASE" add two.txt
git -C "$BASE" commit -q -m two
git -C "$BASE" push -q origin HEAD:main
git -C "$WT" rebase -q origin/main
[ "$(git -C "$WT" rev-parse HEAD)" != "$(git -C "$WT" rev-parse origin/fix/issue-1)" ] || broken "the rebase rewrote nothing"
run "$TEARDOWN" "$WT"
rc 0
[ ! -d "$WT" ] || broken "worktree still there"

t "teardown takes the pushed SHA for a push to a URL, which leaves no tracking ref"
worktree
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
git -C "$WT" commit -q -m more
# A repository of its own, as a fork is: newer git records a push to a URL that is also a
# remote's, which would make this the pushed case above.
git init -q --bare -b main "$FAKE/fork.git"
git -C "$WT" push -q "$FAKE/fork.git" HEAD:refs/heads/elsewhere
run "$TEARDOWN" "$WT"
rc 7
run "$TEARDOWN" "$WT" "$(git -C "$WT" rev-parse HEAD)"
rc 0

t "teardown will not touch a directory that is not a run's worktree"
worktree
run "$TEARDOWN" "$BASE"
rc 7
[ -d "$BASE/.git" ] || broken "removed the base clone"
mkdir -p "$FAKE/elsewhere.worktrees/x"
run "$TEARDOWN" "$FAKE/elsewhere.worktrees/x"
rc 7

PARK=loachbot-github-issue/scripts/park.sh

t "park posts the question with its marker, then renames, in that order"
gh_is "repos/o/r/issues/3" <<'JSON'
{"title": "Parser `breaks`"}
JSON
echo "Which parser?" >"$FAKE/question.md"
run "$PARK" o r 3 "$FAKE/question.md"
rc 0
# shellcheck disable=SC2016  # the backticks are the title, kept literal on purpose
out_has 'title=Parser `breaks` (Needs Info)'
[ "$(grep -n -m1 -- '-X POST repos/o/r/issues/3/comments' "$FAKE/calls" | cut -d: -f1)" -lt \
    "$(grep -n -m1 -- '-X PATCH repos/o/r/issues/3' "$FAKE/calls" | cut -d: -f1)" ] || broken "renamed before asking"
# shellcheck disable=SC2016
called 'title=Parser `breaks` (Needs Info)'

t "park posts nothing when the title cannot be read, and --lift only renames"
echo "Which parser?" >"$FAKE/question.md"
run "$PARK" o r 3 "$FAKE/question.md"
rc 5
never_called "-X POST"
never_called "-X PATCH"
gh_is "repos/o/r/issues/3" <<'JSON'
{"title": "Parser breaks (Needs Info)"}
JSON
run "$PARK" o r 3 --lift
rc 0
out_has "title=Parser breaks"
out_lacks "Needs Info"
called "-X PATCH repos/o/r/issues/3 -f title=Parser breaks"
never_called "-X POST"

PUSH_FIX=loachbot-github-issue/scripts/push-fix.sh

# A worktree on fix/issue-1 with nothing of its own yet, and the files a push needs.
unpushed_fix() {
    BASE="$FAKE/projects/o/r"
    WT="$BASE.worktrees/issue-1"
    git init -q --bare -b main "$FAKE/origin.git"
    git clone -q "$FAKE/origin.git" "$BASE" 2>/dev/null
    git -C "$BASE" commit -q --allow-empty -m one
    git -C "$BASE" push -q origin HEAD:main
    git -C "$BASE" worktree add -q -b fix/issue-1 "$WT" origin/main
    echo "Fix the parser" >"$FAKE/message.txt"
    echo "Fixes #1" >"$FAKE/body.md"
    gh_is repo-view <<'JSON'
{"defaultBranchRef": {"name": "main"}}
JSON
    gh_is pr-list <<'JSON'
[]
JSON
}

t "push-fix commits what is staged, pushes the issue branch and opens a Pull Request"
unpushed_fix
echo fix >"$WT/fix.txt"
git -C "$WT" add fix.txt
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 0
out_has "pushed=$(git -C "$WT" rev-parse HEAD)"
out_has "pr_number=77"
[ "$(git -C "$WT" log -1 --format=%s)" = "Fix the parser" ] || broken "wrong commit message"
[ "$(git -C "$BASE" ls-remote origin refs/heads/fix/issue-1 | cut -f1)" = "$(git -C "$WT" rev-parse HEAD)" ] || broken "not pushed"
called "gh pr create --repo o/r --head fix/issue-1 --base main --title Fix the parser"

t "push-fix reuses an open Pull Request, and pushes a resumed branch with nothing staged"
unpushed_fix
echo fix >"$WT/fix.txt"
git -C "$WT" add fix.txt
git -C "$WT" commit -q -m earlier
gh_is pr-list <<'JSON'
[{"number": 12, "isCrossRepository": true}, {"number": 9, "isCrossRepository": false}]
JSON
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 0
out_has "pr_number=9"
never_called "gh pr create"

t "push-fix exits 6 with nothing staged and no commits, and pushes nothing"
unpushed_fix
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 6
[ -z "$(git -C "$BASE" ls-remote origin refs/heads/fix/issue-1)" ] || broken "pushed an empty branch"
never_called "gh pr"

t "push-fix exits 3 when somebody else pushed, and 7 off the issue's branch"
unpushed_fix
git -C "$BASE" push -q origin origin/main:refs/heads/fix/issue-1
echo fix >"$WT/fix.txt"
git -C "$WT" add fix.txt
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 3
never_called "gh pr"
git -C "$WT" checkout -q -b something-else
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 7

t "push-fix exits 5, not a duplicate Pull Request, when the open ones cannot be listed"
unpushed_fix
rm "$FAKE/gh/pr-list.json"
echo fix >"$WT/fix.txt"
git -C "$WT" add fix.txt
run "$PUSH_FIX" o r 1 "$WT" "$FAKE/message.txt" "$FAKE/body.md"
rc 5
out_has "pushed="
never_called "gh pr create"

PARK_MR=loachbot-gitlab-mr/scripts/park-mr.sh

t "park-mr asks in a note that is not resolvable, discloses AI, then renames"
glab_is "projects/project%2Ffoo/merge_requests/23" <<'JSON'
{"title": "Issue #5: Fix it"}
JSON
echo "Which branch?" >"$FAKE/question.md"
run "$PARK_MR" foo 23 "$FAKE/question.md"
rc 0
out_has "title=Issue #5: Fix it (Needs Info)"
called "glab mr note create 23 -R git.drupalcode.org/project/foo --resolvable=false -m Which branch?"
called "AI-Generated: Yes"
[ "$(grep -n -m1 'mr note create' "$FAKE/calls" | cut -d: -f1)" -lt \
    "$(grep -n -m1 'mr update' "$FAKE/calls" | cut -d: -f1)" ] || broken "renamed before asking"

t "park-mr posts nothing when the title cannot be read, and --lift only renames"
echo "Which branch?" >"$FAKE/question.md"
run "$PARK_MR" foo 23 "$FAKE/question.md"
rc 5
never_called "mr note"
never_called "mr update"
glab_is "projects/project%2Ffoo/merge_requests/23" <<'JSON'
{"title": "Issue #5: Fix it (Needs Info)"}
JSON
run "$PARK_MR" foo 23 --lift
rc 0
called "glab mr update 23 -R git.drupalcode.org/project/foo --title Issue #5: Fix it"
never_called "Needs Info"
never_called "mr note"

OPEN_MR=loachbot-gitlab-issue/scripts/open-mr.sh
OPEN_MRS='projects/project%2Ffoo/merge_requests?source_branch=5-fix&state=opened'

mr_basics() {
    glab_is "projects/project%2Ffoo" <<'JSON'
{"id": 10}
JSON
    echo "Issue #5: Fix it" >"$FAKE/title.txt"
    printf 'Fixes it.\n\nAI-Generated: Yes\n' >"$FAKE/description.md"
}

t "open-mr creates the merge request on the fork, targeting the project"
mr_basics
glab_is "$OPEN_MRS" <<'JSON'
[]
JSON
glab_is "POST.projects/20/merge_requests" <<'JSON'
{"iid": 31}
JSON
run "$OPEN_MR" foo 20 5-fix 1.x "$FAKE/title.txt" "$FAKE/description.md"
rc 0
out_has "mr_iid=31"
out_has "created=true"
called "-X POST projects/20/merge_requests -f source_branch=5-fix -f target_branch=1.x -f target_project_id=10"

t "open-mr reuses the branch's open merge request"
mr_basics
glab_is "$OPEN_MRS" <<'JSON'
[{"iid": 30}]
JSON
run "$OPEN_MR" foo 20 5-fix 1.x "$FAKE/title.txt" "$FAKE/description.md"
rc 0
out_has "mr_iid=30"
out_has "created=false"
never_called "-X POST"

t "open-mr creates nothing when a read fails, and does not call an unconfirmed create done"
mr_basics
run "$OPEN_MR" foo 20 5-fix 1.x "$FAKE/title.txt" "$FAKE/description.md"
rc 5
never_called "-X POST"
glab_is "$OPEN_MRS" <<'JSON'
[]
JSON
rm "$FAKE/glab/projects_project_2Ffoo.json"
run "$OPEN_MR" foo 20 5-fix 1.x "$FAKE/title.txt" "$FAKE/description.md"
rc 5
never_called "-X POST"
mr_basics
run "$OPEN_MR" foo 20 5-fix 1.x "$FAKE/title.txt" "$FAKE/description.md"
rc 1
err_has "may have landed"

# ---------------------------------------------------------------------------------------
# Worktree setup, and the pushes that follow it, against real git repositories
# ---------------------------------------------------------------------------------------

SETUP_GITHUB=loachbot-github-issue/scripts/setup-github-worktree.sh

# A base clone of o/r, whose origin is a bare repository at a path ending o/r.git.
github_clone() {
    export LOACHBOT_PROJECTS_DIR="$FAKE/projects"
    BASE="$FAKE/projects/o/r"
    WT="$BASE.worktrees/issue-1"
    mkdir -p "$FAKE/remotes/o"
    git init -q --bare -b main "$FAKE/remotes/o/r.git"
    git clone -q "$FAKE/remotes/o/r.git" "$BASE" 2>/dev/null
    echo one >"$BASE/one.txt"
    git -C "$BASE" add one.txt
    git -C "$BASE" commit -q -m one
    git -C "$BASE" push -q origin HEAD:main
    gh_is repo-view <<'JSON'
{"defaultBranchRef": {"name": "main"}}
JSON
}

t "setup-github-worktree makes an issue's worktree on a new branch off the default one"
github_clone
run "$SETUP_GITHUB" o r issue 1
rc 0
[ "$OUT" = "$WT" ] || broken "stdout is not the worktree path"
err_has "default_branch=main"
[ "$(git -C "$WT" branch --show-current)" = "fix/issue-1" ] || broken "wrong branch"
[ "$(git -C "$BASE" branch --show-current)" = "main" ] || broken "moved the base clone"

t "setup-github-worktree will not delete an earlier run's unpushed commits, only pushed ones"
github_clone
run "$SETUP_GITHUB" o r issue 1
echo fix >"$WT/fix.txt"
git -C "$WT" add fix.txt
git -C "$WT" commit -q -m fix
run "$SETUP_GITHUB" o r issue 1
rc 4
err_has "1 commit(s) on no remote"
[ -f "$WT/fix.txt" ] || broken "deleted the unpushed fix"
git -C "$WT" push -q origin HEAD:refs/heads/fix/issue-1
PUSHED=$(git -C "$WT" rev-parse HEAD)
run "$SETUP_GITHUB" o r issue 1
rc 0
err_has "remote_sha=$PUSHED"
[ -f "$WT/fix.txt" ] || broken "did not resume the pushed branch"

t "setup-github-worktree keeps a leftover branch with unpushed commits and no worktree"
github_clone
git -C "$BASE" branch -q fix/issue-1 origin/main
git -C "$BASE" worktree add -q "$FAKE/scratch" fix/issue-1
git -C "$FAKE/scratch" commit -q --allow-empty -m stranded
git -C "$BASE" worktree remove --force "$FAKE/scratch"
run "$SETUP_GITHUB" o r issue 1
rc 4
[ -n "$(git -C "$BASE" branch --list fix/issue-1)" ] || broken "deleted the branch"

t "setup-github-worktree exits 5 when the clone's origin is another repository"
github_clone
git -C "$BASE" remote set-url origin "$FAKE/remotes/someone/fork.git"
run "$SETUP_GITHUB" o r issue 1
rc 5
[ ! -d "$WT" ] || broken "made a worktree anyway"

PUSH_PR=loachbot-github-pr/scripts/push-pr.sh

# A same-repository Pull Request #7 whose head is the pushed fix/issue-1 of `worktree`.
pull_request() {
    worktree
    gh_is user <<'JSON'
{"login": "me"}
JSON
    jq -n --arg oid "$(git -C "$WT" rev-parse HEAD)" '{
        isCrossRepository: false, maintainerCanModify: false, headRefName: "fix/issue-1", headRefOid: $oid,
        headRepositoryOwner: {login: "o"}, headRepository: {name: "r"}}' | gh_is pr-view-7
    echo "Address review" >"$FAKE/message.txt"
}

t "push-pr finds a same-repository head on origin, and pushes nothing when nothing changed"
pull_request
run "$PUSH_PR" o r 7 --check
rc 0
out_has "push_url=origin"
out_has "push_ref=refs/heads/fix/issue-1"
run "$PUSH_PR" o r 7 "$WT" "$FAKE/message.txt"
rc 6

t "push-pr commits what is staged and pushes it to the head"
pull_request
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
run "$PUSH_PR" o r 7 "$WT" "$FAKE/message.txt"
rc 0
out_has "pushed=$(git -C "$WT" rev-parse HEAD)"
[ "$(git -C "$BASE" ls-remote origin refs/heads/fix/issue-1 | cut -f1)" = "$(git -C "$WT" rev-parse HEAD)" ] || broken "not pushed"
[ "$(git -C "$WT" log -1 --format=%s)" = "Address review" ] || broken "wrong commit message"

t "push-pr exits 3 when the head moved, with or without a lease"
pull_request
git -C "$BASE" worktree add -q --detach "$FAKE/other" origin/fix/issue-1
echo theirs >"$FAKE/other/theirs.txt"
git -C "$FAKE/other" add theirs.txt
git -C "$FAKE/other" commit -q -m theirs
git -C "$FAKE/other" push -q origin HEAD:refs/heads/fix/issue-1
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
run "$PUSH_PR" o r 7 "$WT" "$FAKE/message.txt"
rc 3
run "$PUSH_PR" o r 7 "$WT" "$FAKE/message.txt" "$SHA_A"
rc 3
[ "$(git -C "$BASE" ls-remote origin refs/heads/fix/issue-1 | cut -f1)" = "$(git -C "$FAKE/other" rev-parse HEAD)" ] || broken "overwrote the other push"

t "push-pr exits 7 for a fork that is gone or closed to maintainers, 5 when unreadable"
pull_request
jq '.isCrossRepository = true | .headRepositoryOwner.login = "stranger"' "$FAKE/gh/pr-view-7.json" >"$FAKE/pr.json"
cp "$FAKE/pr.json" "$FAKE/gh/pr-view-7.json"
run "$PUSH_PR" o r 7 --check
rc 7
err_has "does not allow maintainer edits"
jq '.maintainerCanModify = true' "$FAKE/pr.json" | gh_is pr-view-7
run "$PUSH_PR" o r 7 --check
rc 0
out_has "push_url=https://github.com/stranger/r.git"
jq '.headRepository = null | .headRepositoryOwner = null' "$FAKE/pr.json" | gh_is pr-view-7
run "$PUSH_PR" o r 7 --check
rc 7
err_has "is gone"
rm "$FAKE/gh/pr-view-7.json"
run "$PUSH_PR" o r 7 --check
rc 5

SETUP_GITLAB=loachbot-gitlab-mr/scripts/setup-worktree.sh
PUSH_FORK=loachbot-gitlab-mr/scripts/push-fork.sh

# Project foo with a 1.x branch, and merge request !23 from branch 5-fix of its issue
# fork: two bare repositories, whose paths the API fixtures hand out as clone URLs.
drupal_mr() {
    export LOACHBOT_PROJECTS_DIR="$FAKE/projects"
    BASE="$FAKE/projects/drupalcode/foo"
    WT="$BASE.worktrees/mr-23"
    git init -q --bare -b 1.x "$FAKE/up.git"
    git clone -q "$FAKE/up.git" "$FAKE/seed" 2>/dev/null
    echo one >"$FAKE/seed/one.txt"
    git -C "$FAKE/seed" add one.txt
    git -C "$FAKE/seed" commit -q -m one
    git -C "$FAKE/seed" push -q origin HEAD:1.x
    git clone -q --bare "$FAKE/up.git" "$FAKE/fork.git"
    git -C "$FAKE/seed" checkout -q -b 5-fix
    echo fix >"$FAKE/seed/one.txt"
    git -C "$FAKE/seed" commit -q -am fix
    git -C "$FAKE/seed" push -q "$FAKE/fork.git" 5-fix
    FORK_SHA=$(git -C "$FAKE/seed" rev-parse HEAD)
    jq -n --arg url "$FAKE/up.git" '{ssh_url_to_repo: $url, default_branch: "1.x"}' | glab_is "projects/project%2Ffoo"
    jq -n --arg url "$FAKE/fork.git" '{ssh_url_to_repo: $url}' | glab_is "projects/20"
    glab_is "projects/project%2Ffoo/merge_requests/23" <<'JSON'
{"source_branch": "5-fix", "target_branch": "1.x", "source_project_id": 20}
JSON
}

t "setup-worktree clones, checks out the fork's branch and prints what a push needs"
drupal_mr
run "$SETUP_GITLAB" foo mr 23
rc 0
[ "$OUT" = "$WT" ] || broken "stdout is not the worktree path"
err_has "remote=fork-mr-23"
err_has "fork_branch=5-fix"
err_has "target_branch=1.x"
err_has "remote_sha=$FORK_SHA"
[ "$(cat "$WT/one.txt")" = fix ] || broken "not on the fork's branch"

t "setup-worktree will not delete an earlier run's unpushed commits"
drupal_mr
run "$SETUP_GITLAB" foo mr 23
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
git -C "$WT" commit -q -m more
run "$SETUP_GITLAB" foo mr 23
rc 4
err_has "1 commit(s) on no remote"
[ -f "$WT/more.txt" ] || broken "deleted the unpushed commit"

t "setup-worktree aborts a conflicting rebase with exit 3, and a later run starts clean"
drupal_mr
git -C "$FAKE/seed" checkout -q 1.x
echo theirs >"$FAKE/seed/one.txt"
git -C "$FAKE/seed" commit -q -am theirs
git -C "$FAKE/seed" push -q origin HEAD:1.x
run "$SETUP_GITLAB" foo mr 23
rc 3
[ "$(git -C "$WT" rev-parse HEAD)" = "$FORK_SHA" ] || broken "left the worktree mid-rebase"
run "$SETUP_GITLAB" foo mr 23
rc 3

t "setup-worktree exits 7 when the branch lives in the project itself"
drupal_mr
jq -n --arg url "$FAKE/up.git" '{ssh_url_to_repo: $url}' | glab_is "projects/20"
run "$SETUP_GITLAB" foo mr 23
rc 7
[ ! -d "$BASE" ] || broken "cloned anyway"

t "push-fork pushes to the fork under a lease, and refuses a stale one or upstream"
drupal_mr
run "$SETUP_GITLAB" foo mr 23
echo more >"$WT/more.txt"
git -C "$WT" add more.txt
git -C "$WT" commit -q -m more
run "$PUSH_FORK" "$WT" upstream 5-fix "$FORK_SHA"
rc 7
run "$PUSH_FORK" "$WT" fork-mr-23 5-fix "$SHA_A"
rc 3
run "$PUSH_FORK" "$WT" fork-mr-23 5-fix
rc 3
[ "$(git -C "$FAKE/fork.git" rev-parse 5-fix)" = "$FORK_SHA" ] || broken "pushed without the lease"
run "$PUSH_FORK" "$WT" fork-mr-23 5-fix "$FORK_SHA"
rc 0
out_has "pushed=$(git -C "$WT" rev-parse HEAD)"
[ "$(git -C "$FAKE/fork.git" rev-parse 5-fix)" = "$(git -C "$WT" rev-parse HEAD)" ] || broken "not pushed"

# ---------------------------------------------------------------------------------------
# The run log: log-run.sh, recent-runs.sh
# ---------------------------------------------------------------------------------------

LOG_RUN=loachbot-github-issue/scripts/log-run.sh
RECENT=loachbot-status/scripts/recent-runs.sh

t "log-run appends one flattened line per run, and recent-runs prints them newest first"
export LOACHBOT_PROJECTS_DIR="$FAKE/projects"
run "$RECENT"
rc 6
printf 'Review the PR\nthen\tmerge\n' >"$FAKE/note"
bash "$ROOT/skills/$LOG_RUN" loachbot-github-issue 'done' https://x/1 <"$FAKE/note" >/dev/null 2>&1 || broken "log-run failed"
# shellcheck disable=SC2016  # the backticks and the dollar are the note, kept literal
bash "$ROOT/skills/$LOG_RUN" loachbot-github-pr parked https://x/2 <<<'Answer `which` $branch' >/dev/null 2>&1 || broken "log-run failed"
[ "$(wc -l <"$FAKE/projects/.loachbot/runs.tsv")" -eq 2 ] || broken "not two lines"
run "$RECENT"
rc 0
# shellcheck disable=SC2016
line_has 1 'loachbot-github-pr	parked	https://x/2	Answer `which` $branch'
line_has 2 "loachbot-github-issue	done	https://x/1	Review the PR then merge"
run "$RECENT" 1
rc 0
out_lacks "https://x/1"

t "log-run never fails a run over a log it cannot write, but refuses an unknown outcome"
export LOACHBOT_PROJECTS_DIR="$FAKE/file"
: >"$FAKE/file"
run "$LOG_RUN" loachbot-github-issue stopped https://x/1 </dev/null
rc 0
err_has "could not write"
run "$LOG_RUN" loachbot-github-issue finished https://x/1 </dev/null
rc 64

# ---------------------------------------------------------------------------------------
# Triage: github-untriaged.sh, gitlab-untriaged.sh
# ---------------------------------------------------------------------------------------

t "github-untriaged lists strangers' unassigned issues, not yours, PRs or ones passed over"
gh_is user <<'JSON'
{"login": "me"}
JSON
gh_is search/issues <<'JSON'
{"total_count": 45, "items": [
 {"number": 1, "title": "Crash on start", "html_url": "https://x/1", "comments": 2, "created_at": "2026-03-01T00:00:00Z",
  "user": {"login": "ann"}, "assignees": [], "repository_url": "https://api.github.com/repos/o/r"},
 {"number": 2, "title": "Mine", "html_url": "https://x/2", "comments": 0, "created_at": "2026-03-02T00:00:00Z",
  "user": {"login": "me"}, "assignees": [], "repository_url": "https://api.github.com/repos/o/r"},
 {"number": 3, "title": "A PR", "html_url": "https://x/3", "comments": 0, "created_at": "2026-03-03T00:00:00Z",
  "user": {"login": "ann"}, "assignees": [], "pull_request": {}, "repository_url": "https://api.github.com/repos/o/r"},
 {"number": 4, "title": "Taken", "html_url": "https://x/4", "comments": 0, "created_at": "2026-03-04T00:00:00Z",
  "user": {"login": "ann"}, "assignees": [{"login": "me"}], "repository_url": "https://api.github.com/repos/o/r"},
 {"number": 5, "title": "Seen", "html_url": "https://x/5", "comments": 0, "created_at": "2026-03-05T00:00:00Z",
  "user": {"login": "bob"}, "assignees": [], "repository_url": "https://api.github.com/repos/O/R"}]}
JSON
run loachbot-triage/scripts/github-untriaged.sh "o/r#5"
rc 0
[ "$OUT" = "o/r#1	ann	2026-03-01	2	https://x/1	Crash on start" ] || broken "wrong list"
err_has "showing the newest 30 of 45"
called "is:issue is:open no:assignee archived:false -author:me -commenter:me user:me"

t "github-untriaged exits 6 on an empty search and 5 on a failed one"
gh_is user <<'JSON'
{"login": "me"}
JSON
run loachbot-triage/scripts/github-untriaged.sh o/r
rc 5
gh_is search/issues <<'JSON'
{"total_count": 0, "items": []}
JSON
run loachbot-triage/scripts/github-untriaged.sh o/r
rc 6
called "repo:o/r"

UNTRIAGED='issues?state=opened&assignee_id=None&order_by=created_at&sort=desc&per_page=20'

t "gitlab-untriaged leaves out issues with a state label, your own, and unreadable queues"
gitlab_user
glab_is 'projects?membership=true&min_access_level=40&simple=true&archived=false&per_page=100' <<'JSON'
[{"path_with_namespace": "project/foo"}, {"path_with_namespace": "project/core_like"},
 {"path_with_namespace": "issue/foo-123"}]
JSON
glab_is "projects/project%2Ffoo/$UNTRIAGED" <<'JSON'
[{"title": "New report", "web_url": "https://g/1", "labels": ["category::bug"], "user_notes_count": 3,
  "created_at": "2026-03-01T00:00:00Z", "author": {"username": "ann"}, "references": {"full": "project/foo#1"}},
 {"title": "Accepted", "web_url": "https://g/2", "labels": ["state::accepted"], "user_notes_count": 0,
  "created_at": "2026-03-02T00:00:00Z", "author": {"username": "ann"}, "references": {"full": "project/foo#2"}},
 {"title": "Mine", "web_url": "https://g/3", "labels": [], "user_notes_count": 0,
  "created_at": "2026-03-03T00:00:00Z", "author": {"username": "me"}, "references": {"full": "project/foo#3"}},
 {"title": "Seen", "web_url": "https://g/4", "labels": [], "user_notes_count": 0,
  "created_at": "2026-03-04T00:00:00Z", "author": {"username": "bob"}, "references": {"full": "project/foo#4"}}]
JSON
run loachbot-triage/scripts/gitlab-untriaged.sh "foo#4"
rc 0
[ "$OUT" = "project/foo#1	ann	2026-03-01	3	https://g/1	New report" ] || broken "wrong list"
err_has "skipped project/core_like: its queue could not be read here"
never_called "issue_2Ffoo-123"

t "gitlab-untriaged exits 5 when no queue can be read, 6 when you maintain nothing"
gitlab_user
run loachbot-triage/scripts/gitlab-untriaged.sh foo
rc 5
glab_is 'projects?membership=true&min_access_level=40&simple=true&archived=false&per_page=100' <<'JSON'
[]
JSON
run loachbot-triage/scripts/gitlab-untriaged.sh
rc 6
err_has "name one"

# ---------------------------------------------------------------------------------------
# drupal.org: ensure-fork.sh
# ---------------------------------------------------------------------------------------

ENSURE_FORK=loachbot-gitlab-issue/scripts/ensure-fork.sh
FORK='projects/issue%2Fmod-123'
export LOACHBOT_FORK_POLL=0 LOACHBOT_FORK_MAX_POLLS=2

# glab_from <n> <endpoint>: a fixture served from the nth request for it onward, for
# what only exists once it was asked for.
glab_from() { cat >"$FAKE/glab/$(key "$2").$1.json"; }

fork_basics() {
    glab_is user <<'JSON'
{"id": 42, "username": "me"}
JSON
    glab_is "projects/project%2Fmod/issues/123" <<'JSON'
{"iid": 123}
JSON
}

fork_imported() {
    glab_is projects/555 <<'JSON'
{"id": 555, "import_status": "finished", "ssh_url_to_repo": "git@git.drupal.org:issue/mod-123.git"}
JSON
}

fork_branch() {
    glab_is projects/555/repository/branches/123-issue-branch <<'JSON'
{"name": "123-issue-branch"}
JSON
}

t "ensure-fork returns an existing fork you can push to, posting nothing and awaiting no branch"
fork_basics
fork_imported
glab_is "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555/members/all/42 <<'JSON'
{"access_level": 30}
JSON
run "$ENSURE_FORK" mod 123
rc 0
out_has '"fork_path":"issue/mod-123"'
out_has '"fork_id":555'
out_has '"fork_ssh_url":"git@git.drupal.org:issue/mod-123.git"'
out_has '"created":false'
out_has '"access_via":"existing"'
never_called "issue note"
never_called "repository/branches"

t "ensure-fork exits 5 and posts nothing when the user or the issue cannot be read"
run "$ENSURE_FORK" mod 123
rc 5
err_has "cannot read the authenticated user"
glab_is user <<'JSON'
{"id": 42}
JSON
run "$ENSURE_FORK" mod 123
rc 5
err_has "cannot read issue #123"
never_called "issue note"

t "ensure-fork exits 5, not a fork request, when an existing fork never finishes importing"
fork_basics
glab_is "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555 <<'JSON'
{"id": 555, "import_status": "started", "ssh_url_to_repo": "git@git.drupal.org:issue/mod-123.git"}
JSON
run "$ENSURE_FORK" mod 123
rc 5
err_has "never finished importing"
never_called "issue note"

t "ensure-fork reads a missing fork a second time, so one dropped read posts no /do:fork"
fork_basics
fork_imported
glab_from 2 "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555/members/all/42 <<'JSON'
{"access_level": 40}
JSON
run "$ENSURE_FORK" mod 123
rc 0
out_has '"created":false'
never_called "issue note"

t "ensure-fork posts /do:fork once, then exits 6 when drupalbot never creates the fork"
fork_basics
run "$ENSURE_FORK" mod 123
rc 6
err_has "did not create issue/mod-123"
called "glab issue note 123 -R git.drupalcode.org/project/mod -m /do:fork"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"
[ "$(sed '/issue note/q' "$FAKE/calls" | grep -c "$FORK")" -eq 2 ] || broken "asked before a second read"
never_called "/do:access"

t "ensure-fork asks for the fork, then for access, each once, and reports both"
fork_basics
fork_imported
fork_branch
glab_from 3 "$FORK" <<'JSON'
{"id": 555}
JSON
glab_from 2 projects/555/members/all/42 <<'JSON'
{"access_level": 30}
JSON
run "$ENSURE_FORK" mod 123
rc 0
out_has '"fork_id":555'
out_has '"created":true'
out_has '"access_via":"comment"'
[ "$(grep -c -- '-m /do:fork' "$FAKE/calls")" -eq 1 ] || broken "/do:fork not posted exactly once"
[ "$(grep -c -- '-m /do:access' "$FAKE/calls")" -eq 1 ] || broken "/do:access not posted exactly once"
[ "$(grep -n -m1 -- '-m /do:fork' "$FAKE/calls" | cut -d: -f1)" -lt \
    "$(grep -n -m1 -- '-m /do:access' "$FAKE/calls" | cut -d: -f1)" ] || broken "asked for access before the fork"

t "ensure-fork exits 6 when the fork it asked for never gets its issue branch"
fork_basics
fork_imported
glab_from 3 "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555/members/all/42 <<'JSON'
{"access_level": 30}
JSON
run "$ENSURE_FORK" mod 123
rc 6
called "projects/555/repository/branches/123-issue-branch"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"
never_called "/do:access"

t "ensure-fork exits 6, not 5, when the fork it asked for never finishes importing"
fork_basics
fork_branch
glab_from 3 "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555 <<'JSON'
{"id": 555, "import_status": "scheduled", "ssh_url_to_repo": "git@git.drupal.org:issue/mod-123.git"}
JSON
run "$ENSURE_FORK" mod 123
rc 6
err_has "never finished importing"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"

t "ensure-fork posts /do:access once, then exits 6 when push access never arrives"
fork_basics
fork_imported
glab_is "$FORK" <<'JSON'
{"id": 555}
JSON
glab_is projects/555/members/all/42 <<'JSON'
{"access_level": 20}
JSON
run "$ENSURE_FORK" mod 123
rc 6
err_has "never arrived (access level 20)"
called "glab issue note 123 -R git.drupalcode.org/project/mod -m /do:access"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"
never_called "/do:fork"

t "ensure-fork exits 6 without posting again when posting /do:fork fails"
fork_basics
: >"$FAKE/glab/issue.fail"
run "$ENSURE_FORK" mod 123
rc 6
err_has "may still have landed"
[ "$(grep -c 'issue note' "$FAKE/calls")" -eq 1 ] || broken "posted more than once"

t "ensure-fork refuses a wait it cannot count, before reading or posting anything"
fork_basics
LOACHBOT_FORK_MAX_POLLS=0 run "$ENSURE_FORK" mod 123
rc 64
LOACHBOT_FORK_POLL=31 run "$ENSURE_FORK" mod 123
rc 64
run "$ENSURE_FORK" mod abc
rc 64
[ ! -s "$FAKE/calls" ] || broken "called glab"

# ---------------------------------------------------------------------------------------
# drupal.org: wait-for-pipeline.sh, and the compare-to-target.sh it runs on a failure
# ---------------------------------------------------------------------------------------

WAIT_PIPELINE=loachbot-gitlab-issue/scripts/wait-for-pipeline.sh
COMPARE=loachbot-gitlab-issue/scripts/compare-to-target.sh
PIPELINE_MR='projects/project%2Fmod/merge_requests/7'
TARGET_PIPELINES='projects/project%2Fmod/pipelines?ref=1.x&scope=finished&per_page=20'
export LOACHBOT_PIPELINE_SETTLE=0 LOACHBOT_PIPELINE_POLL=0 LOACHBOT_PIPELINE_PROBES=2
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# pipeline_mr <status> [pipeline-sha]: merge request !7 into 1.x, whose pipeline 9 ran
# in project 77 and triggered nothing.
pipeline_mr() {
    glab_is "$PIPELINE_MR" <<JSON
{"iid": 7, "target_branch": "1.x", "source_project_id": 66,
 "head_pipeline": {"id": 9, "sha": "${2:-$SHA_A}", "project_id": 77, "status": "$1"}}
JSON
    glab_is projects/77/pipelines/9 <<JSON
{"id": 9, "status": "$1"}
JSON
    glab_is "projects/77/pipelines/9/bridges?per_page=100" <<'JSON'
[]
JSON
}

# The fixtures below take their JSON, or a log, on stdin.
mr_jobs() { glab_is "projects/77/pipelines/9/jobs?per_page=100"; }
target_jobs() { glab_is "projects/project%2Fmod/pipelines/5/jobs?per_page=100"; }
job_log() { glab_is "projects/$1/jobs/$2/trace"; }

# 1.x's newest pipeline was canceled, so the one before it, 5, is the comparison.
target_pipeline() {
    glab_is "$TARGET_PIPELINES" <<'JSON'
[{"id": 6, "status": "canceled"}, {"id": 5, "status": "failed"}, {"id": 4, "status": "success"}]
JSON
    glab_is "projects/project%2Fmod/pipelines/5/bridges?per_page=100" <<'JSON'
[]
JSON
}

# phpstan is red on the merge request and on 1.x, with logs that differ only in numbers,
# timestamps and runner chatter.
red_on_both() {
    pipeline_mr failed
    mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false},
 {"id": 11, "name": "phpstan", "status": "failed", "allow_failure": true}]
JSON
    target_pipeline
    target_jobs <<'JSON'
[{"id": 20, "name": "phpunit", "status": "success", "allow_failure": false},
 {"id": 21, "name": "phpstan", "status": "failed", "allow_failure": true}]
JSON
    job_log 77 11 <<'LOG'
2026-01-05T10:00:00.000000Z 00O Running on runner-abc123
2026-01-05T10:00:01.000000Z 00O Line 12: Call to undefined method.
2026-01-05T10:00:02.000000Z 00O Found 3 errors in 0.52s
LOG
    job_log "project%2Fmod" 21 <<'LOG'
Running on runner-zzz
Line 40: Call to undefined method.
Found 3 errors in 1.10s
LOG
}

# cspell is red and forgiven behind a green pipeline, and passes on 1.x.
red_here_only() {
    pipeline_mr success
    mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false},
 {"id": 12, "name": "cspell", "status": "failed", "allow_failure": true}]
JSON
    target_pipeline
    target_jobs <<'JSON'
[{"id": 22, "name": "cspell", "status": "success", "allow_failure": true}]
JSON
}

t "wait-for-pipeline exits 0 when every job passed, judging a retried job by its last attempt"
pipeline_mr success
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "failed", "allow_failure": false},
 {"id": 13, "name": "phpunit", "status": "success", "allow_failure": false},
 {"id": 11, "name": "phpcs", "status": "success", "allow_failure": true}]
JSON
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 0
out_has "pipeline 9 in project 77 reports success"
out_has "phpunit: success"
out_lacks "failing jobs"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = "report: The pipeline is green." ] || broken "last line is not the report"
never_called "scope=finished"

t "wait-for-pipeline believes no CI only after several probes, and never for a pushed commit"
glab_is "$PIPELINE_MR" <<'JSON'
{"iid": 7, "target_branch": "1.x", "source_project_id": 66, "head_pipeline": null}
JSON
run "$WAIT_PIPELINE" mod 7
rc 0
out_has "treating the project as having no CI"
out_has "report: The project has no CI, so nothing has verified this."
[ "$(grep -c "$PIPELINE_MR" "$FAKE/calls")" -eq 2 ] || broken "did not probe twice"
LOACHBOT_PIPELINE_TIMEOUT=0 run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 8
err_has "though it configures CI"

t "wait-for-pipeline asks the local git whether a commit with no pipeline configures CI"
glab_is "$PIPELINE_MR" <<'JSON'
{"iid": 7, "target_branch": "1.x", "source_project_id": 66, "head_pipeline": null}
JSON
git init -q -b main "$FAKE/repo"
git -C "$FAKE/repo" commit -q --allow-empty -m "no ci"
NO_CI=$(git -C "$FAKE/repo" rev-parse HEAD)
echo "include: []" >"$FAKE/repo/.gitlab-ci.yml"
git -C "$FAKE/repo" add .gitlab-ci.yml
git -C "$FAKE/repo" commit -q -m "ci"
WITH_CI=$(git -C "$FAKE/repo" rev-parse HEAD)
cd "$FAKE/repo" || exit 1
LOACHBOT_PIPELINE_TIMEOUT=0 run "$WAIT_PIPELINE" mod 7 "$NO_CI"
rc 0
out_has "treating the project as having no CI"
LOACHBOT_PIPELINE_TIMEOUT=0 run "$WAIT_PIPELINE" mod 7 "$(git rev-parse --short "$WITH_CI")"
rc 8
err_has "for $WITH_CI"
cd "$ROOT" || exit 1

t "wait-for-pipeline exits 8 while the merge request still shows the previous commit's pipeline"
pipeline_mr success "$SHA_B"
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
LOACHBOT_PIPELINE_TIMEOUT=0 run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 8
err_has "still points at pipeline 9"
never_called "pipelines/9/jobs"

t "wait-for-pipeline takes a merged-results pipeline whose merge commit has the head as a parent"
pipeline_mr success "$SHA_B"
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
glab_is "projects/77/repository/commits/$SHA_B" <<JSON
{"id": "$SHA_B", "parent_ids": ["cccccccccccccccccccccccccccccccccccccccc", "$SHA_A"]}
JSON
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 0
out_has "phpunit: success"

t "wait-for-pipeline exits 8 when the pipeline is still running as the time runs out"
pipeline_mr running
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "running", "allow_failure": false}]
JSON
LOACHBOT_PIPELINE_TIMEOUT=0 run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 8
err_has "still running"
never_called "pipelines/9/jobs"

t "wait-for-pipeline exits 7 when the merge request, the pipeline or its jobs cannot be read"
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 7
err_has "cannot read merge request !7"
pipeline_mr success
rm "$FAKE/glab/projects_77_pipelines_9.json"
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 7
err_has "cannot read pipeline 9 in project 77"
pipeline_mr success
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 7
err_has "cannot read the jobs of pipeline 9"

t "wait-for-pipeline exits 7 for a pipeline blocked on a manual job with nothing failed"
pipeline_mr manual
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false},
 {"id": 14, "name": "deploy", "status": "manual", "allow_failure": false}]
JSON
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 7
err_has "not passing"
never_called "scope=finished"

t "wait-for-pipeline exits 1 for a forgiven job, red behind a green pipeline, that 1.x passes"
red_here_only
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 1
out_has "pipeline 9 in project 77 reports success"
out_has "cspell: failed (allow_failure) job=12"
out_has "new:"
out_has "cspell job=12 project=77 (passes on 1.x)"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = "report: The pipeline has new failures: cspell." ] || broken "last line is not the report"

t "wait-for-pipeline exits 2 when the only failure is one 1.x already has, log for log"
red_on_both
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 2
out_has "phpstan: failed (allow_failure) job=11"
out_has "pre-existing (also failing on 1.x):"
out_lacks "new:"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = "report: The pipeline is green except phpstan, which also fail on 1.x." ] || broken "last line is not the report"

t "wait-for-pipeline skips the log diffs once its ceiling is spent, proving no failure old"
red_on_both
LOACHBOT_PIPELINE_CEILING=0 run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 1
out_has "out of time to compare logs"
out_has "new:"
never_called "/trace"

t "wait-for-pipeline counts every failure as new when 1.x gives it nothing to compare with"
red_here_only
rm "$FAKE/glab/$(key "$TARGET_PIPELINES").json"
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 1
out_has "no finished pipeline on 1.x"
out_has "cspell job=12 project=77"
red_here_only
rm "$FAKE/glab/projects_project_2Fmod_pipelines_5_jobs_per_page_100.json"
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 1
out_has "could not compare with the target branch; every failure counts"
out_has "cspell: failed (allow_failure) job=12"

t "wait-for-pipeline reports a red job in the pipeline a green bridge triggered"
pipeline_mr success
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
glab_is "projects/77/pipelines/9/bridges?per_page=100" <<'JSON'
[{"id": 30, "name": "downstream", "status": "success", "allow_failure": false,
  "downstream_pipeline": {"id": 90, "project_id": 88}}]
JSON
glab_is "projects/88/pipelines/90/jobs?per_page=100" <<'JSON'
[{"id": 31, "name": "nightwatch", "status": "failed", "allow_failure": false}]
JSON
run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 1
out_has "downstream/nightwatch: failed job=31 project=88"
out_has "new:"

t "wait-for-pipeline refuses an empty head SHA or a wait it cannot count, reading nothing"
pipeline_mr success
run "$WAIT_PIPELINE" mod 7 ""
rc 64
LOACHBOT_PIPELINE_POLL=soon run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 64
LOACHBOT_PIPELINE_PROBES=0 run "$WAIT_PIPELINE" mod 7 "$SHA_A"
rc 64
[ ! -s "$FAKE/calls" ] || broken "called glab"

t "compare-to-target exits 0 with nothing failing, without reading the target branch"
pipeline_mr success
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "failed", "allow_failure": false},
 {"id": 13, "name": "phpunit", "status": "success", "allow_failure": false}]
JSON
run "$COMPARE" mod 7
rc 0
out_has "nothing is failing"
never_called "scope=finished"

t "compare-to-target exits 0 for a job red on both whose logs differ only in numbers and chatter"
red_on_both
run "$COMPARE" mod 7
rc 0
out_has "merge request pipeline 9 (project 77) against 1.x pipeline 5"
out_has "pre-existing (also failing on 1.x):"
out_has "phpstan job=11 (1.x job=21)"
out_lacks "new:"

t "compare-to-target exits 1 with the extra log lines of a job red on both, up to the cap"
red_on_both
job_log 77 11 <<'LOG'
Line 12: Call to undefined method.
Line 50: Unknown class Foo.
Line 51: Unknown class Bar.
Found 5 errors in 0.52s
LOG
LOACHBOT_COMPARE_MAX_LINES=1 run "$COMPARE" mod 7
rc 1
out_has "phpstan job=11 (1.x job=21)"
out_has "phpstan job=11: 2 line(s) not in 1.x's log"
out_has "    + Line N: Unknown class Bar."
out_lacks "Unknown class Foo"

t "compare-to-target exits 1 for a job that passes on the target, reading no log for it"
red_here_only
run "$COMPARE" mod 7
rc 1
out_has "cspell job=12 project=77 (passes on 1.x)"
out_lacks "pre-existing (also"
never_called "/trace"

t "compare-to-target lists a job red on both as new when a log is unreadable or time is up"
red_on_both
rm "$FAKE/glab/projects_project_2Fmod_jobs_21_trace.json"
run "$COMPARE" mod 7
rc 1
out_has "phpstan job=11 project=77: also fails on 1.x (job=21), but a log is unreadable"
out_lacks "pre-existing (also"
red_on_both
: >"$FAKE/calls"
LOACHBOT_COMPARE_BUDGET=0 run "$COMPARE" mod 7
rc 1
out_has "phpstan job=11 project=77: also fails on 1.x (job=21), but out of time to compare logs"
never_called "/trace"

t "compare-to-target exits 6 with every failure as new when 1.x has no pipeline that ran"
red_on_both
glab_is "$TARGET_PIPELINES" <<'JSON'
[{"id": 6, "status": "canceled"}, {"id": 3, "status": "skipped"}]
JSON
run "$COMPARE" mod 7
rc 6
out_has "no finished pipeline on 1.x"
out_has "new:"
out_has "phpstan job=11 project=77"
never_called "pipelines/5/jobs"

t "compare-to-target exits 7 when the merge request, its pipeline or either job list is unreadable"
run "$COMPARE" mod 7
rc 7
err_has "cannot read merge request !7"
glab_is "$PIPELINE_MR" <<'JSON'
{"iid": 7, "target_branch": "1.x", "source_project_id": 66, "head_pipeline": null}
JSON
run "$COMPARE" mod 7
rc 7
err_has "has no pipeline to compare"
pipeline_mr failed
run "$COMPARE" mod 7
rc 7
err_has "cannot read the jobs of pipeline 9"
red_on_both
rm "$FAKE/glab/projects_project_2Fmod_pipelines_5_jobs_per_page_100.json"
run "$COMPARE" mod 7
rc 7
err_has "cannot read the jobs of pipeline 5 on 1.x"

t "compare-to-target exits 7 for a pipeline that is not a success yet has no failed job"
pipeline_mr running
mr_jobs <<'JSON'
[{"id": 10, "name": "phpunit", "status": "running", "allow_failure": false}]
JSON
run "$COMPARE" mod 7
rc 7
err_has "pipeline 9 is running, yet no job in it failed"
never_called "scope=finished"

# ---------------------------------------------------------------------------------------
# drupal.org review: post-inline-comment.sh
# ---------------------------------------------------------------------------------------

INLINE=loachbot-gitlab-review/scripts/post-inline-comment.sh
REVIEW_MR='projects/project%2Fmod/merge_requests/7'

# Merge request !7 at head SHA_A, and a comment that the shell or `glab -F` would mangle.
review_mr() {
    glab_is "$REVIEW_MR" <<JSON
{"iid": 7, "diff_refs": {"base_sha": "$SHA_B", "start_sha": "$SHA_B", "head_sha": "$SHA_A"}}
JSON
    # shellcheck disable=SC2016  # the backticks and the $ are literal: that is the test
    printf '%s\n' '@maintainer `$title` is never escaped.' >"$FAKE/body.md"
}

t "post-inline-comment posts the body verbatim with a real JSON position, and prints the thread"
review_mr
glab_is "POST.$REVIEW_MR/discussions" <<'JSON'
{"id": "d1e2f3", "notes": [{"id": 1, "type": "DiffNote"}]}
JSON
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md"
rc 0
[ "$OUT" = d1e2f3 ] || broken "stdout is not the discussion id alone"
called "api --hostname git.drupalcode.org --method POST -H Content-Type: application/json --input - $REVIEW_MR/discussions"
# shellcheck disable=SC2016  # the backticks and the $ are literal: that is the test
called '{"body":"@maintainer `$title` is never escaped.\n","position":{'
called "\"base_sha\":\"$SHA_B\",\"start_sha\":\"$SHA_B\",\"head_sha\":\"$SHA_A\",\"position_type\":\"text\""
called '"new_path":"src/Foo.php","old_path":"src/Foo.php","new_line":12}}'
never_called "old_line"
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md" 10
rc 0
called '"new_line":12,"old_line":10}}'

t "post-inline-comment exits 3 and posts nothing when the head moved since the review read it"
review_mr
run "$INLINE" mod 7 "$SHA_B" src/Foo.php 12 "$FAKE/body.md"
rc 3
err_has "nothing posted"
never_called "POST"

t "post-inline-comment exits 5 and posts nothing when the merge request cannot be read"
review_mr
rm "$FAKE/glab/$(key "$REVIEW_MR").json"
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md"
rc 5
glab_is "$REVIEW_MR" <<'JSON'
{"iid": 7, "diff_refs": null}
JSON
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md"
rc 5
err_has "cannot read merge request !7"
never_called "POST"

t "post-inline-comment exits 1 when GitLab rejects the position, and does not try again"
review_mr
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md"
rc 1
err_has "GitLab rejected the inline position for src/Foo.php:12"
[ -z "$OUT" ] || broken "printed a discussion id"
[ "$(grep -c -- '--method POST' "$FAKE/calls")" -eq 1 ] || broken "did not post exactly once"

t "post-inline-comment exits 1 when the thread came back without a position on the diff"
review_mr
glab_is "POST.$REVIEW_MR/discussions" <<'JSON'
{"id": "d1e2f3", "notes": [{"id": 1, "type": "DiscussionNote"}]}
JSON
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md"
rc 1
err_has "created without a position"
[ -z "$OUT" ] || broken "printed a discussion id"

t "post-inline-comment refuses a bad line, a short SHA or a missing body before calling anything"
review_mr
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 0 "$FAKE/body.md"
rc 64
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/body.md" ten
rc 64
run "$INLINE" mod 7 aaaaaaa src/Foo.php 12 "$FAKE/body.md"
rc 64
run "$INLINE" mod 7 "$SHA_A" src/Foo.php 12 "$FAKE/missing.md"
rc 64
[ ! -s "$FAKE/calls" ] || broken "called glab"

# ---------------------------------------------------------------------------------------
# drupal.org review: resolve-threads.sh
# ---------------------------------------------------------------------------------------

RESOLVE=loachbot-gitlab-review/scripts/resolve-threads.sh

resolve_basics() {
    glab_is "$REVIEW_MR" <<'JSON'
{"iid": 7}
JSON
    glab_is user <<'JSON'
{"id": 42, "username": "me"}
JSON
}

# thread <id> [reply] [resolve]: an open thread the reviewer started, read from stdin
# when given there, which accepts a reply and a resolve unless told "no".
thread() {
    glab_is "$REVIEW_MR/discussions/$1" <<'JSON'
{"id": "x", "notes": [{"author": {"username": "reviewer"}, "body": "Rename this.", "resolvable": true, "resolved": false}]}
JSON
    [ "${2:-yes}" = no ] || echo '{"id": 2}' | glab_is "POST.$REVIEW_MR/discussions/$1/notes"
    [ "${3:-yes}" = no ] || echo '{"id": "x"}' | glab_is "PUT.$REVIEW_MR/discussions/$1"
}

t "resolve-threads replies with the commit, then resolves, and skips a thread already resolved"
resolve_basics
thread t1
glab_is "$REVIEW_MR/discussions/t2" <<'JSON'
{"id": "t2", "notes": [{"author": {"username": "reviewer"}, "body": "Typo.", "resolvable": true, "resolved": true}]}
JSON
run "$RESOLVE" mod 7 abc1234 t1 t2
rc 0
out_has "t1: resolved"
out_has "t2: already resolved"
called "-X POST $REVIEW_MR/discussions/t1/notes -f body=Resolved in abc1234."
called "-X PUT $REVIEW_MR/discussions/t1 -f resolved=true"
[ "$(grep -n -m1 -- '-X POST' "$FAKE/calls" | cut -d: -f1)" -lt \
    "$(grep -n -m1 -- '-X PUT' "$FAKE/calls" | cut -d: -f1)" ] || broken "resolved before replying"
never_called "discussions/t2/notes"
never_called "-X PUT $REVIEW_MR/discussions/t2"

t "resolve-threads does not reply twice after a run that replied but could not resolve"
resolve_basics
thread t1
glab_is "$REVIEW_MR/discussions/t1" <<'JSON'
{"id": "t1", "notes": [
  {"author": {"username": "reviewer"}, "body": "Rename this.", "resolvable": true, "resolved": false},
  {"author": {"username": "me"}, "body": "Resolved in abc1234.", "resolvable": true, "resolved": false}]}
JSON
run "$RESOLVE" mod 7 abc1234 t1
rc 0
out_has "t1: already replied; resolving"
out_has "t1: resolved"
never_called "-X POST"
called "-X PUT $REVIEW_MR/discussions/t1 -f resolved=true"

t "resolve-threads sends anything but a commit SHA as the reply, verbatim"
resolve_basics
thread t1
run "$RESOLVE" mod 7 "@reviewer: moved to a follow-up, see the summary" t1
rc 0
called "-X POST $REVIEW_MR/discussions/t1/notes -f body=@reviewer: moved to a follow-up, see the summary"
never_called "Resolved in"

t "resolve-threads exits 1 naming what is not a resolvable thread, and still resolves the rest"
resolve_basics
thread t3
glab_is "$REVIEW_MR/discussions/t2" <<'JSON'
{"id": "t2", "notes": [{"author": {"username": "reviewer"}, "body": "A plain comment.", "resolvable": false}]}
JSON
run "$RESOLVE" mod 7 abc1234 t1 t2 t3
rc 1
err_has "t1: not a resolvable thread on !7"
err_has "t2: not a resolvable thread on !7"
out_has "t3: resolved"
never_called "discussions/t1/notes"
never_called "discussions/t2/notes"
never_called "-X PUT $REVIEW_MR/discussions/t2"

t "resolve-threads never resolves a thread whose reply failed, and says when only the resolve did"
resolve_basics
thread t1 no
thread t2 yes no
run "$RESOLVE" mod 7 abc1234 t1 t2
rc 1
err_has "t1: reply failed"
never_called "-X PUT $REVIEW_MR/discussions/t1"
err_has "t2: replied, but could not resolve it"
out_lacks "resolved"

t "resolve-threads exits 5 and writes nothing when the merge request or the user cannot be read"
thread t1
run "$RESOLVE" mod 7 abc1234 t1
rc 5
err_has "cannot read merge request !7"
glab_is "$REVIEW_MR" <<'JSON'
{"iid": 7}
JSON
run "$RESOLVE" mod 7 abc1234 t1
rc 5
err_has "cannot read the authenticated user"
never_called "-X POST"
never_called "-X PUT"

# ---------------------------------------------------------------------------------------
# GitLab: file-plan.sh
# ---------------------------------------------------------------------------------------
FILE_PLAN=loachbot-gitlab-planner/scripts/file-plan.sh
PLAN_ISSUES='POST.projects/project%2Ffoo/issues'

plan_basics() {
    glab_is "projects/project%2Ffoo" <<'JSON'
{"id": 10, "path_with_namespace": "project/foo", "issues_enabled": true, "web_url": "https://git.example/project/foo"}
JSON
    glab_is "projects/project%2Ffoo/labels?per_page=100" <<'JSON'
[{"name": "category::bug"}, {"name": "priority::normal"}]
JSON
    mkdir -p "$FAKE/plan"
    echo "First" >"$FAKE/plan/1.title"
    printf 'One.\n\nAI-Generated: Yes\n' >"$FAKE/plan/1.md"
    printf 'category::bug\npriority::normal\n' >"$FAKE/plan/1.labels"
    echo "Second" >"$FAKE/plan/2.title"
    printf 'Two.\n\nBlocked by item 1\n' >"$FAKE/plan/2.md"
    printf 'category::bug\nstate::active\ncategory::bugs\n' >"$FAKE/plan/2.labels"
}

t "file-plan files in plan order, numbers the blockers, and notes dropped labels in reverse"
plan_basics
glab_is "$PLAN_ISSUES.1" <<'JSON'
{"iid": 11, "web_url": "https://git.example/project/foo/-/issues/11", "labels": []}
JSON
glab_is "$PLAN_ISSUES.2" <<'JSON'
{"iid": 12, "web_url": "https://git.example/project/foo/-/issues/12", "labels": []}
JSON
run "$FILE_PLAN" foo "$FAKE/plan"
rc 0
line_has 1 "1 https://git.example/project/foo/-/issues/11 iid=11"
line_has 2 "2 https://git.example/project/foo/-/issues/12 iid=12"
err_has "filing into https://git.example/project/foo"
called "-f title=First -f labels=category::bug,priority::normal"
called "-f title=Second -f labels=category::bug -F"
err_has "skipped label 2 state::active"
err_has "skipped label 2 category::bugs: the project does not define it"
grep -qx 'Blocked by #11' "$FAKE/plan/2.sent.md" || broken "blocker was not numbered"
grep -qx 'AI-Generated: Yes' "$FAKE/plan/2.sent.md" || broken "disclosure was not added"
[ "$(grep -c 'AI-Generated: Yes' "$FAKE/plan/1.sent.md")" -eq 1 ] || broken "disclosure was doubled"
[ "$(grep -n 'glab issue note' "$FAKE/calls" | sed -n '1p' | grep -c 'note 12 ')" -eq 1 ] ||
    broken "the last item was not noted first"
called 'glab issue note 11 -R git.drupalcode.org/project/foo -m /do:label ~"category::bug"'

t "file-plan posts no note when GitLab kept the labels"
plan_basics
glab_is "$PLAN_ISSUES" <<'JSON'
{"iid": 11, "web_url": "u", "labels": ["category::bug", "priority::normal"]}
JSON
run "$FILE_PLAN" foo "$FAKE/plan"
rc 0
never_called "glab issue note"

t "file-plan stops at a failed create, notes nothing, and a second run files only the rest"
plan_basics
glab_is "$PLAN_ISSUES.1" <<'JSON'
{"iid": 11, "web_url": "u11", "labels": []}
JSON
glab_is "$PLAN_ISSUES.2" <<'JSON'
{"message": "500"}
JSON
glab_is "$PLAN_ISSUES.3" <<'JSON'
{"iid": 12, "web_url": "u12", "labels": ["category::bug"]}
JSON
run "$FILE_PLAN" foo "$FAKE/plan"
rc 1
out_has "1 u11 iid=11"
err_has "creating item 2 failed"
never_called "glab issue note"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 0
line_has 2 "2 u12 iid=12"
[ "$(grep -c -- '-f title=First' "$FAKE/calls")" -eq 1 ] || broken "item 1 was filed twice"
called "glab issue note 11 "
never_called "glab issue note 12 "

t "file-plan exits 1 when a label note fails, and never posts it again"
plan_basics
glab_is "$PLAN_ISSUES" <<'JSON'
{"iid": 11, "web_url": "u", "labels": ["category::bug"]}
JSON
rm "$FAKE/plan"/2.*
: >"$FAKE/glab/issue.fail"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 1
err_has "missing priority::normal"
rm "$FAKE/glab/issue.fail"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 0
[ "$(grep -c 'glab issue note' "$FAKE/calls")" -eq 1 ] || broken "the note was posted again"

t "file-plan exits 3 and posts nothing for a blocker that is not earlier, or a gap"
plan_basics
printf 'One.\n\nBlocked by item 2\n' >"$FAKE/plan/1.md"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 3
err_has "blocked by item 2"
printf 'One.\n' >"$FAKE/plan/1.md"
echo "Fourth" >"$FAKE/plan/4.title"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 3
err_has "without gaps"
never_called "-X POST"

t "file-plan exits 5 for an unreadable project or labels, and 6 for a drupal.org queue"
plan_basics
rm "$FAKE/glab/$(key "projects/project%2Ffoo/labels?per_page=100").json"
run "$FILE_PLAN" foo "$FAKE/plan"
rc 5
err_has "cannot read the labels"
glab_is "projects/project%2Ffoo" <<'JSON'
{"id": 10, "path_with_namespace": "project/foo", "issues_enabled": false, "web_url": "u"}
JSON
run "$FILE_PLAN" foo "$FAKE/plan"
rc 6
glab_is "projects/project%2Ffoo" <<'JSON'
{"id": 10, "path_with_namespace": "project/renamed", "issues_enabled": true, "web_url": "u"}
JSON
run "$FILE_PLAN" foo "$FAKE/plan"
rc 5
never_called "-X POST"

verdict
echo
if [ "$FAILED" -ne 0 ]; then
    echo "$FAILED of $TESTS tests failed"
    exit 1
fi
echo "All $TESTS tests passed"
