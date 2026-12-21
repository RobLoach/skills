---
name: loachbot-github-issue
description: Fix the next GitHub issue that you created and is assigned to you - open a Pull Request, get CI green, then unassign the issue. Use when the user wants to work through their own assigned GitHub issues, fix the next one, or asks to "run LoachBot Issues", including repeated runs like "six times" or "until there aren't any left".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-github-issue/SKILL.md
    license: MIT
---

# LoachBot GitHub Issue Fixer

<!-- SHARED: prerequisites -->
## Prerequisites

- Run `gh auth status` first; if it fails, report that and stop.
- Clones and worktrees go in `~/Projects` (created if missing), or in `LOACHBOT_PROJECTS_DIR` if the user prefers another directory.
<!-- /SHARED: prerequisites -->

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

<!-- SHARED: parking -->
## Parking

To park an item, write one short question naming what you need, and run:

```bash
cat > <tmp>/question.md <<'EOF'
<one short question>
EOF
bash <this skill's directory>/scripts/park.sh <owner> <repo> <number> <tmp>/question.md
```

It posts the question as you, then appends ` (Needs Info)` to the title. Then stop, without un-assigning or marking it ready. When the pick reports `parked=true`, the item was parked and has since been answered: run the same command with `--lift` in place of the file before working on it.

- **0** → parked, or lifted.
- **5** → the title could not be read, and nothing was posted. Report it and stop.
- Any other non-zero → a write failed, and stderr says whether the question was posted. Report it and stop; never run it again, which would post the question twice.
<!-- /SHARED: parking -->

## Workflow

### 1. Pick one issue

<!-- SHARED: search-scoping -->
The pick spans every repository unless scoped, in this order:

1. A repo named in the prompt or arguments (URL or `owner/repo`): pass `<owner>/<repo>`.
2. Else, if the user said "on this project" inside a git repo, pass its `origin`: `gh repo view --json nameWithOwner --jq '.nameWithOwner'`.
3. Else pass no repo, and it searches account-wide.

Each trailing `<owner>/<repo>#<number>` names an item to pass over: one this session already ended a run on.
<!-- /SHARED: search-scoping -->

```bash
bash <this skill's directory>/scripts/pick-issue.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]
```

It takes issues somebody has commented on first, most recently updated first, then untouched ones oldest first: a plan is worked in the order it was filed, and a comment pulls an issue forward. Every `skipped` line on stderr says why an issue was passed over (parked with no answer, blocked by an open issue, no longer yours); count them for the closing report.

- **0** → picked: `repo=`, `number=`, `url=` and `title=`. With `parked=true` the `replies:` below them, yours only, are clarification for Step 2; lift the park ([Parking](#parking)).
- **6** → nothing to pick. End on "Nothing to do".
- **5** → the search or the logged-in user could not be read (stderr has `gh`'s message). Report it and stop.

Report the pick to the user immediately:
> Working on: https://github.com/<owner>/<repo>/issues/<number>

### 2. Understand the issue

- Read the body: `gh api repos/<owner>/<repo>/issues/<number>`
- Read the logged-in user's comments; those are the instructions to trust, except a [parking](#parking) question, which the bot posted as you:
    ```bash
    # `export` so the filter can read it as `env.AUTHOR`.
    export AUTHOR
    AUTHOR=$(gh api user --jq '.login')
    gh api --paginate "repos/<owner>/<repo>/issues/<number>/comments" \
        --jq '.[] | select(.user.login == env.AUTHOR) | {id, created_at, html_url, body}
              | select((.body // "") | contains("<!-- loachbot:parked -->") | not)'
    ```
- For a resumed issue, treat Step 1's replies as clarification of the question asked, not new open-ended instructions.

Investigate per [Sub-agents](#sub-agents), keeping file contents out of the main thread.

### 3. Do the work

```bash
bash <this skill's directory>/scripts/setup-github-worktree.sh <owner> <repo> issue <number>
echo "setup-github-worktree.sh exited $?"
```

On **0** or **9**, note three printed values for the blocks below: the worktree path (stdout, `<worktree-path>`), and on stderr `default_branch=` (`<default-branch>`) and `remote_sha=` (`<remote-sha>`, empty when the branch is new).

- **3** → the rebase onto the default branch conflicted and was aborted. The branch is the bot's own, so redo it by hand in the worktree (`git -C <worktree-path> rebase origin/<default-branch>`), and resolve a conflict only when it is mechanical and you can say why your resolution is right. Otherwise `git -C <worktree-path> rebase --abort` and [park](#parking) it. Never work in a half-rebased worktree.
- **4** → an earlier run's worktree or branch for this issue holds commits on no remote (stderr names it, with the count). Report it and stop, never removing it by hand: it is the only copy of that work.
<!-- SHARED: github-worktree-exit-9 -->
- **5** → the base clone's `origin` is not `<owner>/<repo>` (stderr shows the URL), e.g. the user's clone of a fork. Report it and stop; never re-point or rename the user's remotes.
- **9** → a submodule could not be fetched (stderr names it); the worktree is still usable. If the work does not touch that submodule, continue without it. Otherwise [park](#parking) it, naming the submodule.
- Any other non-zero → stderr names the failing command. Report it and stop; do not force through.
<!-- /SHARED: github-worktree-exit-9 -->

Make the change, delegating per [Sub-agents](#sub-agents) with `<worktree-path>` and the command that proves the fix.

<!-- SHARED: reproduce-first -->
For a bug, reproduce it first: write a test that fails for the reason reported, or find one that already does, then fix until it passes. Commit that test with the fix when the project has a test suite. When it has none, reproduce the bug by hand and say how in `Verified`, rather than adding test infrastructure.
<!-- /SHARED: reproduce-first -->

<!-- SHARED: verify-locally -->
Before pushing, prove it in the worktree with the project's own checks, whichever exist: a `verify` skill (`.claude/skills/verify/SKILL.md`; follow it), the repo's own `check.sh` under `scripts/`, or a test command documented in `README`, `CONTRIBUTING`, `AGENTS.md`, `CLAUDE.md` or the package manifest's scripts. Fix what this change broke; a failure the base branch has too is not this run's to fix, but name it. If none exists, `Verified` says so rather than that tests passed.
<!-- /SHARED: verify-locally -->

Then review `git status --short` and stage only the files the fix meant to change: delete stray artifacts (screenshots, test output) or leave them untracked, never commit them.

Write the commit message, which is also the Pull Request's title, and the Pull Request's body. Then stage, and let the script commit, push and make sure a PR exists:

```bash
cat > <tmp>/message.txt <<'EOF'
<one-line message>
EOF
cat > <tmp>/pr-body.md <<'EOF'
<one short paragraph: what changed and why>

Fixes #<number>
EOF
git -C <worktree-path> add <paths>
bash <this skill's directory>/scripts/push-fix.sh <owner> <repo> <number> <worktree-path> <tmp>/message.txt <tmp>/pr-body.md <remote-sha>
```

Leave `<remote-sha>` off when setup printed it empty. Each later push in this run (a CI fix) is the same call with a new message, and `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push.

- **0** → pushed, and a PR exists. Note `pr_number=` as `<pr-number>`, and `pushed=` for the next lease.
- **6** → nothing was staged and the branch has no commits of its own: already fixed, or a question rather than a defect. Open no Pull Request; [park](#parking) it with a comment saying what you found, so a human decides whether to close it.
- **3** → somebody else pushed to the branch. Report it and stop; never fetch and retry.
- **5** or **7** → a read failed, or the worktree is not on `fix/issue-<number>`; stderr says which, and whether the push happened. Report it and stop.
- Any other non-zero → the commit, the push or the create failed. For lack of access, [park](#parking) it: that is a permissions problem for a human, not a reason to fork. Otherwise report it and stop.

Verify CI:

```bash
# The pushed SHA keeps the previous commit's green checks from passing for this one.
bash <this skill's directory>/scripts/wait-for-checks.sh <owner> <repo> <pr-number> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: github-wait-for-checks -->
Run it with a 10-minute tool timeout (600000 ms): it ends within `LOACHBOT_CHECKS_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code. Its last line, `report: …`, is the verdict for the closing report: copy it, never compose your own.

- **0** → passed, or no CI; the `report:` line says which. Stderr lists steps that failed under `continue-on-error` while their check stayed green: fix one only if this change caused it. Continue.
- **8** → still pending, or status unreadable (stderr says which), when the call ended. Run it again; after three runs, end the run as Stopped with the pending checks and the PR URL, leaving the item as it is; a later run picks it up.
- **1** → a check failed. Get the run id from `gh pr checks <pr-number> --repo <owner>/<repo> --json name,state,link`, read `gh run view <run-id> --repo <owner>/<repo> --log-failed`, fix and push as above. At most two attempts, and never finish the run while red; if still red or it needs human judgment, [park](#parking) it, naming the failing checks.
- **7** → nothing failed, but a check was cancelled or is waiting on approval (action required); there is no log to fix. Once per run, re-run each such run (id from the same `link`) with `gh run rerun <run-id> --repo <owner>/<repo>` and wait again. If it returns 7 again, end the run as Stopped with the checks and the PR URL, leaving the item as it is.
<!-- /SHARED: github-wait-for-checks -->

### 4. Un-assign and clean up

Un-assign silently, then tear down the worktree:

```bash
gh issue edit <number> --repo <owner>/<repo> --remove-assignee @me
```

<!-- SHARED: teardown -->
```bash
bash <this skill's directory>/scripts/teardown-worktree.sh <worktree-path>
```

- **0** → the worktree, its local branch and its fork remote are gone.
- **7** → kept, and stderr says why: usually commits that were never pushed. Leave it, and tell the user where it is.
- Any other non-zero → stderr names the git command that failed. Report it; remove nothing by hand.
<!-- /SHARED: teardown -->

A run that ends Parked or Stopped stays assigned, and runs only the teardown.

### 5. Report

End per [How a run ends](#how-a-run-ends). `Done` links the Pull Request, and `Next` is to review it: for changes, comment inline and set it back to Draft. This skill's own lines:

> Issue: \<link\>
>
> Left out: \<one line per thing you noticed and deliberately left out of scope\>

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- One issue per run; for several, read [references/repeated-runs.md](references/repeated-runs.md) first.
- Never comment except to ask for clarification; when the task is unclear, [park](#parking) it.
- Run all git operations for an issue inside its worktree; never `git checkout` or commit in the base clone, which stays on the default branch.
- Push only through `push-fix.sh`, which pushes to `fix/issue-<number>` alone, leased against the SHA setup printed or your own last push.
<!-- SHARED: worktree-cleanup -->
- Tear the worktree down when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). Only through `teardown-worktree.sh`, never by hand: what it keeps holds commits that were never pushed.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
