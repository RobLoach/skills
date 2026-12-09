---
name: loachbot-gitlab-mr
description: Rebase a drupal.org merge request onto its target branch, resolve conflicts, and make every CI job green - including forgiven lint jobs behind a green badge - then hand it back for review. Takes the merge request you name, or searches your own open ones for one that is failing or conflicting. Use when the user wants to rebase a drupal.org merge request, fix merge conflicts on one, fix pipeline or cspell/phpcs/phpstan/phpunit failures, or asks to "run LoachBot MRs", including repeated runs like "five times" or "until there aren't any left".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-gitlab-mr/SKILL.md
    license: MIT
---
# LoachBot GitLab Merge Request Fixer

<!-- SHARED: gitlab-prerequisites -->
## Prerequisites

- `glab auth status --hostname git.drupalcode.org` succeeds; if not, report it and stop (`glab auth login --hostname git.drupalcode.org` fixes it).
- `jq` on `PATH`; the scripts parse JSON with it.
- Paths assume the `project/` namespace; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH` for projects whose issues never moved to GitLab, Drupal core among them; reads need no login. Without it, the issue behind those merge requests cannot be read.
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

## Workflow

### 1. Pick one merge request

One script judges every candidate by the same guards, whether the user named it or it was found, and prints the pick as one JSON object.

**If the user named one** (a URL like `https://git.drupalcode.org/project/ai_ckeditor/-/merge_requests/23`, or `ai_ckeditor!23`), ask about that one:

```bash
bash <this skill's directory>/scripts/pick-mr.sh <project> <iid> > <tmp>/mr.json
```

- **0** → picked; read it below.
- **6** → it is not to be touched, and the `skipped` line on stderr says why: parked with no answer yet, its issue settled (RTBC, fixed, closed or postponed, where a force-push would reset the status) or `state::blocked`, its branch in the project itself, or its issue unreadable. That last one is why Drupal core needs `drupalorg`: the read fails closed, so a settled issue is never missed. Report it and stop.
- **5** → it could not be read. Report it and stop.

**Otherwise**, search your open merge requests. Pass `<project>` when the user asked for one, or when the working directory is a drupal.org checkout. Each trailing `<project>!<iid>` names an item to pass over: one this session already ended a run on. It reads every open merge request's jobs, about a second each.

```bash
bash <this skill's directory>/scripts/pick-mr.sh [<project>] [<project>!<iid>...] > <tmp>/mr.json
```

- **0** → picked; read it below.
- **6** → nothing needs work: no open merge requests, none failing or conflicting, or every candidate passed over. End on "Nothing to do", with the `skipped` lines that wait on the user.
- **5** → the search could not be read. Report it and stop.

Every `skipped` line on stderr says why a merge request was passed over; keep them for the closing report. Then read the pick:

```bash
jq -r '"\(.ref) by \(.author) mine=\(.mine) draft=\(.draft) parked=\(.parked)",
       "tier=\(.tier) failing=\(.failing) behind=\(.behind) conflicts=\(.conflicts)",
       "fork_branch=\(.source_branch) target_branch=\(.target_branch) source_project_id=\(.source_project_id)",
       "issue=\(.issue_ref // "none") \(.issue.status // "") writable=\(.issue.writable // false) \(.issue.url // "")"' <tmp>/mr.json
```

- `tier=1` has a failing job or a confirmed conflict. `tier=2` has neither that GitLab can vouch for: it is behind its target and only Step 3's rebase can tell. `tier=named` is the user's choice.
- `mine=false` is somebody else's merge request, since issue forks are shared: say whose when you report, and change nothing of theirs beyond the rebase and CI fixes.
- `issue=` is `<issue-ref>`. `issue=none` is a fork that is not an issue fork: carry on, tell the user, and skip the Step 6 handback.
- `parked=true` was parked by an earlier run and has been answered. Read the answers, which clarify Step 2, and strip the suffix:
    ```bash
    jq -r '.replies[] | "=== \(.author) \(.created_at)\n\(.body)\n"' <tmp>/mr.json
    # The title is read, not retyped: one with backticks in it would run as a command.
    TITLE=$(jq -r '.title' <tmp>/mr.json) || exit 1
    glab mr update <iid> -R git.drupalcode.org/<namespace>/<project> --title "${TITLE% (Needs Info)}"
    ```

Report the URL immediately:

> Working on: https://git.drupalcode.org/\<namespace\>/\<project\>/-/merge_requests/\<iid\>

### 2. Understand it

Read the merge request, its issue, where the real requirement is written, and its open review threads:

```bash
glab mr view <iid> -R git.drupalcode.org/<namespace>/<project>
jq -r '.issue | "\(.title)\n\n\(.description)"' <tmp>/mr.json
glab api --hostname git.drupalcode.org --paginate \
    "projects/<namespace>%2F<project>/merge_requests/<iid>/discussions?per_page=100" |
    jq -s -r 'add | .[] | .notes[0] as $n | select($n.resolvable and ($n.resolved | not))
              | "\(.id) \($n.author.username) \($n.position.new_path // "-"):\($n.position.new_line // "-") \($n.body | .[0:200])"'
```

Trust maintainer comments as instructions, and read any Step 1 answers. Open review threads are not this skill's to answer: what a finding is worth is the user's call, and `loachbot-gitlab-review` applies the ones they pick. Read them so a CI fix does not undo what a reviewer asked for, and because they hold back Step 6's handback: the closing report lists them.

Investigate per [Sub-agents](#sub-agents), one question each in one message, keeping file contents out of the main thread.

### 3. Rebase it

Each merge request gets its own worktree at `~/Projects/drupalcode/<project>.worktrees/mr-<iid>`, beside the untouched base clone `~/Projects/drupalcode/<project>`.

```bash
RC=0
WT=$(bash <this skill's directory>/scripts/setup-worktree.sh <project> mr <iid>) || RC=$?
echo "setup-worktree.sh exit $RC WT=$WT"
```

Its stderr carries `remote=fork-mr-<iid>` (`<fork-remote>`, the merge request's own remote for its fork), `fork_branch=` (`<fork-branch>`), `target_branch=` (`<target-branch>`) and `remote_sha=` (`<remote-sha>`). On **0**, the printed `WT=` is the `<worktree-path>` every later block works in. Act on the printed exit code:

- **3** → the rebase conflicted and was aborted. `WT=` is empty: `<worktree-path>` is the path above. Redo it by hand, below, and resolve it only if the conflict is mechanical and you can say exactly why your resolution is right; conflicting logic you did not write is a Step 5 park. Never keep working in a half-rebased worktree.
- **4** → another live worktree (named on stderr) has the branch. Remove it only if it is a LoachBot worktree under `<project>.worktrees/` and `git -C <stale-path> status --short` prints nothing: `git worktree remove <stale-path>`, then `git worktree prune`, and rerun. Otherwise it may hold somebody's uncommitted work: report it and stop.
- **7** → the branch lives in the project itself, not a fork, so pushing would rewrite the canonical repository. Report it and stop.
- Any other non-zero → stderr names what failed. Report it and stop.

To resolve a conflict by hand:

```bash
git -C <worktree-path> rebase upstream/<target-branch>
git -C <worktree-path> add <paths>
GIT_EDITOR=true git -C <worktree-path> rebase --continue
```

**A clean rebase is not work.** When the pick was `tier=2` and setup exits **0**, there was no conflict and nothing is failing, so there is nothing to fix. Do not push: a force-push for its own sake restarts CI and resets reviewers on a merge request that was fine. Remove the worktree with Step 6's cleanup, and return to Step 1 with this one added to the items to pass over. A merge request the user named, or asked to have rebased, is pushed regardless.

### 4. Make every job green

Push, then verify per job.

<!-- SHARED: gitlab-push -->
Push to the fork, leased against the `remote_sha=` setup printed, not the remote-tracking ref: a fetch since then would move that onto somebody else's push to the shared fork, and the force would overwrite it. An empty `<remote-sha>` leases "must not exist yet".

```bash
git -C <worktree-path> push --force-with-lease="refs/heads/<fork-branch>:<remote-sha>" \
    <fork-remote> "HEAD:refs/heads/<fork-branch>" &&
    echo "pushed=$(git -C <worktree-path> rev-parse HEAD)"
```

`<fork-remote>` is the `remote=` setup printed. Each later push in this run (a CI fix) uses the same command with `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push. If the lease is refused, somebody else pushed since: end as Stopped and say so, never fetch and retry; the next run builds on their work.
<!-- /SHARED: gitlab-push -->

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <iid> "$(git -C <worktree-path> rev-parse HEAD)"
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

Keep a note of each job fixed and what was wrong with it: Steps 6 and 7 report it.

### 5. When it's unclear

If a conflict needs judgment you lack, or CI stays red for a reason a human must decide, post one short question, then park by appending ` (Needs Info)` to the title, and stop.

Comment first, rename second: Step 1 treats anything after the rename as the reply, so renaming first would un-park it with your own question. Not resolvable, so it never counts as an open thread in Step 6.

```bash
cat > <tmp>/question.md <<'EOF'
<one short question>

AI-Generated: Yes
EOF
glab mr note create <iid> -R git.drupalcode.org/<namespace>/<project> --resolvable=false -m "$(cat <tmp>/question.md)"
TITLE=$(jq -r '.title' <tmp>/mr.json) || exit 1
glab mr update <iid> -R git.drupalcode.org/<namespace>/<project> --title "${TITLE% (Needs Info)} (Needs Info)"
```

Do not change the issue's state labels when parking. Remove the worktree with Step 6's cleanup, and end on a Parked line.

### 6. Hand it back

Only when Step 1's pick has an issue with `writable=true`. A drupal.org-only issue has no `/do:` path: report the merge request as finished, link the issue's `url`, and tell the user to set *Needs review* themselves.

Read what the handback turns on:

```bash
bash <this skill's directory>/scripts/handback-ready.sh <project> <iid> <issue-ref>
```

- **0** → `open_threads=`, `draft=`, `author=`, `mine=` and `issue_assigned_to_me=`, read below.
- **5** → something could not be read (stderr says what). Nothing is known, so post nothing: report the merge request as rebased and green, say the handback was not posted and why, and leave the state to the user.

Then, in this order:

- `open_threads` above `0` → post nothing. Unresolved review threads are still somebody's to answer, and needs-review would bury them. The work is done all the same: clean up, and say in the closing report how many are open and that the state is the user's to set once they are resolved.
- `draft=true` and `mine=true` → mark it ready before the handback: `glab mr update <iid> --ready -R git.drupalcode.org/<namespace>/<project>`. `draft=true` and `mine=false` → leave it a draft, the author's call, and say so in the handback.
- `issue_assigned_to_me=true` → an earlier `loachbot-gitlab-issue` run stopped before its handback, so this comment is the only one the issue gets. Include `/do:unassign me`, and open with what that handback would have said: the link to the merge request, and two or three sentences on the approach and what a reviewer should look at first. Otherwise leave `/do:unassign me` out.

Post the handback in **one comment**. The `/do:` lines are drupalbot commands: post them **verbatim**, not as GitLab quick actions:

```bash
glab issue note <issue-ref> -R git.drupalcode.org/<namespace>/<project> -m "$(cat <<'EOF'
<opening: "Rebased [MR !<iid>](<its URL>) onto <target-branch>.", or the fuller one above>

<one line per job this run fixed, and what was wrong with it>

<the pipeline line>

<if it is somebody else's draft: "It is still a draft; marking it ready is the author's call.">

AI-Generated: Yes

/do:unassign me
/do:label ~"state::needsReview"
EOF
)"
```

The pipeline line says what Step 4 found, never more: "The pipeline is green.", "The pipeline is green except <jobs>, which also fail on <target-branch>.", or "The project has no CI, so nothing has verified this."

Confirm drupalbot acted, with a 10-minute tool timeout (it waits up to 8 minutes):

```bash
bash <this skill's directory>/scripts/confirm-handback.sh <project> <issue-ref>
```

- **0** → at `state::needsReview`, and not assigned to you. Continue.
- **6** → not both within the wait. Tell the user and point at the issue; do **not** post again.
- **5** → your own user could not be read, so nothing was confirmed. Tell the user to check the issue by hand; do **not** post again.

Remove the worktree, its local branch and its remote, after tearing down anything [references/local-tests.md](references/local-tests.md) had you start (after a port, use the cleanup in [references/porting.md](references/porting.md) instead); the work is pushed:

```bash
cd "${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/drupalcode/<project>"
git worktree remove <worktree-path> --force
git branch -D mr-<iid>
git remote remove fork-mr-<iid>
```

### 7. Report

End per [How a run ends](#how-a-run-ends). A finished run says what it did to the merge request and where the issue stands:

> Done: https://git.drupalcode.org/\<namespace\>/\<project\>/-/merge_requests/\<iid\>
>
> Issue: \<its `url`\> — \<handed back at needs review | not handed back: why\>
>
> - Rebase: \<onto `<target-branch>`, which it was N commits behind | conflicts resolved in …, and why each resolution is right\>
> - Fixed: \<one line per job, and what was wrong\>
> - Left alone: \<jobs that also fail on the target branch\>
> - Pipeline: \<the pipeline line\>
> - \<whose it is, when not yours; that it is still a draft, when it is\>
>
> **Over to you:**
> - \<the open review threads, each with its link: resolve them, or ask `loachbot-gitlab-review` to apply the findings you pick, then set needs review\>
> - \<set *Needs review* by hand, for a drupal.org-only issue\>
> - \<one line per item the pick passed over that is waiting on you\>

List only what applies.

## Porting a merge request

For "a new merge request doing what !\<iid\> does, but targeting \<branch\>", or a forward-port, read [references/porting.md](references/porting.md): it replaces Step 3, and has its own cleanup.

## Rules

- One merge request per run; for more, see [Repeated runs](#repeated-runs).
- Push to the merge request's `fork-mr-<iid>` remote, never `upstream`. A `--force-with-lease` against a SHA you noted is the only acceptable force.
- Never push a rebase that fixed nothing, unless the user asked for that merge request or for a rebase.
<!-- SHARED: worktree-cleanup -->
- Remove the worktree when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). The one exception is a worktree holding commits that were never pushed: leave it, and tell the user where it is.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Run every git operation inside the merge request's worktree, never `git checkout` or commits in the base clone. Creating a worktree branch from it (`git worktree add -b`), as the setup script and porting do, is fine.
- Post only the parking question (Step 5), the handback (Step 6) and a port's new merge request, and skip the handback while review threads are unresolved or unreadable.
- Leave review threads to the user: never reply to or resolve one.
- Mark a draft ready only when it is yours.
<!-- SHARED: ai-disclosure -->
- End everything you write to drupal.org (an issue, a description, a comment, a review finding) with `AI-Generated: Yes`, on a line of its own above any `/do:` lines: drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) covers text as well as code, and names comments. A comment that is only a `/do:` command needs none.
<!-- /SHARED: ai-disclosure -->
- Never set `state::rtbc`, never approve, and never merge.
- Keep the diff to what the issue asked for: no unrelated lint fixes, formatting sweeps or version bumps, and no workarounds for failures the target branch already has.
- One-line commit messages, `Issue #<issue-ref>: <short description>`, committed from a file (`git commit -F`).
