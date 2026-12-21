---
name: loachbot-github-planner
description: Plan the next set of GitHub issues for a GitHub repository by reading its code, issues, PRs and releases, then propose a prioritized, sequenced plan and file the approved issues assigned to you. It files issues only; the Issue Fixer does the work. For drupal.org projects use loachbot-gitlab-planner instead. Use when the user wants to plan upcoming work or build a roadmap of issues for a GitHub repo, or asks to "run LoachBot Planner" or "plan issues" for one.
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

`bash` blocks are templates: replace each `<placeholder>` with a literal value, and adapt to the case at hand. Each block runs in a fresh shell, so no variable or `cd` carries over: a block prints what later ones need, and they take it as a placeholder.

Scripts run as `bash <this skill's directory>/scripts/<name>.sh`; each header documents arguments and exit codes. `<tmp>` is a per-run `mktemp -d` directory, never a fixed `/tmp` path: runs may overlap.

An exit code not listed where its script runs means the script could not do its job, most often 5 (something could not be read): relay its stderr, report it and stop. Never retry it or work around it by hand.

Text you compose (a title, a comment, a commit message) reaches a command through a file written with a quoted heredoc (`<<'EOF'`), never inside double quotes, where the shell runs backticks and `$(…)`. Text that already exists, such as a title, is read into a variable, not retyped.
<!-- /SHARED: conventions -->

<!-- SHARED: sub-agents -->
## Sub-agents

Delegate what is more than a look: reading across several files, or a change that needs a build or a test run. Launch read-only sub-agents together in one message; keep writes sequential. The main thread keeps the pick, `gh`/`glab`, `git` and the report.

Sub-agents start empty, so every prompt carries the absolute path to work in, the outcome wanted, the command that proves it, what to report, and "Do not commit, push, or open a Pull Request." Check a report against the diff or by re-running the command, and wait for every sub-agent before reporting.
<!-- /SHARED: sub-agents -->

<!-- SHARED: plan-findings -->
## Findings

A plan is only as good as what was read to make it. A summary of the README, the layout and the log yields what could be said of any project: add tests, write docs, tidy CI. Items worth filing come from findings: something specific that was traced, run or counted.

### Investigate

Launch one sub-agent per lens that applies, together, per [Sub-agents](#sub-agents). Each is told to hunt, not to summarize, and gets the orientation so it does not spend its run rediscovering the layout:

- **Paths.** Follow the two or three things the project exists to do from entry point to result, through the code. Report where input goes unchecked, an error is swallowed, a branch cannot be reached, state is left half-written, or two callers disagree about a contract.
- **Promises.** Hold what the README, docs, help text, config schema and changelog say against what the code does: options documented but never read, behaviour that changed under unchanged docs, examples that no longer run.
- **Demand.** Read what other people asked for: the most-reacted and most-discussed open items, questions that keep recurring, requests closed without a fix, what outside contributions tried to add.
- **History.** Files fixed again and again, reverts, commits and merged changes that promise a follow-up nobody filed, and `TODO`, `FIXME`, `HACK` and skipped tests with their age from `git blame`.
- **Drift.** Dependencies, runtimes and platform APIs the code actually calls that are deprecated, end-of-life or a major version behind, with the call sites an upgrade breaks.
- **Run it.** Where the project builds and tests with its own documented command and needs no services, run that inside the worktree and report failures, warnings and skipped tests. Otherwise read the newest default-branch CI run job by job.

Every finding comes back as: where (`path:line`, a commit, an item number), what happens, what should happen instead, who meets it, and how it was established (ran, traced or only read). A description of the code is not a finding, and neither is "no tests for X" without the failure such a test would catch.

### The bar

A finding becomes a plan item only when all of these hold:

- **Verified.** A finding is a claim. Open the cited lines yourself, or re-run the command, before it counts: sub-agents report bugs that the caller one frame up already handles.
- **A consequence is named.** Who hits it, doing what, and what they get. If that sentence cannot be written, cut it.
- **Specific to this project.** An item that would read the same filed against another repository is cut, unless it is tied to a failure that happened here.
- **Not deliberate.** Check `git blame`, the commit message, the docs and closed items for a decision to have it this way.
- **Survives a refuter.** Hand the surviving candidates, and nothing else of your reasoning, to one fresh sub-agent told to refute each: not real, already handled, deliberate, or already tracked. Cut what it refutes, and narrow what it narrows.

There is no minimum. Two verified items are a better plan than eight plausible ones; when few survive, present those and say which lenses were run and came back empty. Give each item a confidence: **high** when reproduced, **medium** when traced through the code, **low** when inferred, and say so when presenting it.
<!-- /SHARED: plan-findings -->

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

On **0**, note the path it prints on stdout as `<worktree-path>`, and on stderr `base=` (`<clone-path>`).

- **5** → the clone's `origin` is not `<owner>/<repo>` (e.g. a clone of a fork; stderr shows the URL). Report it and stop. Never re-point its remotes: it may be the user's own working clone.

### 3. Get acquainted with the project

Orientation first, cheap and in the main thread or one sub-agent: enough to know what the project is for and where things live.

- `README.md`, `CONTRIBUTING.md`, `ROADMAP.md`, `docs/` if present
- Manifests (`package.json`, `composer.json`, `pyproject.toml`, `Cargo.toml`, etc.): purpose, deps, scripts
- Top-level source layout: modules and what they do
- `git -C <worktree-path> log --oneline -30`: recent direction
- `gh release list --repo <owner>/<repo> --limit 10`: cadence and what shipped
- `gh issue list --repo <owner>/<repo> --limit 100 --state all`: tracked, in flight, recently closed
- `gh pr list --repo <owner>/<repo> --limit 50 --state all`: in flight or recently merged
- `gh api --paginate repos/<owner>/<repo>/milestones --jq '.[].title'`: milestones to slot the plan into

The issue and PR lists are capped at 100 and 50. Compare each against its real total:

```bash
gh api "search/issues?q=repo:<owner>/<repo>+is:issue&per_page=1" --jq '.total_count'
gh api "search/issues?q=repo:<owner>/<repo>+is:pr&per_page=1" --jq '.total_count'
```

If either total exceeds what its list returned, treat the list as a sample, say so when presenting the plan, and search per candidate in Step 5.

Then investigate, per [Findings](#findings): one sub-agent per lens, each given `<worktree-path>` and the orientation. The plan is built from what they find, not from the orientation. For the lenses that read GitHub:

```bash
# Demand: what other people want most, and what they argue about most.
gh issue list --repo <owner>/<repo> --state open --limit 20 --search "sort:reactions-+1-desc" \
    --json number,title,author,reactionGroups,comments \
    --jq '.[] | "#\(.number) +\([.reactionGroups[]? | select(.content == "THUMBS_UP") | .users.totalCount] | add // 0) comments=\(.comments | length) @\(.author.login) \(.title)"'
gh issue list --repo <owner>/<repo> --state closed --limit 30 --search "reason:\"not planned\" sort:comments-desc" \
    --json number,title --jq '.[] | "#\(.number) \(.title)"'
# Run it, when it cannot be run locally: the newest default-branch run, job by job.
gh run list --repo <owner>/<repo> --branch "$(gh repo view <owner>/<repo> --json defaultBranchRef --jq '.defaultBranchRef.name')" --limit 5 \
    --json databaseId,workflowName,conclusion --jq '.[] | "\(.databaseId) \(.conclusion) \(.workflowName)"'
```

If the user named a focus (a release, an area, a kind of work), point the lenses at it and say so in Step 4.

### 4. Establish goals and current state

Show one line per lens run in Step 3 with how many findings it returned, then summarize:

- **Project:** <title for the project>
- **Goal:** <description of what the project does>
- **Status:** <where the project stands today. Active workstreams, recent releases, the biggest gaps or risks between now and its goals>

### 5. Build the plan

Build candidates from Step 3's findings, at most **10**, and put each through [the bar](#the-bar). Several findings with one root cause are one item. An area is a label for an item, not a quota to fill:

- **Bugs**: real defects, edge cases, broken paths
- **Features**: gaps aligned with stated goals, backed by the demand found
- **Refactor**: a brittle pattern that caused a named fix or blocks a named item
- **Tests**: a critical path whose breakage nothing would catch, naming the breakage
- **Docs**: a promise the code does not keep, or a setup step a reader gets wrong
- **Tooling**: CI, linting or release automation, tied to a failure it let through
- **Performance / Accessibility / Security**: when measured or traced, not presumed

Prioritize each against the goals and gaps from step 4, and right-size each to a single coherent unit of work, splitting epics into sub-issues. Draft each as:

```
# <Title, under 70 chars>
Effort: <Small/Medium/Large>
Impact: <Low/Medium/High>
Confidence: <High/Medium/Low>
Body: <what happens, what should, and who meets it, with file and line references>
## Evidence
<how it was established: the command and its output, or the path traced>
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
<ID>. <Title>  [<area> · effort <S/M/L> · impact <L/M/H> · confidence <L/M/H>]
    <one line: what happens and who meets it>
    <one line: the evidence, as `path:line`, a command's result or an issue number>
    <one line: why now, against the goals in Step 4>
    <"Blocked by <ID>", when it depends on another item>
```

Number every list shown to the user; across repos, prefix IDs per repo (`P1`, `F1`). After the plan, list **Already covered**: each candidate dropped in Step 5 with the issue or PR that covers it, so the user sees the idea was considered and where it lives. Then one line, `Cut: <n> unverified, <n> refuted, <n> deliberate`, so the size of the plan is not mistaken for the size of the search.

Then ask which items to file. Do **not** file anything without explicit approval. Fixing is not this skill's: a filed issue is `loachbot-github-issue`'s to work, and other people's open issues are `loachbot-triage`'s to sort.

#### Filing issues

Make each approved issue self-contained, needing nothing from this session: the evidence from step 3 (paths, line references, commits, links, the command that shows it), the reason from step 4, and each dependency on an issue filed earlier in this run on a line of its own, as `Blocked by #12`. `loachbot-github-issue` reads that line and leaves the issue alone until #12 is closed. Include facts from your memory or notes only if fit for a public tracker: no client or personal details, credentials or internal URLs.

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

Report each created issue URL in plan order. Leave the rest unfiled, and do not list unapproved items as pending. Close with what happens next: the filed issues are assigned to the user, so "run LoachBot Issues" works through them in plan order, a comment on one pulls it to the front, and one marked `Blocked by` waits for its blocker to close.

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- Write nothing but the issues the user approved in Step 6: never push, open PRs, comment on or close existing issues, or edit the project's code. Locally, nothing beyond Step 2's worktree.
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Every item passed [the bar](#the-bar): verified, with a named consequence, specific to this project. No generic items like "add more tests", and no padding to reach a count.
- Sub-agents that run the project stay inside Step 2's worktree and install nothing outside it.
