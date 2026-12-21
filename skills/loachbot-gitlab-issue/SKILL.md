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
- `<project>` is a machine name like `ai_ckeditor`, never `project/ai_ckeditor`, and `<namespace>` is `project`; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH` is optional; this skill cannot work on queues that never moved to GitLab (Drupal core among them) either way.
- SSH access to `git.drupal.org`, for pushes to issue forks, and git 2.38 or later.
- Clones and worktrees go in `~/Projects` (created if missing); `LOACHBOT_PROJECTS_DIR` overrides it.

<!-- SHARED: conventions -->
## Conventions

`bash` blocks are templates: replace each `<placeholder>` with a literal value, and adapt to the case at hand. Each block runs in a fresh shell, so no variable or `cd` carries over: a block prints what later ones need, and they take it as a placeholder.

Scripts run as `bash <this skill's directory>/scripts/<name>.sh`; each header documents arguments and exit codes. `<tmp>` is a per-run `mktemp -d` directory, never a fixed `/tmp` path: runs may overlap.

Text you compose (a title, a comment, a commit message) reaches a command through a file written with a quoted heredoc (`<<'EOF'`), never inside double quotes, where the shell runs backticks and `$(…)`. Text that already exists, such as a title, is read into a variable, not retyped.
<!-- /SHARED: conventions -->

<!-- SHARED: sub-agents -->
## Sub-agents

Delegate what is more than a look: reading across several files, or a change that needs a build or a test run. Launch read-only sub-agents together in one message; keep writes sequential. The main thread keeps the pick, `gh`/`glab`, `git` and the report.

Sub-agents start empty, so every prompt carries the absolute path to work in, the outcome wanted, the command that proves it, what to report, and "Do not commit, push, or open a Pull Request." Check a report against the diff or by re-running the command, and wait for every sub-agent before reporting.
<!-- /SHARED: sub-agents -->

<!-- SHARED: closing-lines -->
## How a run ends

Say one line at each milestone as it happens, with its link: the pick, each push, a Pull Request or merge request opened, each wait on CI ("Waiting on CI, 2 of 3"). An interrupted run then still shows where it stood.

End on one report in this shape, leaving out any line with nothing to say:

> \<Done: link | Parked: link — the question asked | Stopped: link — why\>
>
> Next: \<the one thing the user does now\>
>
> Changed: \<what changed, in a sentence or two; for Parked or Stopped, what is pushed and what is not\>
>
> Verified: \<what ran locally and how it ended, or that nothing could; then the `report:` line the CI wait printed, verbatim\>
>
> \<this skill's own lines, from its report step\>
>
> Also waiting on you: \<n\> items the pick passed over; `loachbot-status` lists them.

A run with nothing to pick ends on "Nothing to do" and that last line. Name a passed-over item, with its link, only when this session parked it: the rest are the count.

Then record the run. `<skill>` is this skill's name, and the note is the `Next` line:

```bash
bash <this skill's directory>/scripts/log-run.sh <skill> <done|parked|stopped|nothing> <link> <<'EOF'
<the Next line>
EOF
```
<!-- /SHARED: closing-lines -->

<!-- SHARED: drupal-gotchas -->
## How drupal.org differs

- **Two hostnames, one service.** The API is at `git.drupalcode.org`; git is at `git.drupal.org`. Each fails on the other's host, so take remote URLs from the API's `ssh_url_to_repo` instead of composing them.
- **Two repositories per merge request**: it targets `project/<project>`, but its branch lives in the fork `issue/<project>-<issue-iid>`; push to the fork.
- **`glab api`**: `-f` sends a plain string, while `-F` reads `@path` as a file's contents; `--paginate` prints one JSON array per page, so merge them with `jq -s 'add'`.
<!-- /SHARED: drupal-gotchas -->

There are no personal forks: everyone pushes to the issue's one shared fork, and an existing branch there is somebody's work in progress, so Step 4 continues the newest one. Drupalbot's `/do:fork` and `/do:access` create it and grant push access; `ensure-fork.sh` posts and waits.

## Workflow

### 1. Pick one issue

One script judges every candidate by the same rules, whether the user named it or it was found.

**If the user named one** (`https://git.drupalcode.org/project/ai_ckeditor/-/work_items/3615836` or `ai_ckeditor#3615836`; the `/-/work_items/<id>` number is the issue iid), ask about that one:

```bash
bash <this skill's directory>/scripts/find-issues.sh <project> <issue-iid>
```

- **0** → it can be picked up; the pick reads as below.
- **6** → it cannot, and the `skipped` line on stderr says why: closed, held by somebody else, not at a state that waits on code, or it has an open merge request, which is `loachbot-gitlab-mr`'s work. Report that and stop.
- **5** → it could not be read. A queue that never moved to GitLab fails the same way, so run the `read-issue.sh` read further down to tell which, then report it and stop.

**Otherwise**, search the issues you reported. Pass `<project>` if the user asked for one, or the working directory is a drupal.org checkout. Each trailing `<project>#<iid>` names an item to pass over: one this session already ended a run on.

```bash
bash <this skill's directory>/scripts/find-issues.sh [<project>] [<project>#<iid>...]
```

Every `skipped` line on stderr says why an issue was passed over (an open merge request; blocked by an open issue; parked with no answer); count them for the closing report.

- **0** → picked: `kind=`, `project=`, `iid=`, `url=` and `title=` (the order and the state allowlist are in the script's header).
- **6** → nothing to pick up. End on "Nothing to do".
- **5** → the search could not be read. Report it and stop.

`kind=resume` is an earlier run's claim with no merge request yet: **skip Step 2** for it.

`kind=parked` was parked by an earlier run's Step 8 question, and the `replies:` under the pick are what has been said since. If they answer the question, take the issue: they clarify Step 3. If not, do **not** ask again: run the pick again with this issue added to the ones to pass over, and say so in the closing report.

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
- **4** — another live worktree has the branch, or an earlier run's worktree or branch holds commits on no remote; stderr names it. Report it and stop, never removing it by hand: it may be the only copy of somebody's work. `loachbot-cleanup` clears what is safe to lose.
- **5** — the fork branch carries other contributors' commits (named on stderr) and conflicts with the target branch. Rebasing would rewrite their work: park per Step 8, naming the branch and the conflict.
- Any other non-zero — stderr names what failed. Report it and stop; do not force through it.

`resumed=true` means work already exists: read it (`git -C <worktree-path> log upstream/<target-branch>..HEAD`) and build on it. `rebased=false` means it carries other contributors' commits and was left unrebased on purpose: add commits on top, and never rebase, squash or amend theirs.

### 5. Do the work

Make the change, delegating per [Sub-agents](#sub-agents) with `<worktree-path>` and the command that proves the fix.

<!-- SHARED: reproduce-first -->
For a bug, reproduce it first: write a test that fails for the reason reported, or find one that already does, then fix until it passes. Commit that test with the fix when the project has a test suite. When it has none, reproduce the bug by hand and say how in `Verified`, rather than adding test infrastructure.
<!-- /SHARED: reproduce-first -->

Run the tests it touches, and the lint jobs CI will run, locally per [references/local-tests.md](references/local-tests.md) before pushing. Then commit in the worktree, after checking `git -C <worktree-path> status --short` and staging only the files the change meant to touch (delete stray artifacts or leave them untracked):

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
```bash
bash <this skill's directory>/scripts/push-fork.sh <worktree-path> <fork-remote> <fork-branch> <remote-sha>
```

`<fork-remote>`, `<fork-branch>` and `<remote-sha>` are the `remote=`, `fork_branch=` and `remote_sha=` setup printed; leave `<remote-sha>` off when it was empty. The push is forced but leased against that SHA, so somebody else's push to the shared fork since then is refused, not overwritten. Each later push in this run (a CI fix) replaces `<remote-sha>` with the last `pushed=` value.

- **0** → pushed. Note `pushed=`.
- **3** → somebody else pushed since. Stop and say so, never fetch and retry; the next run builds on their work.
- **7** → `<fork-remote>` is not a fork remote of this clone, and nothing was pushed. Report it and stop.
- Any other non-zero → git's message is on stderr. Report it and stop.
<!-- /SHARED: gitlab-push -->

Write the title and the description to files, then find the branch's open merge request or open one:

```bash
cat > <tmp>/mr-title.txt <<'EOF'
Issue #<issue-iid>: <short description>
EOF
cat > <tmp>/mr-description.md <<'EOF'
<one short paragraph: what the change does, in the issue's own terms>

Closes #<issue-iid>

AI-Generated: Yes
EOF
bash <this skill's directory>/scripts/open-mr.sh <project> <fork-id> <fork-branch> <target-branch> <tmp>/mr-title.txt <tmp>/mr-description.md
```

`<fork-id>` is the `id=` Step 4 printed.

- **0** → `mr_iid=` is `<mr-iid>` from here on.
- **5** → a read failed, and nothing was created. Report it and stop.
- Any other non-zero → the create was not confirmed. Report it and stop, without retrying: it may have landed, and a later run's lookup finds it.

### 7. Make every job green

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <mr-iid> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: gitlab-wait-for-pipeline -->
Run it with a 10-minute tool timeout (600000 ms): it waits up to `LOACHBOT_PIPELINE_TIMEOUT` (7 minutes) and ends, comparison included, within `LOACHBOT_PIPELINE_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code. Its last line, `report: …`, is the verdict for the handback and the closing report: copy it, never compose your own.

Act on its exit code:

- **0** → every job passed, or the commit configures no CI; the `report:` line says which. Continue.
- **1** → `new:` lists what this branch introduced. **Fix all of it, forgiven or not**, delegating as Sub-agents says, with the worktree path and the proving command, then push and wait again; at most two attempts. `+` lines are a log diff with numbers masked: a lead, not a verdict. A job failing on both branches whose logs could not be compared is listed here too, since it cannot be proven pre-existing.
- **2** → every failure also fails on the target branch. Fix nothing and work around nothing (skipped tests, baseline entries, `allow_failure` edits); the `report:` line names them.
- **7** → the pipeline could not be read, or it ended other than success with no failed job to show for it (a blocking manual job, a canceled run, a downstream pipeline it cannot read). Unknown is not passing: stop here, and report it with the URL.
- **8** → still running, or no pipeline has appeared yet, when the call ended. Run it again; after three runs, stop here, and report the pending jobs with the URL.

Read a failing job's log before guessing from its name, from the pipeline project the wait prints (it may be the parent, not the fork):

```bash
bash <this skill's directory>/scripts/job-log.sh <pipeline-project> <job-id>
```

Exit **7** means the wrong project or job id: check both. Then reproduce it locally before pushing a guess.
<!-- /SHARED: gitlab-wait-for-pipeline -->

<!-- SHARED: local-tests-pointer -->
To run a job's tests locally, with or without DDEV, read [references/local-tests.md](references/local-tests.md) first; it also says how to tear the harness down again.
<!-- /SHARED: local-tests-pointer -->

After two failed attempts, park per Step 8. After **7** or **8**, end as Stopped without handing back, and tell the user a `loachbot-gitlab-mr` run finishes it once CI settles: the issue now has an open merge request, so Step 1 passes it over.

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

Stay assigned and set no other state label; Step 1's pick finds the comment again. A parked issue stays this skill's even once it has a merge request: the question was asked here, so the answer is read here, and `loachbot-gitlab-mr` leaves a merge request alone while its issue is `state::blocked`.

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

Name the approach and what you were unsure of; "Implemented the fix" tells a reviewer nothing. `<the pipeline line>` is the `report:` sentence Step 7's wait printed, verbatim.

Confirm drupalbot acted, with a 10-minute tool timeout (it waits up to 8 minutes):

```bash
bash <this skill's directory>/scripts/confirm-handback.sh <project> <issue-iid>
```

- **0** → unassigned and at `state::needsReview`. Continue.
- **6** → not both within the wait. Tell the user and point at the issue; do **not** post again.
- **5** → your own user could not be read, so nothing was confirmed. Tell the user to check the issue by hand; do **not** post again.

Tear down the worktree, after stopping anything [references/local-tests.md](references/local-tests.md) had you start:

<!-- SHARED: teardown -->
```bash
bash <this skill's directory>/scripts/teardown-worktree.sh <worktree-path>
```

- **0** → the worktree, its local branch and its fork remote are gone.
- **7** → kept, and stderr says why: usually commits that were never pushed. Leave it, and tell the user where it is.
- Any other non-zero → stderr names the git command that failed. Report it; remove nothing by hand.
<!-- /SHARED: teardown -->

### 10. Tell the user what is left

End per [How a run ends](#how-a-run-ends), in chat, not on the issue. `Done` links the merge request. `Next` is to review it, since nobody else has looked at it yet, and to record your contribution for credit from the issue's "Issue tools" links: there is no `/do:` or API for credit. This skill's own lines:

> Issue: \<link\>
>
> Posted: \<the summary you posted on the issue\>
>
> Left out: \<one line per thing you noticed and deliberately left out of scope\>
>
> Backport: \<the question, if Step 3 raised one\>

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- One issue per run; for several, read [references/repeated-runs.md](references/repeated-runs.md) first.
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
- Tear the worktree down when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). Only through `teardown-worktree.sh`, never by hand: what it keeps holds commits that were never pushed.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
