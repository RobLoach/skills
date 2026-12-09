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

The `bash` blocks below are templates: substitute `<owner>`, `<repo>` and `<number>`, and adapt them to the repository.

Each block runs in a fresh shell: variables and `cd` from an earlier block are gone, and a sub-agent may not keep the working directory either. So a step that sets something up prints it, and later blocks name it as a `<placeholder>` (`<worktree-path>`, `<pr-number>`) to replace with the literal value printed, never a shell variable.

`<tmp>` is a per-run `mktemp -d` directory; runs may overlap, so never use a fixed `/tmp` path.

Text you compose (a title, a comment, a description, a commit message) reaches a command through a file written with a quoted heredoc (`<<'EOF'`), never typed inside double quotes: the shell runs anything in backticks or `$(…)` there, and Markdown is full of backticks. Text that already exists, such as a title, is read into a variable, not retyped.

Longer sequences live in `scripts/` beside this `SKILL.md`, run as `bash <this skill's directory>/scripts/<name>.sh`; each header documents arguments and exit codes.
<!-- /SHARED: conventions -->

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

<!-- SHARED: parking -->
## Parking

To park an item, post one short question naming what you need, then append ` (Needs Info)` to its title, and stop without un-assigning or marking it ready. Comment first, rename second: `check-parked.sh` treats anything after the rename as the reply, so renaming first would let your own question un-park it in a loop. End the question with the `<!-- loachbot:parked -->` marker, which GitHub hides: the bot posts as you, and the marker is how your own question is told apart from your instructions on a later run. Issues and Pull Requests share these endpoints:

```bash
cat > <tmp>/question.md <<'EOF'
<one short question>

<!-- loachbot:parked -->
EOF
gh api -X POST "repos/<owner>/<repo>/issues/<number>/comments" -F body=@<tmp>/question.md --jq '.html_url'
# The title is read, not retyped: one with backticks in it would run as a command.
TITLE=$(gh api "repos/<owner>/<repo>/issues/<number>" --jq '.title') || exit 1
gh api -X PATCH "repos/<owner>/<repo>/issues/<number>" -f title="${TITLE% (Needs Info)} (Needs Info)" --jq '.title'
```

When the pick reports `parked=true`, the item was parked and has since been answered. Strip the suffix before working on it:

```bash
TITLE=$(gh api "repos/<owner>/<repo>/issues/<number>" --jq '.title') || exit 1
gh api -X PATCH "repos/<owner>/<repo>/issues/<number>" -f title="${TITLE% (Needs Info)}" --jq '.title'
```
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

It takes issues somebody has commented on first, most recently updated first, then untouched ones oldest first: a plan is worked in the order it was filed, and a comment pulls an issue forward. Every `skipped` line on stderr says why an issue was passed over (parked with no answer, blocked by an open issue, no longer yours); keep them for the closing report.

- **0** → picked: `repo=`, `number=`, `url=` and `title=`. With `parked=true` the `replies:` below them, yours only, are clarification for Step 2; strip the suffix ([Parking](#parking)).
- **6** → nothing to pick. End on "Nothing to do", with the `skipped` lines that wait on the user.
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
<!-- SHARED: github-worktree-exit-9 -->
- **5** → the base clone's `origin` is not `<owner>/<repo>` (stderr shows the URL), e.g. the user's clone of a fork. Report it and stop; never re-point or rename the user's remotes.
- **9** → a submodule could not be fetched (stderr names it); the worktree is still usable. If the work does not touch that submodule, continue without it. Otherwise [park](#parking) it, naming the submodule.
- Any other non-zero → stderr names the failing command. Report it and stop; do not force through.
<!-- /SHARED: github-worktree-exit-9 -->

Make the change, delegating per [Sub-agents](#sub-agents) with `<worktree-path>` and the command that proves the fix. Test where possible, then review `git status --short` and stage only the files the fix meant to change: delete stray artifacts (screenshots, test output) or leave them untracked, never commit them.

```bash
cat > <tmp>/commit-message.txt <<'EOF'
<one-line message>
EOF
cd <worktree-path> || exit 1
git add <paths>
if ! git diff --cached --quiet; then
    git commit -F <tmp>/commit-message.txt
# A run that stopped on pending CI already pushed the fix, so the resumed branch has it.
# A failed count is an error, not "no commits": it would hide that earlier fix.
elif ! AHEAD=$(git rev-list --count "origin/<default-branch>..HEAD"); then
    echo "cannot count the branch's commits; report it and stop" >&2
elif [ "$AHEAD" -ne 0 ]; then
    echo "nothing new staged: the branch already carries an earlier run's fix"
else
    echo "nothing staged: no code change was needed"
fi
```

If the count failed, report it and stop. If the branch already carries an earlier run's fix, continue to the push below; it reuses that run's PR and re-checks CI. If nothing was staged and the branch has no commits of its own (already fixed, or a question rather than a defect), open no Pull Request. [Park](#parking) it with a comment saying what you found, so a human decides whether to close it.

Write the Pull Request's title and body, then push and make sure a PR exists:

```bash
cat > <tmp>/pr-title.txt <<'EOF'
<title>
EOF
cat > <tmp>/pr-body.md <<'EOF'
<one short paragraph: what changed and why>

Fixes #<number>
EOF
```

```bash
cd <worktree-path> || exit 1
# Only the issue's own branch is the bot's to rewrite.
if [ "$(git branch --show-current)" != "fix/issue-<number>" ]; then
    echo "not on fix/issue-<number>; refusing to push" >&2
    exit 1
fi
# Forced, since setup's rebase rewrites history, but leased against <remote-sha> from
# setup rather than origin/fix/issue-<number>, which any fetch since moves onto a
# human's push. An empty <remote-sha> leases "must not exist yet".
git push --force-with-lease="refs/heads/fix/issue-<number>:<remote-sha>" \
    origin "HEAD:refs/heads/fix/issue-<number>" || exit 1
echo "pushed=$(git rev-parse HEAD)"

# Reuse an open PR from an earlier run. Keep `--head` a bare branch name; the
# `<owner>:<branch>` form matches nothing here. A bare name also matches a fork's
# same-named branch, so skip cross-repository PRs. A failed read is not "no PR": it
# would open a duplicate.
if ! PR_NUMBER=$(gh pr list --repo <owner>/<repo> --head fix/issue-<number> --state open --json number,isCrossRepository --jq 'map(select(.isCrossRepository | not))[0].number // ""'); then
    echo "cannot list open PRs; report it and stop" >&2
    exit 1
fi
if [ -z "$PR_NUMBER" ]; then
    # Prints the PR URL.
    PR_URL=$(gh pr create --repo <owner>/<repo> --head fix/issue-<number> --base <default-branch> \
        --title "$(cat <tmp>/pr-title.txt)" --body-file <tmp>/pr-body.md --assignee @me)
    PR_NUMBER=${PR_URL##*/}
fi
case "$PR_NUMBER" in
    '' | *[!0-9]*) echo "no PR number (got '$PR_NUMBER'); report it and stop" >&2; exit 1 ;;
esac
echo "pr_number=$PR_NUMBER"
```

Note `pr_number=` as `<pr-number>`. Each later push in this run (a CI fix) uses the second block again with `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push. If the lease is refused, someone else pushed to the branch: report it and stop, never fetch and retry. If no PR number was printed, report it and stop. If the push fails for lack of access, [park](#parking) it; it is a permissions problem for a human, not a reason to fork.

Verify CI:

```bash
# The pushed SHA keeps the previous commit's green checks from passing for this one.
bash <this skill's directory>/scripts/wait-for-checks.sh <owner> <repo> <pr-number> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: github-wait-for-checks -->
Run it with a 10-minute tool timeout (600000 ms): it ends within `LOACHBOT_CHECKS_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code.

- **0** → passed, or no CI. Read its stderr for the closing report: `no checks registered` means nothing verified this change, and `soft-failed steps` lists steps that failed under `continue-on-error` while their check stayed green. Fix a soft-failed step only if this change caused it. Continue.
- **8** → still pending, or status unreadable (stderr says which), when the call ended. Run it again; after three runs, end the run as Stopped with the pending checks and the PR URL, without un-assigning or marking ready; a later run picks it up.
- **1** → a check failed. Get the run id from `gh pr checks <pr-number> --repo <owner>/<repo> --json name,state,link`, read `gh run view <run-id> --repo <owner>/<repo> --log-failed`, fix and push as above. At most two attempts, never un-assigning or marking ready while red; if still red or it needs human judgment, [park](#parking) it, naming the failing checks.
- **7** → nothing failed, but a check was cancelled or is waiting on approval (action required); there is no log to fix. Once per run, re-run each such run (id from the same `link`) with `gh run rerun <run-id> --repo <owner>/<repo>` and wait again. If it returns 7 again, end the run as Stopped with the checks and the PR URL, without un-assigning or marking ready.
<!-- /SHARED: github-wait-for-checks -->

### 4. Un-assign and clean up

Un-assign silently, then remove the worktree and its already-pushed local branch:

```bash
gh issue edit <number> --repo <owner>/<repo> --remove-assignee @me
BASE="${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/<owner>/<repo>"
git -C "$BASE" worktree remove <worktree-path> --force
git -C "$BASE" branch -D fix/issue-<number>
```

A run that ends Parked or Stopped stays assigned, and removes its worktree with the last three lines.

### 5. Report

End per [How a run ends](#how-a-run-ends). A finished run says what it did and what is left:

> Done: https://github.com/<owner>/<repo>/pull/<pr-number>
>
> Issue: https://github.com/<owner>/<repo>/issues/<number>
>
> \<one or two sentences: what changed, and how it was verified\>
>
> CI: \<passed | no checks registered, so nothing verified this | passed, with soft-failed steps: …\>
>
> **Over to you:**
> - [ ] Review the Pull Request; for changes, comment inline and set it back to Draft
> - \<one line per thing you noticed and deliberately left out of scope\>
> - \<one line per item the pick passed over that is waiting on you\>

List only what is outstanding; only the first item appears every run.

## Rules

- One issue per run; for more, see [Repeated runs](#repeated-runs).
- Never comment except to ask for clarification; when the task is unclear, [park](#parking) it.
- Run all git operations for an issue inside its worktree; never `git checkout` or commit in the base clone, which stays on the default branch.
- Push only to `fix/issue-<number>`, leased against the SHA setup printed or your own last push.
<!-- SHARED: worktree-cleanup -->
- Remove the worktree when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). The one exception is a worktree holding commits that were never pushed: leave it, and tell the user where it is.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
