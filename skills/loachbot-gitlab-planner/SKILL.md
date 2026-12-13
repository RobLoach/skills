---
name: loachbot-gitlab-planner
description: Plan the next issues for a drupal.org project (module, theme or Drupal core) by reading its code, issue queue, branches and CI, then propose a prioritized, branch-targeted plan and file the approved issues in its GitLab queue. For GitHub repositories use loachbot-github-planner instead. Use when the user wants to plan upcoming work on a drupal.org project, build a roadmap for a contrib module, or asks to "run LoachBot GitLab Planner" or "plan issues" for a drupal.org project.
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-gitlab-planner/SKILL.md
    license: MIT
---
# LoachBot GitLab Planner

<!-- SHARED: gitlab-prerequisites -->
## Prerequisites

- `glab auth status --hostname git.drupalcode.org` succeeds; if not, report it and stop (`glab auth login --hostname git.drupalcode.org` fixes it).
- `jq` on `PATH`; the scripts parse JSON with it.
- `<project>` is a machine name like `ai_ckeditor`, never `project/ai_ckeditor`, and `<namespace>` is `project`; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH`, needed only for projects whose queue never moved to GitLab, such as Drupal core (see Step 3); reads need no login.
- SSH access to `git.drupal.org`, used by the clone in Step 2.
- Clones go in `~/Projects` (created if missing); `LOACHBOT_PROJECTS_DIR` overrides it.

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

## How drupal.org differs

- **The queue is in one of two places.** Most contrib queues migrated into GitLab as *work items* at `/-/work_items/<iid>`. Drupal core and a few others (`eck`) stayed on drupal.org, which has no API to file against. Step 3 settles which.
- **A release is a branch.** Contrib carries a branch per minor (`1.4.x`, `1.5.x`) plus the default branch; the same fix on two branches is two pieces of work, so each issue names its branch.
- **Metadata is the project's own labels** (`category::`, `priority::`, `state::`, `why::`), whose spelling varies per project; Step 3 reads the real list.

`glab api`: `-f` sends a plain string, `-F` reads `@path` as file contents.

## Workflow

### 1. Resolve the project

In this order:

1. A project in the prompt or arguments: a machine name (`ai_ckeditor`), a `https://www.drupal.org/project/<project>` URL, or a `https://git.drupalcode.org/<namespace>/<project>` URL. Extract the machine name.
2. Otherwise, if the working directory is a drupal.org checkout, read it off the remote:
    ```bash
    # Strip `.git` and an issue fork's `-<issue-id>`; machine names never contain hyphens.
    git remote -v |
        awk '/git\.drupal(code)?\.org/ {print $2}' |
        sed -E 's#\.git$##; s#.*/##; s#-[0-9]+$##' |
        head -n 1
    ```
3. Otherwise ask the user.

Do not proceed without one.

### 2. Get the latest code

Read the default branch from a detached worktree beside the shared clone at `~/Projects/drupalcode/<project>`:

```bash
RC=0
WT=$(bash <this skill's directory>/scripts/setup-plan-worktree.sh <project>) || RC=$?
echo "setup-plan-worktree.sh exit $RC WT=$WT"
```

On **0**, the printed `WT=` is the `<worktree-path>` the reads below work in. Act on the printed exit code:

- **5** → the project could not be read. Check the machine name and namespace (a sandbox needs `LOACHBOT_GITLAB_NAMESPACE=sandbox`), then report it and stop.
- Any other non-zero → report the failing git command from stderr and stop.

### 3. Read the queue, the releases and the labels

Read the queue before the code, so the plan does not re-file what it already holds:

```bash
bash <this skill's directory>/scripts/project-context.sh <project> > <tmp>/plan-context.json
jq -r '"\(.path) default=\(.default_branch) queue=\(.issue_queue) open=\(.open_issues_count) capped=\(.capped) read_errors=\(.read_errors | join(","))"' \
    <tmp>/plan-context.json
```

Act on its exit code:

- **5** → the project could not be read on the API host. Report it and stop.

Then branch on `issue_queue`:

- `"gitlab"` → the ordinary case.
- `"drupal.org"` → nothing to file against through the API. Say so early and plan anyway; the plan is handed to the user to file. The queue is readable only through the `drupalorg` CLI, the sole duplicate check:
    ```bash
    drupalorg issue:search <project> "<two or three keywords>" --status=all --limit=20 --format=llm
    ```
    Without `drupalorg`, say plainly that no duplicate check was possible and every item needs checking by hand before filing.

`capped: true` means `open_issues` is a sample: say so when presenting, and search per candidate in Step 6. `mrs_capped: true` means the same of `open_merge_requests`: search merge requests per candidate too (`merge_requests?state=opened&search=<keywords>`).

A non-empty `read_errors` names lists that could not be read and stand empty, not clear: tell the user duplicates could not be checked against them, and search per candidate in Step 6 instead (`recently_closed` with `state=closed`).

If `archived: true`, raise it before going further.

### 4. Get acquainted with the project

Orientation first, cheap and in the main thread or one sub-agent: the README, the `.info.yml`, the layout of `src/` and `tests/`, and the recent log on each branch in `branches`.

Then investigate, per [Findings](#findings): one sub-agent per lens, each given `<worktree-path>`, the orientation and `<tmp>/plan-context.json`. The plan is built from what they find, not from the orientation. What each lens means on drupal.org:

- **Paths.** Also config changes without a `hook_update_N` or `*.post_update.php`, config keys missing from `config/schema`, and routes or plugins whose access check and cacheability metadata do not match what they render.
- **Promises.** The project page, `README`, `hook_help` and `*.api.php` against the code.
- **Demand.** `open_issues` holds no vote or comment counts, so read the most wanted:
    ```bash
    glab api --hostname "${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}" \
        "projects/<namespace>%2F<project>/issues?state=opened&order_by=popularity&sort=desc&per_page=20" |
        jq -r '.[] | "#\(.iid) +\(.upvotes) notes=\(.user_notes_count) @\(.author.username) \(.title)"'
    ```
    On a `"drupal.org"` queue, use `drupalorg` instead. Open merge requests from other people that stalled are demand too.
- **History.** As written, per supported branch: a fix on one branch missing from another is a finding.
- **Drift.** `core_version_requirement` against the current and next Drupal major, plus `@deprecated` usage; not installing on the next major is the biggest risk.
- **Run it.** A Drupal test run needs a site, so read the newest default-branch pipeline job by job instead (`allow_failure: true` hides red ones); each red forgiven job is a finding with its log as evidence. Test types Drupal expects (`tests/src/Unit`, `Kernel`, `Functional`, `FunctionalJavascript`) count only when a named critical path has none.
- **Release hygiene.** A default branch far ahead of the newest of `tags` is unreleased work, a plan item of its own.

If the user named a focus (a release, a branch, a kind of work), point the lenses at it and say so in Step 5.

### 5. Establish goals and current state

Show one line per lens run in Step 4 with how many findings it returned, then summarize:

- **Project:** <machine name and human title>
- **Goal:** <what the project does, and for whom>
- **Status:** <where it stands today. Supported branches and the newest release, active workstreams from the queue and the open merge requests, the biggest gaps or risks between now and its goals>

### 6. Build the plan

Build candidates from Step 4's findings, at most **10**, and put each through [the bar](#the-bar). Several findings with one root cause are one item. Each is one coherent unit of work (split epics), with a title under 70 characters, a category, a priority justified by Step 5, an effort, impact and confidence, and a branch from `branches`. "The default branch" is an answer, not a default: name why when it is another.

Check each candidate against `open_issues`, `recently_closed` and `open_merge_requests`, and when `capped` or `read_errors` names one of them, search:

```bash
glab api --hostname "${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}" \
    "projects/<namespace>%2F<project>/issues?search=<two or three keywords>&in=title,description&per_page=20" |
    jq -r '.[] | "#\(.iid) [\(.state)] \(.title)"'
```

Drop any candidate an existing item, open or closed as fixed, or an open merge request already covers, by root cause or goal rather than title; when in doubt, drop it. Note each one dropped and the item that covers it: Step 7 shows them.

### 7. Present the plan and file what is approved

Present the plan as a numbered list, highest return on investment first, one entry per item:

```
<n>. <Title>  [<branch> · <category> · <priority> · effort <S/M/L> · impact <L/M/H> · confidence <L/M/H>]
    <one line: what happens and who meets it>
    <one line: the evidence, as `path:line`, a job's result or an issue number>
    <one line: why now, against the goals in Step 5>
    <"Blocked by <n>", when it depends on another item>
```

After it, list **Already covered**: each candidate dropped in Step 6 with the issue or merge request that covers it, so the user sees the idea was considered and where it lives. Then one line, `Cut: <n> unverified, <n> refuted, <n> deliberate`, so the size of the plan is not mistaken for the size of the search. Then ask which issues to file. Do **not** file anything without explicit approval.

Make each approved issue self-contained: carry Step 4's evidence (paths, line references, commits, links, the job or command that shows it), Step 5's reason, and each dependency on an issue filed earlier in this run on a line of its own, as `Blocked by #3615838`. `loachbot-gitlab-issue` reads that line and leaves the issue alone until the other is closed. Include facts from memory or notes only if fit for a public queue: no client or personal details, credentials or internal URLs.

Write each approved item into `<tmp>/plan/`, numbered in plan order from 1 with no gaps: `<n>.title`, `<n>.md` and, when it has any, `<n>.labels` with one label per line. The body uses drupal.org's issue summary headings; write a dependency as `Blocked by item <m>` on a line of its own, since the issue number does not exist yet:

```bash
mkdir -p <tmp>/plan
cat > <tmp>/plan/<n>.title <<'EOF'
<title>
EOF
cat > <tmp>/plan/<n>.md <<'EOF'
### Problem/Motivation

<what happens, what should, and who meets it, with file and line references; how it was established; why it matters for the project's goals>

### Proposed resolution

<how it could be addressed, and which branch it lands on>

### Remaining tasks

<the steps a contributor would take>

### How to test

<how we would know it is done>

Blocked by item <m>

AI-Generated: Yes
EOF
cat > <tmp>/plan/<n>.labels <<'EOF'
<category label>
<priority label>
EOF
```

- **Labels only from Step 3's `labels` list**, for category and priority; omit rather than guess. Never a `state::` label: triage is the maintainers', and `loachbot-gitlab-issue` already treats an issue with no `state::` label as ready.
- **No assignee.** A claim is a `/do:assign me` comment; pre-assigning claims work you have not started.

Then file the whole plan in one call. The script creates the issues in plan order, turns each `Blocked by item <m>` into the real number, and asks drupalbot for any label GitLab dropped, in reverse plan order so the plan's first item is still worked first:

```bash
bash <this skill's directory>/scripts/file-plan.sh <project> <tmp>/plan
echo "file-plan.sh exited $?"
```

On **0**, stdout has one `<n> <url> iid=<iid> labels=<kept>` line per item, and stderr opens with `filing into <url>` and a `skipped label` line for each label left out; relay those.

- **1** → a create or a label note failed; stderr names it. Report the items stdout lists as filed. For a failed create, look at the queue for the item before running the script again: it may have landed, and a second run files whatever has no `<n>.filed`. A failed label note is never retried: tell the user which labels to set by hand.
- **3** → the plan directory is malformed (a gap in the numbering, an empty title or body, a `Blocked by item` that is not earlier). Nothing was posted; fix the files and run it again.
- **5** → the project or its labels could not be read. Nothing was posted; report it and stop.
- **6** → the queue is on drupal.org, not GitLab. Nothing was posted; hand the plan over as below.

When Step 3 reported `issue_queue: "drupal.org"`, there is nothing to POST to. Hand the approved issues to the user as ready-to-paste summaries and point them at the form:

> `https://www.drupal.org/node/add/project-issue/<project>`

### 8. Report and clean up

Remove the plan worktree; git runs it from the base clone:

```bash
git -C <worktree-path> worktree remove --force <worktree-path>
```

Report, in plan order, each filed issue's URL or drafted body. Do not list unapproved items as pending. Close with what happens next: `loachbot-gitlab-issue` can pick the filed ones up right away, since they are yours, unassigned and carry no `state::` label; it works them in plan order, a comment on one pulls it to the front, and one marked `Blocked by` waits for its blocker to close. Maintainers may still triage them (component, version, a `state::` label).

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- Write nothing to drupal.org except the issues the user explicitly approved, plus a `/do:label` note when filing dropped their labels: no other comments or `/do:` commands, no labels on existing items, no branches, no merge requests, no code edits.
- Never file into a queue you could not check for duplicates without saying so first.
<!-- SHARED: ai-disclosure -->
- End everything you write to drupal.org (an issue, a description, a comment, a review finding) with `AI-Generated: Yes`, on a line of its own above any `/do:` lines: drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) covers text as well as code, and names comments. A comment that is only a `/do:` command needs none.
<!-- /SHARED: ai-disclosure -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Every item passed [the bar](#the-bar): verified, with a named consequence, specific to this project. No generic items like "add more tests", and no padding to reach a count.
