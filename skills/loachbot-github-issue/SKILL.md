---
name: loachbot-github-issue
description: Fix the most recently updated GitHub issue that you created and is assigned to you - open a Pull Request, get CI green, then unassign the issue. Use when the user wants to work through their own assigned GitHub issues, fix the next one, or asks to "run LoachBot Issues", including repeated runs like "six times" or "until there aren't any left".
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

Longer sequences live in `scripts/` beside this `SKILL.md`, run as `bash <this skill's directory>/scripts/<name>.sh`; each header documents arguments and exit codes.
<!-- /SHARED: conventions -->

<!-- SHARED: sub-agents -->
## Sub-agents

Delegate by default. The main thread picks the work, runs `gh`/`glab` and `git`, and reports to the user; sub-agents read, search, edit, and run builds, tests and linters.

Launch read-only sub-agents together in one message; they cannot collide. Keep sequential only writes (`git`, builds, formatters, codegen) and sub-agents that need an earlier answer.

Sub-agents start empty, so every prompt carries:

1. The absolute path to work in.
2. The outcome, not a hint.
3. Constraints the code does not show.
4. The command that proves the work; iterate until it passes.
5. What to report: files touched, output, anything left undone.
6. "Do not commit, push, or open a Pull Request."

Verify what matters in a report: read the diff or re-run the command. Wait for every sub-agent you launched before reporting, and tell sub-agents that launch their own helpers to do the same.
<!-- /SHARED: sub-agents -->

<!-- SHARED: repeated-runs -->
## Repeated runs

When the user asks for several runs ("five times", "until there aren't any left", "a sub-agent for each"):

1. Run them one at a time, never overlapping: search results lag, so overlapping runs pick the same item.
2. With sub-agents, give each run its own, launched only after the previous one has reported. Its prompt carries the skill name and arguments, "Follow the skill from Step 1", the items earlier runs already handled or parked (to skip), and "Wait for your own sub-agents to finish before reporting".
3. Stop early on "Nothing to do".
4. Finish with one table: run, item, outcome (done, parked, nothing to do), link, and what is waiting on the user. Then say how many runs completed out of how many asked.
<!-- /SHARED: repeated-runs -->

<!-- SHARED: parking -->
## Parking

To park an item, post one short question naming what you need, then append ` (Needs Info)` to its title, and stop without un-assigning or marking it ready. Comment first, rename second: `check-parked.sh` treats anything after the rename as the reply, so renaming first would let your own question un-park it in a loop. End the question with the `<!-- loachbot:parked -->` marker, which GitHub hides: the bot posts as you, and the marker is how your own question is told apart from your instructions on a later run. Issues and Pull Requests share these endpoints:

```bash
gh api -X POST "repos/<owner>/<repo>/issues/<number>/comments" -f body="<one short question> <!-- loachbot:parked -->"
gh api -X PATCH "repos/<owner>/<repo>/issues/<number>" -f title="<original title> (Needs Info)"
```

Once `check-parked.sh` reports an answer, strip the suffix before working on the item:

```bash
gh api -X PATCH "repos/<owner>/<repo>/issues/<number>" -f title="<title without ' (Needs Info)'>"
```
<!-- /SHARED: parking -->

## Workflow

### 1. Find one actionable issue

<!-- SHARED: search-scoping -->
The search spans every repository unless scoped, in this order:

1. A repo named in the prompt or arguments (URL or `owner/repo`): add `--repo <owner>/<repo>`.
2. Else, if the user said "on this project" inside a git repo, add `--repo` for its `origin`: `gh repo view --json nameWithOwner --jq '.nameWithOwner'`.
3. Else search account-wide, as below.
<!-- /SHARED: search-scoping -->

```bash
# Issues created by and assigned to me, newest activity first.
gh search issues --author=@me --assignee=@me --state=open --sort=updated --limit=30 \
    --json number,title,url,repository \
    --jq '.[] | {number, title, url, repo: .repository.nameWithOwner}'
```

If none are found, report "Nothing to do" and stop.

Walk the issues newest first. A title without ` (Needs Info)` is actionable. One with it was [parked](#parking); check for answers:

```bash
bash <this skill's directory>/scripts/check-parked.sh <owner> <repo> <number>
```

- **0** → answered; the printed replies, yours only, are clarification for Step 2. Actionable.
- **6** → no answer from you yet (other users' comments do not count). Skip it.
- **5** → the issue or the logged-in user could not be read, or the suffix was added by hand. Skip it and tell the user.

Pick the first actionable issue; if there is none, report "Nothing to do" and stop.

Search results lag, so confirm the pick is still open and assigned to you:

```bash
gh api "repos/<owner>/<repo>/issues/<number>" --jq '{state, assignees: [.assignees[].login]}'
```

If it is not `open` or you are not an assignee, try the next candidate.

If the pick was parked, strip the suffix ([Parking](#parking)).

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
- For a resumed issue, treat Step 1's answers as clarification of the question asked, not new open-ended instructions.

Investigate through parallel sub-agents, keeping file contents out of the main thread (see [Sub-agents](#sub-agents)).

### 3. Do the work

```bash
bash <this skill's directory>/scripts/setup-github-worktree.sh <owner> <repo> issue <number>
echo "setup-github-worktree.sh exited $?"
```

On **0** or **9**, note three printed values for the blocks below: the worktree path (stdout, `<worktree-path>`), and on stderr `default_branch=` (`<default-branch>`) and `remote_sha=` (`<remote-sha>`, empty when the branch is new).

- **3** → the rebase conflicted and was aborted. [Park](#parking) it; never work in a half-rebased worktree.
<!-- SHARED: github-worktree-exit-9 -->
- **5** → the base clone's `origin` is not `<owner>/<repo>` (stderr shows the URL), e.g. the user's clone of a fork. Report it and stop; never re-point or rename the user's remotes.
- **9** → a submodule could not be fetched (stderr names it); the worktree is still usable. If the work does not touch that submodule, continue without it. Otherwise [park](#parking) it, naming the submodule.
- Any other non-zero → stderr names the failing command. Report it and stop; do not force through.
<!-- /SHARED: github-worktree-exit-9 -->

Delegate the implementation per [Sub-agents](#sub-agents), passing `<worktree-path>` and the command that proves the fix. Test where possible, then review `git status --short` and stage only the files the fix meant to change: delete stray artifacts (screenshots, test output) or leave them untracked, never commit them.

```bash
cd <worktree-path> || exit 1
git add <paths>
if ! git diff --cached --quiet; then
    git commit -m "<one-line message>"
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

Push and make sure a PR exists:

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
    # Body: one short paragraph, then "Fixes #<number>". Prints the PR URL.
    PR_URL=$(gh pr create --repo <owner>/<repo> --head fix/issue-<number> --base <default-branch> \
        --title "<title>" --body "<body>" --assignee @me)
    PR_NUMBER=${PR_URL##*/}
fi
case "$PR_NUMBER" in
    '' | *[!0-9]*) echo "no PR number (got '$PR_NUMBER'); report it and stop" >&2; exit 1 ;;
esac
echo "pr_number=$PR_NUMBER"
```

Note `pr_number=` as `<pr-number>`. Each later push in this run (a CI fix) uses this block again with `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push. If the lease is refused, someone else pushed to the branch: report it and stop, never fetch and retry. If no PR number was printed, report it and stop. If the push fails for lack of access, [park](#parking) it; it is a permissions problem for a human, not a reason to fork.

Verify CI:

```bash
# The pushed SHA keeps the previous commit's green checks from passing for this one.
bash <this skill's directory>/scripts/wait-for-checks.sh <owner> <repo> <pr-number> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: github-wait-for-checks -->
Run it with a 600000 ms tool timeout: it ends within `LOACHBOT_CHECKS_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code.

- **0** → passed, or no CI. Continue.
- **8** → still pending, or status unreadable (stderr says which), when the call ended. Run it again; after three runs, report the pending checks and the PR URL, then stop without un-assigning or marking ready; a later run picks it up.
- **1** → a check failed. Get the run id from `gh pr checks <pr-number> --repo <owner>/<repo> --json name,state,link`, read `gh run view <run-id> --repo <owner>/<repo> --log-failed`, fix and push as above. At most two attempts, never un-assigning or marking ready while red; if still red or it needs human judgment, [park](#parking) it, naming the failing checks.
- **7** → nothing failed, but a check was cancelled or is waiting on approval (action required); there is no log to fix. Once per run, re-run each such run (id from the same `link`) with `gh run rerun <run-id> --repo <owner>/<repo>` and wait again. If it returns 7 again, report the checks and the PR URL, then stop without un-assigning or marking ready.
<!-- /SHARED: github-wait-for-checks -->

### 4. Un-assign when done

Un-assign silently, then remove the worktree and its already-pushed local branch:

```bash
gh issue edit <number> --repo <owner>/<repo> --remove-assignee @me
BASE="${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/<owner>/<repo>"
git -C "$BASE" worktree remove <worktree-path> --force
git -C "$BASE" branch -D fix/issue-<number>
```

Report the PR to the user:
> Done: https://github.com/<owner>/<repo>/pull/<pr-number>

## Rules

- One issue per run; for more, see [Repeated runs](#repeated-runs).
- Never comment except to ask for clarification; when the task is unclear, [park](#parking) it.
- Run all git operations for an issue inside its worktree; never `git checkout` or commit in the base clone, which stays on the default branch.
- Push only to `fix/issue-<number>`, leased against the SHA setup printed or your own last push.
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
