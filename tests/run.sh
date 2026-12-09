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

t "wait-for-checks exits 1 on a failed check"
checks_are <<'JSON'
[{"bucket": "pass", "state": "SUCCESS"}, {"bucket": "fail", "state": "FAILURE"}]
JSON
run "$WAIT" o r 7 "$SHA_A"
rc 1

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

t "find-issues orders resume, then ready oldest first, and explains each skip"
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
line_has 1 "resume	project/foo#7"
line_has 2 "ready	project/foo#3	mrs=0	[category::bug]	Issue 3"
line_has 3 "ready	project/foo#5	mrs=0	[]	Issue 5"
out_lacks "foo#9"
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
line_has 1 "project/foo#5"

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

t "find-issues lists a parked issue only once it has a reply, merge request or not"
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
line_has 1 "parked	project/foo#4	mrs=1"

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

verdict
echo
if [ "$FAILED" -ne 0 ]; then
    echo "$FAILED of $TESTS tests failed"
    exit 1
fi
echo "All $TESTS tests passed"
