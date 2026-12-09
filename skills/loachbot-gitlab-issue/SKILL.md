---
name: loachbot-gitlab-issue
description: Fix one drupal.org issue end to end - claim it, open a merge request from its issue fork, get every CI job green, and hand it back for review. Works on issues you reported, or any drupal.org issue you name. Use when the user wants to pick up, fix or work on a drupal.org issue, open a merge request for one, or asks to "run LoachBot GitLab Issues", including repeated runs like "three times" or "until there aren't any left".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-gitlab-issue/SKILL.md
    license: MIT
---
# LoachBot GitLab Issue Fixer

<!-- SHARED: gitlab-prerequisites -->
## Prerequisites

- `glab auth status --hostname git.drupalcode.org` succeeds; if not, report it and stop (`glab auth login --hostname git.drupalcode.org` fixes it).
- `jq` on `PATH`; the scripts parse JSON with it.
- Paths assume the `project/` namespace; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH` is optional; this skill cannot work on queues that never moved to GitLab (Drupal core among them) either way.
- SSH access to `git.drupal.org`, for pushes to issue forks, and git 2.38 or later.
- Clones and worktrees go in `~/Projects` (created if missing); `LOACHBOT_PROJECTS_DIR` overrides it.

<!-- SHARED: gitlab-conventions -->
## Conventions

`bash` blocks are templates: substitute `<project>` (a machine name like `ai_ckeditor`, never `project/ai_ckeditor`), `<namespace>` (`project`, or `LOACHBOT_GITLAB_NAMESPACE`) and the other `<placeholders>`, and adapt to the case at hand.

Scripts live in `scripts/` beside this file, run as `bash <this skill's directory>/scripts/<name>.sh`; each header documents arguments and exit codes.

`<tmp>` is a per-run `mktemp -d` directory; runs may overlap, so never use a fixed `/tmp` path.

Each block runs in a fresh shell, and a sub-agent may start in another directory, so no variable or `cd` carries from one block to the next. A block whose result is needed later prints it (`WT=…`, `MR_IID=…`); later blocks take that printed literal as a placeholder, as in `git -C <worktree-path> …`.

Text you compose (a title, a comment, a description, a commit message) reaches a command through a file or a quoted heredoc (`<<'EOF'`), never typed inside double quotes: the shell runs anything in backticks or `$(…)` there, and Markdown is full of backticks. Text that already exists, such as a title, is read into a variable, not retyped.
<!-- /SHARED: gitlab-conventions -->

<!-- SHARED: sub-agents -->
## Sub-agents

Delegate work that is more than a look: reading across several files, a change that needs a build or a test run, questions that can be answered side by side. A change you can already see is quicker made in the main thread. Either way the main thread picks the work, runs `gh`/`glab` and `git`, and reports to the user.

Launch read-only sub-agents together in one message. Keep writes (`git`, builds, formatters, codegen) sequential.

Sub-agents start empty, so every prompt carries: the absolute path to work in; the outcome, not a hint; constraints the code does not show; the command that proves the work; what to report (files touched, output, anything left undone); and "Do not commit, push, or open a Pull Request."

Verify what matters in a report: read the diff or re-run the command. Wait for every sub-agent you launched before reporting, and tell sub-agents that launch their own helpers to do the same.
<!-- /SHARED: sub-agents -->

<!-- SHARED: repeated-runs -->
## Repeated runs

When the user asks for several runs ("five times", "until there aren't any left", "a sub-agent for each"):

1. Run them one at a time: search results lag, so overlapping runs pick the same item.
2. Keep a list of every item a run ended on, whatever the outcome, and hand it to the next run's pick as items to pass over; a run that stops without parking leaves its item looking untouched.
3. With sub-agents, launch each run's only after the previous one has reported. Its prompt carries the skill name and arguments, "Follow the skill from Step 1", that list, and "Wait for your own sub-agents to finish before reporting".
4. Stop early on "Nothing to do".
5. Finish with one table (run, item, the run's closing line, link, what is waiting on the user), then the passed-over items that wait on the user, once each, and how many runs completed out of how many asked.
<!-- /SHARED: repeated-runs -->

<!-- SHARED: closing-lines -->
## How a run ends

Every run ends on exactly one of these lines:

> Done: \<link\>
>
> Parked: \<link\> — \<the question asked\>
>
> Stopped: \<link\> — \<why, and what picks it up again\>
>
> Nothing to do

Under a Parked or Stopped line, say where the work stands: what is pushed, what is not, and the one thing the user can do to move it. Under any of the four, list what the pick passed over that is waiting on the user, each with its link: a parking question is posted as the user, so nothing else notifies them of it.
<!-- /SHARED: closing-lines -->

<!-- SHARED: drupal-gotchas -->
## How drupal.org differs

- **Two hostnames, one service.** The API is at `git.drupalcode.org`; git is at `git.drupal.org`. Each fails on the other's host, so take remote URLs from the API's `ssh_url_to_repo` instead of composing them.
- **Two repositories per merge request**: it targets `project/<project>`, but its branch lives in the fork `issue/<project>-<issue-iid>`; push to the fork.
- **The pipeline may be on the fork or the parent project.** Use `head_pipeline.project_id` from a single-merge-request read (fall back to `source_project_id`); the wrong one returns a flat `404`.
- **A green pipeline can hide red jobs**: never match on job names; read each job's `allow_failure` and treat a forgiven failure as a failure.

### The issue lives in one of two places

Never try both GitLab and drupal.org and keep whichever answers. `read-issue.sh` decides the world first, then interprets the number:

```bash
bash <this skill's directory>/scripts/read-issue.sh <project> <issue-ref>
```

It returns one JSON object either way (`source`, `title`, `status`, `actionable`, `writable`, `url`, `labels`, `description`). Act on its exit code:

- **0** → read. `actionable: false` means fixed, closed, postponed or already reviewed-and-tested: leave it alone. `writable: false` means `/do:` cannot be posted, so hand back to the user instead.
- **5** → unreadable in this project's world. Report it; do **not** try the other world.
- **7** → read, but it belongs to a different project, so the number was read in the wrong world. Report it and discard the result.

Two `glab api` habits: `-f` sends a plain string while `-F` types its value and reads `@path` as a file's contents; `--paginate` prints one JSON array per page, so merge them with `jq -s 'add'`.
<!-- /SHARED: drupal-gotchas -->

There are no personal forks: everyone pushes to the issue's one shared fork, and an existing branch there is somebody's work in progress, so Step 4 continues the newest one. Drupalbot's `/do:fork` and `/do:access` create it and grant push access; `ensure-fork.sh` posts and waits.

## Workflow

### 1. Pick one issue

One script judges every candidate by the same rules, whether the user named it or it was found.

**If the user named one** (`https://git.drupalcode.org/project/ai_ckeditor/-/work_items/3615836` or `ai_ckeditor#3615836`; the `/-/work_items/<id>` number is the issue iid), ask about that one:

```bash
bash <this skill's directory>/scripts/find-issues.sh <project> <issue-iid>
```

- **0** → it can be picked up; its kind reads as below.
- **6** → it cannot, and the `skipped` line on stderr says why: closed, held by somebody else, not at a state that waits on code, or it has an open merge request, which is `loachbot-gitlab-mr`'s work. Report that and stop.
- **5** → it could not be read. A queue that never moved to GitLab fails the same way, so run the `read-issue.sh` read further down to tell which, then report it and stop.

**Otherwise**, search the issues you reported. Pass `<project>` if the user asked for one, or the working directory is a drupal.org checkout. Each trailing `<project>#<iid>` names an item to pass over: one this session already ended a run on.

```bash
bash <this skill's directory>/scripts/find-issues.sh [<project>] [<project>#<iid>...]
```

Every `skipped` line on stderr says why an issue was passed over (an open merge request; blocked by an open issue; parked with no answer); keep them for the closing report.

- **0** → candidates in the order to take them (kinds and state allowlist in the script's header); take the first.
- **6** → nothing to pick up. End on "Nothing to do", with the `skipped` lines that wait on the user.
- **5** → the search could not be read. Report it and stop.

A `resume` is an earlier run's claim with no merge request yet: **skip Step 2** for it.

A `parked` issue was parked by an earlier run's Step 8 question and has replies since. Read them:

```bash
bash <this skill's directory>/scripts/check-parked-issue.sh <project> <issue-iid>
```

- **0** → replies printed. If they answer the question, take the issue: they clarify Step 3. If not, pass it over, say so, and take the next candidate — do **not** ask again.
- **6** or **5** → no reply, or no parking question to measure against: it changed since the pick. Pass it over.

Read the picked issue for Step 3:

```bash
bash <this skill's directory>/scripts/read-issue.sh <project> <issue-iid> > <tmp>/issue.json
jq -r '"\(.source) \(.status) writable=\(.writable)"' <tmp>/issue.json
```

`source: "drupal.org"` means the queue never moved to GitLab and there is no `/do:` path to claim it: say so, point the user at `loachbot-gitlab-mr` for an existing merge request, and stop. Exit **5** means it could not be read: report it and stop. Exit **7** means the number belongs to another project: report it and stop.

If the issue was parked, lift the park first:

```bash
glab issue note <issue-iid> -R git.drupalcode.org/<namespace>/<project> -m "$(cat <<'EOF'
/do:unlabel ~"state::blocked"
EOF
)"
```

### 2. Claim it

Skip for a `resume` or `parked` issue (already yours). Otherwise claim it, by comment, before writing code:

```bash
bash <this skill's directory>/scripts/claim-issue.sh <project> <issue-iid>
```

Run it with a 10-minute tool timeout (600000 ms): it waits up to 8 minutes for drupalbot, and a call killed sooner tempts a rerun that posts `/do:assign me` twice.

- **0** → it's yours. Continue.
- **7** → claimed by somebody else since the search; nothing posted. Return to Step 1 for the next candidate.
- **6** → posted (or the post failed and may have landed anyway), but drupalbot never acted. End as Stopped with the issue URL; do not post again or start work.
- **5** → the issue could not be read. Report it and stop.

Report the URL immediately:

> Working on: https://git.drupalcode.org/\<namespace\>/\<project\>/-/work_items/\<issue-iid\>

### 3. Understand it

The issue is the requirement. Read it, then its comments:

```bash
jq -r '"\(.title)\n\n\(.description)"' <tmp>/issue.json
glab api --hostname git.drupalcode.org --paginate \
    "projects/<namespace>%2F<project>/issues/<issue-iid>/notes?sort=asc&order_by=created_at" |
    jq -s -r 'add | .[] | select(.system == false) | "=== \(.author.username) \(.created_at)\n\(.body)\n"'
```

Maintainer comments outrank the issue summary. If Step 1 un-parked it, the replies answer that one question, not open new direction. Investigate what comments refer to per [Sub-agents](#sub-agents).

Settle before editing:

- What does the issue ask for, in one sentence?
- Which branch? Step 4 targets the default branch; a fix said to belong on an older branch is a backport call to raise per Step 8.
- Is it a code change at all? Spot support questions, duplicates and already-fixed issues now.

### 4. Get a fork and a worktree

```bash
bash <this skill's directory>/scripts/ensure-fork.sh <project> <issue-iid> > <tmp>/fork.json
jq -r '"\(.fork_path) id=\(.fork_id) created=\(.created) access_via=\(.access_via)"' <tmp>/fork.json
```

Run it with a 10-minute tool timeout (600000 ms): it waits up to 8 minutes for drupalbot, and a call killed sooner tempts a rerun that posts `/do:fork` or `/do:access` twice.

- **0** → fork exists and is writable. Continue.
- **6** → a `/do:` command was posted (or its post failed and may have landed anyway), but drupalbot never acted, or the fork it made never finished importing. End as Stopped with the issue URL; do not ask again. A later run picks it up as a `resume`.
- **5** → the project, the issue or its fork could not be read, or an existing fork never finished importing; nothing was posted. Report it and stop.

Then take a worktree at `~/Projects/drupalcode/<project>.worktrees/issue-<issue-iid>`:

```bash
RC=0
WT=$(bash <this skill's directory>/scripts/setup-worktree.sh <project> issue <issue-iid>) || RC=$?
echo "setup-worktree.sh exit $RC WT=$WT"
```

Its stderr carries `remote=fork-issue-<issue-iid>`, `fork_branch=` (`<fork-branch>`), `target_branch=` (`<target-branch>`), `resumed=` and `remote_sha=` (`<remote-sha>`, empty when the fork branch does not exist yet) on **0**, **3** and **5**, then `rebased=` on **0**. On **0**, the printed `WT=` is the `<worktree-path>` every later block works in. Act on the printed exit code:

- **3** — the rebase conflicted and was aborted. `WT=` is empty: `<worktree-path>` is the path above. Redo it by hand, and resolve only a mechanical conflict you can justify; anything else is `git rebase --abort` and a Step 8 park. Never work in a half-rebased worktree.
    ```bash
    git -C <worktree-path> rebase upstream/<target-branch>
    git -C <worktree-path> add <paths>
    GIT_EDITOR=true git -C <worktree-path> rebase --continue
    ```
- **4** — another live worktree (named on stderr) has the branch. Remove it only if it is a LoachBot worktree under `<project>.worktrees/` and `git -C <stale-path> status --short` prints nothing: `git worktree remove <stale-path>`, then `git worktree prune`, and rerun. Otherwise it may hold somebody's uncommitted work: report it and stop.
- **5** — the fork branch carries other contributors' commits (named on stderr) and conflicts with the target branch. Rebasing would rewrite their work: park per Step 8, naming the branch and the conflict.
- Any other non-zero — stderr names what failed. Report it and stop; do not force through it.

`resumed=true` means work already exists: read it (`git -C <worktree-path> log upstream/<target-branch>..HEAD`) and build on it. `rebased=false` means it carries other contributors' commits and was left unrebased on purpose: add commits on top, and never rebase, squash or amend theirs.

### 5. Do the work

Make the change, delegating per [Sub-agents](#sub-agents) with `<worktree-path>` and the command that proves the fix. Then commit in the worktree, after checking `git -C <worktree-path> status --short` and staging only the files the change meant to touch (delete stray artifacts or leave them untracked):

```bash
cat > <tmp>/commit-message.txt <<'EOF'
Issue #<issue-iid>: <short description>
EOF
git -C <worktree-path> add <paths>
if git -C <worktree-path> diff --cached --quiet; then
    echo "nothing staged: no code change was needed"
else
    git -C <worktree-path> commit -F <tmp>/commit-message.txt
fi
```

Nothing staged → no empty merge request; park per Step 8, saying what you found.

Keep the diff to what the issue asked; mention broader cleanups to the user instead.

### 6. Open the merge request

<!-- SHARED: gitlab-push -->
Push to the fork, leased against the `remote_sha=` setup printed, not the remote-tracking ref: a fetch since then would move that onto somebody else's push to the shared fork, and the force would overwrite it. An empty `<remote-sha>` leases "must not exist yet".

```bash
git -C <worktree-path> push --force-with-lease="refs/heads/<fork-branch>:<remote-sha>" \
    <fork-remote> "HEAD:refs/heads/<fork-branch>" &&
    echo "pushed=$(git -C <worktree-path> rev-parse HEAD)"
```

`<fork-remote>` is the `remote=` setup printed. Each later push in this run (a CI fix) uses the same command with `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push. If the lease is refused, somebody else pushed since: end as Stopped and say so, never fetch and retry; the next run builds on their work.
<!-- /SHARED: gitlab-push -->

Write the title and the description to files:

```bash
cat > <tmp>/mr-title.txt <<'EOF'
Issue #<issue-iid>: <short description>
EOF
cat > <tmp>/mr-description.md <<'EOF'
<one short paragraph: what the change does, in the issue's own terms>

Closes #<issue-iid>

AI-Generated: Yes
EOF
```

Find an existing merge request for the branch, or create one **on the fork** with `target_project_id` set to the project (created on the project, it merges the project into itself). Nothing is created unless the lookup and both ids were read, so a failed read never opens a duplicate or a fork-into-itself merge request:

```bash
set -o pipefail
TARGET_ID=$(glab api --hostname git.drupalcode.org "projects/<namespace>%2F<project>" | jq -r '.id // empty') || TARGET_ID=
FORK_ID=$(jq -r '.fork_id // empty' <tmp>/fork.json) || FORK_ID=
OPEN=$(glab api --hostname git.drupalcode.org \
    "projects/<namespace>%2F<project>/merge_requests?source_branch=<fork-branch>&state=opened") || OPEN=
MR_IID=$(printf '%s' "${OPEN:-null}" | jq -r '.[0].iid // empty' 2>/dev/null) || MR_IID=

if [ -n "$OPEN" ] && [ -z "$MR_IID" ] && [[ $TARGET_ID =~ ^[0-9]+$ && $FORK_ID =~ ^[0-9]+$ ]]; then
    MR_IID=$(glab api --hostname git.drupalcode.org -X POST "projects/$FORK_ID/merge_requests" \
        -f "source_branch=<fork-branch>" \
        -f "target_branch=<target-branch>" \
        -f "target_project_id=$TARGET_ID" \
        -f "title=$(cat <tmp>/mr-title.txt)" \
        -F "description=@<tmp>/mr-description.md" |
        jq -r '.iid // empty') || MR_IID=
fi
echo "MR_IID=$MR_IID"
```

A number after `MR_IID=` is `<mr-iid>` from here on. Anything else means a read or the create failed: report it and stop, without retrying the create blindly (it may have landed; a later run's lookup finds it).

Not a draft: reviewers go by the issue's `state::` label, and nobody reviews a draft.

### 7. Make every job green

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <mr-iid> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: gitlab-wait-for-pipeline -->
Run it with a 10-minute tool timeout (600000 ms): it waits up to `LOACHBOT_PIPELINE_TIMEOUT` (7 minutes) and ends, comparison included, within `LOACHBOT_PIPELINE_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code.

Act on its exit code:

- **0** → every job passed, or the commit configures no CI. Its output says which: with "treating the project as having no CI", nothing verified the change, and the handback says so instead of "the pipeline is green". Continue.
- **1** → `new:` lists what this branch introduced. **Fix all of it, forgiven or not**, delegating per [Sub-agents](#sub-agents) with the worktree path and the proving command; at most two fix-and-push attempts, then park per *When it's unclear*. `+` lines are a log diff with numbers masked: a lead, not a verdict.
- **2** → every failure also fails on the target branch. Fix nothing and work around nothing (skipped tests, baseline entries, `allow_failure` edits); name them as pre-existing in the handback instead of "the pipeline is green".
- **7** → the pipeline could not be read, or it ended other than success with no failed job to show for it (a blocking manual job, a canceled run, a downstream pipeline it cannot read). Unknown is not passing: end as Stopped with the URL.
- **8** → still running, or no pipeline has appeared yet, when the call ended. Run it again; after three runs, end as Stopped with the pending jobs and the URL, without handing back.

The split comes from `scripts/compare-to-target.sh`: its **1**, **6** (no target pipeline) and **7** all surface here as **1**. A job failing on both branches whose logs could not be compared (unreadable, or out of time) is listed as new, since it cannot be proven pre-existing.

Read a failing job's log before guessing from its name, from the pipeline project the wait prints (it may be the parent, not the fork):

```bash
bash <this skill's directory>/scripts/job-log.sh <pipeline-project> <job-id>
```

Exit **7** means the wrong project or job id: check both. Then reproduce it locally before pushing a guess.
<!-- /SHARED: gitlab-wait-for-pipeline -->

<!-- SHARED: local-tests-pointer -->
To run a job's tests locally, with or without DDEV, read [references/local-tests.md](references/local-tests.md) first; it also says how to tear the harness down again.
<!-- /SHARED: local-tests-pointer -->

After **7** or **8**, tell the user a `loachbot-gitlab-mr` run finishes it once CI settles: the issue now has an open merge request, so Step 1 passes it over.

### 8. When it's unclear

If it needs a decision you cannot make, or CI stays red for a human reason, ask once and stop, in **one comment**:

```bash
glab issue note <issue-iid> -R git.drupalcode.org/<namespace>/<project> -m "$(cat <<'EOF'
<one short question>

AI-Generated: Yes

/do:label ~"state::blocked"
EOF
)"
```

Stay assigned and set no other state label; `check-parked-issue.sh` finds the comment again in Step 1. A parked issue stays this skill's even once it has a merge request: the question was asked here, so the answer is read here, and `loachbot-gitlab-mr` leaves a merge request alone while its issue is `state::blocked`.

Remove the worktree as in Step 9, and end on a Parked line.

### 9. Hand it back

With every job green, hand back in **one comment**. Post the `/do:` drupalbot lines **verbatim**, not as GitLab quick actions, so it works without a project role.

```bash
glab issue note <issue-iid> -R git.drupalcode.org/<namespace>/<project> -m "$(cat <<'EOF'
Opened [MR !<mr-iid>](https://git.drupalcode.org/<namespace>/<project>/-/merge_requests/<mr-iid>).

<two or three sentences: the approach, anything a reviewer should look at first,
and anything the issue asked for that this does not cover>

<the pipeline line>

AI-Generated: Yes

/do:unassign me
/do:label ~"state::needsReview"
EOF
)"
```

Name the approach and what you were unsure of; "Implemented the fix" tells a reviewer nothing. The pipeline line says what Step 7 found, never more: "The pipeline is green.", "The pipeline is green except <jobs>, which also fail on <target-branch>.", or "The project has no CI, so nothing has verified this."

Confirm drupalbot acted, with a 10-minute tool timeout (it waits up to 8 minutes):

```bash
bash <this skill's directory>/scripts/confirm-handback.sh <project> <issue-iid>
```

- **0** → unassigned and at `state::needsReview`. Continue.
- **6** → not both within the wait. Tell the user and point at the issue; do **not** post again.
- **5** → your own user could not be read, so nothing was confirmed. Tell the user to check the issue by hand; do **not** post again.

Remove the worktree, its local branch and its remote, after tearing down anything [references/local-tests.md](references/local-tests.md) had you start:

```bash
cd "${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/drupalcode/<project>"
git worktree remove <worktree-path> --force
git branch -D issue-<issue-iid>
git remote remove fork-issue-<issue-iid>
```

### 10. Tell the user what is left

End per [How a run ends](#how-a-run-ends). A finished run replies (not on the issue) with the links, the posted summary, and a human todo list. Credit is always on it: there is no `/do:` or API for it.

> Done: https://git.drupalcode.org/\<namespace\>/\<project\>/-/merge_requests/\<mr-iid\>
>
> Issue: https://git.drupalcode.org/\<namespace\>/\<project\>/-/work_items/\<issue-iid\>
>
> \<the summary you posted on the issue, pipeline line included\>
>
> **Over to you:**
> - [ ] Record your contribution for credit, from the issue's "Issue tools" links
> - [ ] Review the merge request — nobody else has looked at it yet
> - \<one line per thing you noticed and deliberately left out of scope\>
> - \<the backport question, if Step 3 raised one\>
> - \<one line per item the pick passed over that is waiting on you\>

List only what is outstanding; only the first two appear every run.

## Rules

- One issue per run; for more, see [Repeated runs](#repeated-runs).
- Push to the issue's `fork-issue-<issue-iid>` remote, never to `upstream`, and never with a force other than a `--force-with-lease` against a SHA you noted.
- Never rewrite or revert another contributor's commits; a conflict with their work is a Step 8 park.
- All git operations run in the issue's worktree, never the base clone.
- Post only: the claim, the un-park, the scripts' fork and access commands, one parking question, one handback.
- A run ends parked (assigned, `state::blocked`, a question) or handed back (unassigned, `state::needsReview`, a merge request) — never in between, except when CI is unreadable or still running (Step 7).
<!-- SHARED: ai-disclosure -->
- End everything you write to drupal.org (an issue, a description, a comment, a review finding) with `AI-Generated: Yes`, on a line of its own above any `/do:` lines: drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) covers text as well as code, and names comments. A comment that is only a `/do:` command needs none.
<!-- /SHARED: ai-disclosure -->
- Never set `state::rtbc`, never approve, and never merge.
<!-- SHARED: worktree-cleanup -->
- Remove the worktree when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). The one exception is a worktree holding commits that were never pushed: leave it, and tell the user where it is.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
