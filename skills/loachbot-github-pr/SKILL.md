---
name: loachbot-github-pr
description: Address your own review comments on a GitHub Pull Request - picks the most recently updated open draft PR authored by and assigned to you that has feedback waiting, makes the requested changes, gets CI green, then marks it ready for review. Use when the user wants to address feedback on their draft pull requests, or asks to "run LoachBot Pull Requests", including repeated runs like "until there aren't any left".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-github-pr/SKILL.md
    license: MIT
---

# LoachBot GitHub Pull Request Fixer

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

### 1. Pick a Pull Request

<!-- SHARED: search-scoping -->
The pick spans every repository unless scoped, in this order:

1. A repo named in the prompt or arguments (URL or `owner/repo`): pass `<owner>/<repo>`.
2. Else, if the user said "on this project" inside a git repo, pass its `origin`: `gh repo view --json nameWithOwner --jq '.nameWithOwner'`.
3. Else pass no repo, and it searches account-wide.

Each trailing `<owner>/<repo>#<number>` names an item to pass over: one this session already ended a run on.
<!-- /SHARED: search-scoping -->

```bash
bash <this skill's directory>/scripts/pick-pr.sh [<owner>/<repo>] [<owner>/<repo>#<number>...]
```

It takes your open drafts most recently updated first, and passes over any with no feedback of yours left to address: those are drafts for another reason, such as work in progress, and are not this skill's to mark ready. Every `skipped` line on stderr says why a PR was passed over; keep them for the closing report.

- **0** → picked: `repo=`, `number=`, `url=` and `title=`. With `parked=true` the `replies:` below them, yours only, are clarification for Steps 2 and 4; strip the suffix ([Parking](#parking)).
- **6** → nothing to pick. End on "Nothing to do", with the `skipped` lines that wait on the user.
- **5** → the search could not be read (stderr has `gh`'s message). Report it and stop.

Report the URL immediately:
> Working on: https://github.com/<owner>/<repo>/pull/<number>

### 2. Understand the Pull Request

Read the PR and your own feedback on it in one call, before any clone:

```bash
bash <this skill's directory>/scripts/fetch-feedback.sh <owner> <repo> <number>
```

- **0** → one JSON line per `kind`: `pr` (`title`, `body`, `head`), `review` (`on_head: true` when no push has followed it), `comment` and `inline`, the comments with the numeric `id` Step 4 reacts to. [Parking](#parking) questions are already left out.
- **5** → a read failed (stderr names it). Report it and stop; a partial list would hide work.

Review summaries take no reactions; treat them as context. Address comments with `handled: false` (not yet 🚀'd). Handled comments stay binding: if one said a change is not needed, do not reintroduce it. For a resumed `(Needs Info)` PR, apply Step 1's replies to the comments they answer.

If there is nothing to address after all (no un-🚀'd comment, and no review summary with `on_head: true`), somebody reacted since the pick. Do **not** mark it ready: say why it was skipped, and return to Step 1 with this PR added to the ones to pass over.

What the comments refer to in the code is read in Step 4, once Step 3 has made a worktree.

### 3. Check out the Pull Request in a dedicated worktree

Find where the PR's head can be pushed. Not from the checkout's tracking config: for a fork PR without maintainer edits, `gh pr checkout` tracks `refs/pull/<number>/head`, which cannot be pushed to.

```bash
gh api user --jq '"me=\(.login)"'
# Same-repository heads push to origin; a fork's to its URL. A deleted fork has no
# headRepository, so push_url comes back empty.
gh pr view <number> --repo <owner>/<repo> \
    --json headRepositoryOwner,headRepository,headRefName,maintainerCanModify,isCrossRepository \
    --jq '"cross=\(.isCrossRepository) can_modify=\(.maintainerCanModify) head_owner=\(.headRepositoryOwner.login)",
          "push_url=\(if .isCrossRepository | not then "origin"
                      elif .headRepository then "https://github.com/\(.headRepositoryOwner.login)/\(.headRepository.name).git"
                      else "" end)",
          "push_ref=refs/heads/\(.headRefName)"'
```

Note `push_url=` as `<push-url>` and `push_ref=` as `<push-ref>`. If `push_url` is empty (the fork is gone), or `cross=true` with `can_modify=false` and `head_owner` is not `me`, nothing here can push to the PR. [Park](#parking) it without a worktree, asking the fork's owner to enable "Allow edits by maintainers" (or restore the fork); parking keeps the next run from picking it again.

```bash
bash <this skill's directory>/scripts/setup-github-worktree.sh <owner> <repo> pr <number>
echo "setup-github-worktree.sh exited $?"
```

On **0** or **9**, note the worktree path it prints on stdout as `<worktree-path>`, and its branch (`git -C <worktree-path> branch --show-current`, possibly renamed `<owner>/<branch>` for a fork) as `<local-branch>` for Step 6.

- **4** → another worktree (named on stderr) has the PR branch checked out, possibly the user's own, or the base clone's copy of the branch has commits not on origin (stderr gives the count). Report it and stop; never remove it, reset or delete the branch, or force-switch branches across worktrees.
<!-- SHARED: github-worktree-exit-9 -->
- **5** → the base clone's `origin` is not `<owner>/<repo>` (stderr shows the URL), e.g. the user's clone of a fork. Report it and stop; never re-point or rename the user's remotes.
- **9** → a submodule could not be fetched (stderr names it); the worktree is still usable. If the work does not touch that submodule, continue without it. Otherwise [park](#parking) it, naming the submodule.
- Any other non-zero → stderr names the failing command. Report it and stop; do not force through.
<!-- /SHARED: github-worktree-exit-9 -->

### 4. Do the work

Address every comment from Step 2, delegating per [Sub-agents](#sub-agents) with `<worktree-path>` and the proving command; independent comments can run side by side. Keep a note per comment of how it ended (the commit that handled it, why no change was needed, or why it is left for the user): Step 7 reports it.

Test where possible, then review `git status --short` and stage only the files the change meant to touch: delete stray artifacts (screenshots, test output) or leave them untracked, never commit them. Commit and push to the PR head from Step 3:

```bash
cat > <tmp>/commit-message.txt <<'EOF'
<one-line message>
EOF
cd <worktree-path> || exit 1
git add <paths>
# Skip the empty commit when no code changed.
if ! git diff --cached --quiet; then
    git commit -F <tmp>/commit-message.txt
    # Anything but a branch (a pull ref, a tag) is not the PR's head.
    case "<push-ref>" in
        refs/heads/*) git push "<push-url>" "HEAD:<push-ref>" ;;
        *) echo "refusing to push to <push-ref>: not a branch" >&2; exit 1 ;;
    esac
fi
```

A comment asking to fix conflicts means rebase, never merge: note the PR head first (`gh pr view <number> --repo <owner>/<repo> --json headRefOid --jq .headRefOid`), then in the worktree `git fetch origin` and `git rebase origin/<base>`, where `<base>` is `gh pr view <number> --repo <owner>/<repo> --json baseRefName --jq .baseRefName`. Push with `git push --force-with-lease="<push-ref>:<noted head>" "<push-url>" "HEAD:<push-ref>"`, after the same `refs/heads/` check: a plain push is refused after a rebase, and the noted head, unlike `origin/<branch>` that a fetch moves, makes a human's push since then refuse the lease rather than be overwritten. If it is refused, report it and stop; never fetch and retry. Regenerate conflicting generated or built files with the project's build rather than hand-merging them. If a conflict needs judgment, `git rebase --abort` and leave the comment unreacted.

A comment asking for a change in another repository (e.g. an upstream library) gets its own PR there. Work in a new worktree off that repo's base clone `<other-owner>/<other-repo>` under the projects directory (cloned if missing); never in a local clone with uncommitted work. Open the PR, link it in a reply to the comment ending with the hidden `<!-- loachbot:reply -->` marker (the reply is posted as you, so without it a later run reads it as new feedback), react 🚀 and remove that worktree; do not wait on its CI.

React 🚀 to each comment only once handled: the change was pushed, or you verified none is needed. Step 1's pick and Step 2 both rely on this marker, so never react earlier:

```bash
# Regular PR comment:
gh api "repos/<owner>/<repo>/issues/comments/<comment_id>/reactions" \
    --method POST --field content="rocket"

# Inline review comment:
gh api "repos/<owner>/<repo>/pulls/comments/<comment_id>/reactions" \
    --method POST --field content="rocket"
```

Leave comments needing human judgment or a design decision unreacted and move on. If **all** need it, [park](#parking) the PR.

If the work deviates from the PR title or body, update them to match, from files: `gh pr edit <number> --repo <owner>/<repo> --title "$(cat <tmp>/pr-title.txt)" --body-file <tmp>/pr-body.md`.

### 5. Verify CI before marking ready

```bash
# The pushed SHA keeps the previous commit's green checks from passing for this one.
bash <this skill's directory>/scripts/wait-for-checks.sh <owner> <repo> <number> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: github-wait-for-checks -->
Run it with a 10-minute tool timeout (600000 ms): it ends within `LOACHBOT_CHECKS_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code.

- **0** → passed, or no CI. Read its stderr for the closing report: `no checks registered` means nothing verified this change, and `soft-failed steps` lists steps that failed under `continue-on-error` while their check stayed green. Fix a soft-failed step only if this change caused it. Continue.
- **8** → still pending, or status unreadable (stderr says which), when the call ended. Run it again; after three runs, end the run as Stopped with the pending checks and the PR URL, without un-assigning or marking ready; a later run picks it up.
- **1** → a check failed. Get the run id from `gh pr checks <pr-number> --repo <owner>/<repo> --json name,state,link`, read `gh run view <run-id> --repo <owner>/<repo> --log-failed`, fix and push as above. At most two attempts, never un-assigning or marking ready while red; if still red or it needs human judgment, [park](#parking) it, naming the failing checks.
- **7** → nothing failed, but a check was cancelled or is waiting on approval (action required); there is no log to fix. Once per run, re-run each such run (id from the same `link`) with `gh run rerun <run-id> --repo <owner>/<repo>` and wait again. If it returns 7 again, end the run as Stopped with the checks and the PR URL, without un-assigning or marking ready.
<!-- /SHARED: github-wait-for-checks -->

### 6. Mark the Pull Request as ready

```bash
gh pr ready <number> --repo <owner>/<repo>
BASE="${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/<owner>/<repo>"
git -C "$BASE" worktree remove <worktree-path> --force
git -C "$BASE" branch -D "<local-branch>"
```

A run that ends Parked or Stopped leaves the PR a draft, and removes its worktree with the last three lines.

### 7. Report

End per [How a run ends](#how-a-run-ends). A finished run accounts for every comment, since the PR has left the draft pool and this is the only place an unhandled one surfaces:

> Done: https://github.com/<owner>/<repo>/pull/<number>
>
> - \<comment `html_url`\>: handled in \<short sha\>
> - \<comment `html_url`\>: no change needed, \<why\>
> - \<comment `html_url`\>: left for you, \<why\>
>
> CI: \<passed | no checks registered, so nothing verified this | passed, with soft-failed steps: …\>
>
> **Over to you:**
> - [ ] Review and merge; for more changes, comment and set it back to Draft
> - \<one line per comment left for you\>
> - \<one line per item the pick passed over that is waiting on you\>

List only what is outstanding; only the first item appears every run.

## Rules

- One Pull Request per run; for more, see [Repeated runs](#repeated-runs).
- Never post comments except the single [parking](#parking) question and a reply linking a PR opened in another repository (Step 4); otherwise only react, rename, and update the PR title or body to match the work (Step 4).
- Run all git operations for a PR inside its worktree; never `git checkout`, `gh pr checkout` or commit in the base clone, which stays on the default branch.
- Push only to the PR's head, `<push-ref>` under `refs/heads/`; force only after a rebase, leased against the head you noted.
<!-- SHARED: worktree-cleanup -->
- Remove the worktree when the run ends, however it ends, after stopping anything the run started for testing (a DDEV project, a container). The one exception is a worktree holding commits that were never pushed: leave it, and tell the user where it is.
<!-- /SHARED: worktree-cleanup -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
