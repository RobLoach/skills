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
- `<project>` is a machine name like `ai_ckeditor`, never `project/ai_ckeditor`, and `<namespace>` is `project`; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH` for projects whose issues never moved to GitLab, Drupal core among them; reads need no login. Without it, the issue behind those merge requests cannot be read.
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
- **6** → nothing needs work: no open merge requests, none failing or conflicting, or every candidate passed over. End on "Nothing to do".
- **5** → the search could not be read. Report it and stop.

Every `skipped` line on stderr says why a merge request was passed over; count them for the closing report. Then read the pick:

```bash
jq -r '"\(.ref) by \(.author) mine=\(.mine) draft=\(.draft) parked=\(.parked)",
       "tier=\(.tier) failing=\(.failing) behind=\(.behind) conflicts=\(.conflicts)",
       "fork_branch=\(.source_branch) target_branch=\(.target_branch) source_project_id=\(.source_project_id)",
       "issue=\(.issue_ref // "none") \(.issue.status // "") writable=\(.issue.writable // false) \(.issue.url // "")"' <tmp>/mr.json
```

- `tier=1` has a failing job or a confirmed conflict. `tier=2` has neither that GitLab can vouch for: it is behind its target and only Step 3's rebase can tell. `tier=named` is the user's choice.
- `mine=false` is somebody else's merge request, since issue forks are shared: say whose when you report, and change nothing of theirs beyond the rebase and CI fixes.
- `issue=` is `<issue-ref>`. `issue=none` is a fork that is not an issue fork: carry on, tell the user, and skip the Step 6 handback.
- `parked=true` was parked by an earlier run and has been answered. Read the answers, which clarify Step 2, and lift the park:
    ```bash
    jq -r '.replies[] | "=== \(.author) \(.created_at)\n\(.body)\n"' <tmp>/mr.json
    bash <this skill's directory>/scripts/park-mr.sh <project> <iid> --lift
    ```
    Exit **5**, or any other non-zero, means the title is unchanged: report it and stop.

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
- **4** → another live worktree has the branch, or an earlier run's worktree or branch holds commits on no remote; stderr names it. Report it and stop, never removing it by hand: it may be the only copy of somebody's work. `loachbot-cleanup` clears what is safe to lose.
- **7** → the branch lives in the project itself, not a fork, so pushing would rewrite the canonical repository. Report it and stop.
- Any other non-zero → stderr names what failed. Report it and stop.

To resolve a conflict by hand:

```bash
git -C <worktree-path> rebase upstream/<target-branch>
git -C <worktree-path> add <paths>
GIT_EDITOR=true git -C <worktree-path> rebase --continue
```

**A clean rebase is not work.** When the pick was `tier=2` and setup exits **0**, there was no conflict and nothing is failing, so there is nothing to fix. Do not push: a force-push for its own sake restarts CI and resets reviewers on a merge request that was fine. Tear down the worktree as in Step 6, and return to Step 1 with this one added to the items to pass over. A merge request the user named, or asked to have rebased, is pushed regardless.

### 4. Make every job green

Push, then verify per job.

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

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <iid> "$(git -C <worktree-path> rev-parse HEAD)"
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

After two failed attempts, park per Step 5. After **7** or **8**, end as Stopped without handing back.

Keep a note of each job fixed and what was wrong with it: Steps 6 and 7 report it.

### 5. When it's unclear

If a conflict needs judgment you lack, or CI stays red for a reason a human must decide, park it on one short question and stop:

```bash
cat > <tmp>/question.md <<'EOF'
<one short question>
EOF
bash <this skill's directory>/scripts/park-mr.sh <project> <iid> <tmp>/question.md
```

It posts the question as a note that is not resolvable, so it never counts as an open thread in Step 6, then appends ` (Needs Info)` to the title. The issue's state labels stay as they are.

- **0** → parked. Tear down the worktree as in Step 6, and end on a Parked line.
- **5** → the title could not be read, and nothing was posted. Report it and stop.
- Any other non-zero → a write failed, and stderr says whether the question was posted. Report it and stop; never run it again, which would post the question twice.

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

`<the pipeline line>` is the `report:` sentence Step 4's wait printed, verbatim.

Confirm drupalbot acted, with a 10-minute tool timeout (it waits up to 8 minutes):

```bash
bash <this skill's directory>/scripts/confirm-handback.sh <project> <issue-ref>
```

- **0** → at `state::needsReview`, and not assigned to you. Continue.
- **6** → not both within the wait. Tell the user and point at the issue; do **not** post again.
- **5** → your own user could not be read, so nothing was confirmed. Tell the user to check the issue by hand; do **not** post again.

Tear down the worktree, after stopping anything [references/local-tests.md](references/local-tests.md) had you start (after a port, use the teardown in [references/porting.md](references/porting.md) instead):

<!-- SHARED: teardown -->
```bash
bash <this skill's directory>/scripts/teardown-worktree.sh <worktree-path>
```

- **0** → the worktree, its local branch and its fork remote are gone.
- **7** → kept, and stderr says why: usually commits that were never pushed. Leave it, and tell the user where it is.
- Any other non-zero → stderr names the git command that failed. Report it; remove nothing by hand.
<!-- /SHARED: teardown -->

### 7. Report

End per [How a run ends](#how-a-run-ends). `Done` links the merge request. `Next` is the first of these that applies: resolve the open review threads, each linked, or have `loachbot-gitlab-review` apply the findings you pick, then set needs review; set *Needs review* by hand, for a drupal.org-only issue; nothing, it is handed back and waits on a reviewer. This skill's own lines:

> Issue: \<its `url`\> — \<handed back at needs review | not handed back: why\>
>
> Rebase: \<onto `<target-branch>`, which it was N commits behind | conflicts resolved in …, and why each resolution is right\>
>
> Fixed: \<one line per job, and what was wrong\>
>
> Left alone: \<jobs that also fail on the target branch\>
>
> \<whose it is, when not yours; that it is still a draft, when it is\>

## Porting a merge request

For "a new merge request doing what !\<iid\> does, but targeting \<branch\>", or a forward-port, read [references/porting.md](references/porting.md): it replaces Step 3, and has its own teardown.

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- One merge request per run; for several, read [references/repeated-runs.md](references/repeated-runs.md) first.
- Push to the merge request's `fork-mr-<iid>` remote, never `upstream`. A `--force-with-lease` against a SHA you noted is the only acceptable force.
- Never push a rebase that fixed nothing, unless the user asked for that merge request or for a rebase.
<!-- SHARED: worktree-cleanup -->
- Tear the worktree down when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). Only through `teardown-worktree.sh`, never by hand: what it keeps holds commits that were never pushed.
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
