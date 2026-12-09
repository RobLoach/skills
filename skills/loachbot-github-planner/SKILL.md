---
name: loachbot-github-planner
description: Plan the next set of GitHub issues for a GitHub repository by reading its code, issues, PRs and releases, then propose a prioritized, sequenced plan and file the approved issues assigned to you. For drupal.org projects use loachbot-gitlab-planner instead. Use when the user wants to plan upcoming work or build a roadmap of issues for a GitHub repo, or asks to "run LoachBot Planner" or "plan issues" for one.
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-github-planner/SKILL.md
    license: MIT
---

# LoachBot GitHub Planner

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

Delegate work that is more than a look: reading across several files, a change that needs a build or a test run, questions that can be answered side by side. A change you can already see, in a file or two, is quicker made in the main thread than explained to a sub-agent. Either way the main thread picks the work, runs `gh`/`glab` and `git`, and reports to the user.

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

## Workflow

### 1. Resolve the repository

Use, in order:

1. A repo named in the prompt or skill arguments (URL or `owner/repo`).
2. A repo planned earlier in this conversation, on a re-run or "fresh pass".
3. If the working directory is a git repo, its `origin`: `gh repo view --json nameWithOwner --jq '.nameWithOwner'`.
4. Otherwise ask the user. Do not proceed without one.

For several repos, run Steps 2-5 once per repo and present the plans together in Step 6.

### 2. Get the latest code

Read the default branch from a detached worktree beside the base clone at `~/Projects/<owner>/<repo>`, whose own checkout is never touched:

```bash
bash <this skill's directory>/scripts/setup-plan-worktree.sh <owner> <repo>
echo "setup-plan-worktree.sh exited $?"
```

On **0**, note the path it prints on stdout as `<worktree-path>`, and on stderr `base=` (`<clone-path>`) and `default_branch=` (`<default-branch>`).

- **5** → the clone's `origin` is not `<owner>/<repo>` (e.g. a clone of a fork; stderr shows the URL). Report it and stop. Never re-point its remotes: it may be the user's own working clone.
- Any other non-zero → stderr names the failing command. Report it and stop.

### 3. Get acquainted with the project

At minimum, read:

- `README.md`, `CONTRIBUTING.md`, `ROADMAP.md`, `docs/` if present
- Manifests (`package.json`, `composer.json`, `pyproject.toml`, `Cargo.toml`, etc.): purpose, deps, scripts
- Top-level source layout: modules and what they do
- `git -C <worktree-path> log --oneline -30`: recent direction
- `gh release list --repo <owner>/<repo> --limit 10`: cadence and what shipped
- `gh issue list --repo <owner>/<repo> --limit 100 --state all`: tracked, in flight, recently closed
- `gh pr list --repo <owner>/<repo> --limit 50 --state all`: in flight or recently merged
- `gh api --paginate repos/<owner>/<repo>/milestones --jq '.[].title'`: milestones to slot the plan into

Fan these out across concurrent sub-agents per [Sub-agents](#sub-agents) and plan from their summaries, keeping raw file contents out of the main thread.

The issue and PR lists are capped at 100 and 50. Compare each against its real total:

```bash
gh api "search/issues?q=repo:<owner>/<repo>+is:issue&per_page=1" --jq '.total_count'
gh api "search/issues?q=repo:<owner>/<repo>+is:pr&per_page=1" --jq '.total_count'
```

If either total exceeds what its list returned, treat the list as a sample, say so when presenting the plan, and search per candidate in Step 5.

Optionally triage the open queue: issues that look done or obsolete (fixed by a merged PR or commit, code since removed), and open issues worth prioritizing alongside the new plan.

### 4. Establish goals and current state

Show one line per Step 3 sub-agent with what it found, then summarize:

```
Project: <title for the project>
Goal: <description of what the project does>
Status: <where the project stands today. Active workstreams, recent releases, the biggest gaps or risks between now and its goals>
```

### 5. Build the plan

Pick **3-10** issues that move the project toward its goals, from these areas (skip any that don't apply):

- **Bugs**: real defects, edge cases, broken paths
- **Features**: gaps aligned with stated goals
- **Refactor**: tech debt, duplication, dead code, brittle patterns blocking future work
- **Tests**: uncovered critical paths
- **Docs**: missing setup, API, or contributor docs
- **Tooling**: developer experience, CI, linting, release automation
- **Performance / Accessibility / Security**: when relevant

Prioritize each against the goals and gaps from step 4, and right-size each to a single coherent unit of work, splitting epics into sub-issues. Draft each as:

```
# <Title, under 70 chars>
Effort: <Small/Medium/Large>
Impact: <Low/Medium/High>
Body: <what's wrong or missing, with file references>
## Suggested Implementation
<how it could be addressed>
## QA
<how we'd know it's done>
```

Check each against the issues and PRs from step 3. If the lists were capped, also search per candidate:

```bash
# Omit `--state`: it only accepts open|closed; leaving it off searches both.
# `--include-prs`: without it a PR already fixing the candidate is never seen.
gh search issues --include-prs --repo <owner>/<repo> --limit 10 "<two or three keywords from the candidate>" \
    --json number,title,state,url,isPullRequest \
    --jq '.[] | "#\(.number) [\(if .isPullRequest then "PR" else "issue" end) \(.state)] \(.title)"'
```

Drop the candidate if any existing item, merged PR or open PR covers the same root cause, code location, fix or goal, whatever its title. When in doubt, drop it. On a fresh pass, also drop anything already proposed in this conversation. Note each one dropped and the item that covers it: Step 6 shows them.

Keep the candidates that missed the cut: a follow-up "anything else?" draws from them first.

### 6. Present the plan and ask what to do

Present the plan ordered by return on investment, one entry per item:

```
<ID>. <Title>  [<area> · effort <S/M/L> · impact <L/M/H>]
    <one line: what is wrong or missing, and where>
    <one line: why now, against the goals in Step 4>
    <"Blocked by <ID>", when it depends on another item>
```

Number every list shown to the user; across repos, prefix IDs per repo (`P1`, `F1`). After the plan, list:

- **Already covered**: each candidate dropped in Step 5 with the issue or PR that covers it, so the user sees the idea was considered and where it lives.
- **Triage**: any findings from Step 3.

Then ask which items to:

1. **File as issues** (below).
2. **Fix directly** on the default branch.
3. **Open PRs** for.

Do **not** act on any item without explicit approval. Close a triaged issue only when approved, with a comment saying why, written to a file first: `gh issue close <number> --repo <owner>/<repo> --comment "$(cat <tmp>/why.md)"`.

To fix or open PRs, give each item its own worktree off the default branch, and work in it by its literal path:

```bash
# -B: a run that stopped before cleanup left plan-<id> behind, which -b refuses.
git -C <clone-path> worktree add -B plan-<id> <clone-path>.worktrees/plan-<id> origin/<default-branch>
```

Make one commit each, pass the project's checks, push (to the default branch, or a branch plus `gh pr create`), wait for CI green, and report the commit or PR URL. Then remove the worktree and its branch, so the next run can reuse the name:

```bash
git -C <clone-path> worktree remove <clone-path>.worktrees/plan-<id> --force
git -C <clone-path> branch -D plan-<id>
```

#### Filing issues

Make each approved issue self-contained, needing nothing from this session: the grounding from step 3 (paths, line references, commits, links), the reason from step 4, and each dependency on an issue filed earlier in this run on a line of its own, as `Blocked by #12`. `loachbot-github-issue` reads that line and leaves the issue alone until #12 is closed. Include facts from your memory or notes only if fit for a public tracker: no client or personal details, credentials or internal URLs.

Create them in plan order, so later issues can reference earlier ones and so they are worked in that order: `loachbot-github-issue` takes untouched issues oldest first. Write each title and body to a file, then assign with `--assignee @me` unless the user said to assign someone else or leave it unassigned:

```bash
cat > <tmp>/issue-title.txt <<'EOF'
<title>
EOF
cat > <tmp>/issue-body.md <<'EOF'
<body>
EOF
gh issue create --repo <owner>/<repo> --title "$(cat <tmp>/issue-title.txt)" --body-file <tmp>/issue-body.md --assignee @me
```

Pass `--label` only if the label exists (`gh label list --repo <owner>/<repo> --limit 1000`; it lists 30 by default), and `--milestone` only if the milestone exists.

### 7. Report and clean up

Remove the plan worktree:

```bash
git -C <clone-path> worktree remove <worktree-path> --force
```

Report each created issue URL in plan order, and each commit or PR from Step 6. Leave the rest unfiled, and do not list unapproved items as pending. Close with what happens next: the filed issues are assigned to the user, so "run LoachBot Issues" works through them in plan order, a comment on one pulls it to the front, and one marked `Blocked by` waits for its blocker to close.

## Rules

- Never push, open PRs, close issues, or edit the project's code until the user picks that path for named items in Step 6. Until then, nothing beyond Step 2's worktree is written locally or to the remote.
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Prefer five sharp issues over ten vague ones. Ground each in something concrete (a file path, a commit, a TODO, a missing test); no generic items like "add more tests."
