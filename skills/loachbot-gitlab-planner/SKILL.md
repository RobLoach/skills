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
- Paths assume the `project/` namespace; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH`, needed only for projects whose queue never moved to GitLab, such as Drupal core (see Step 3); reads need no login.
- SSH access to `git.drupal.org`, used by the clone in Step 2.
- Clones go in `~/Projects` (created if missing); `LOACHBOT_PROJECTS_DIR` overrides it.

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

Fan the reads out across concurrent sub-agents per [Sub-agents](#sub-agents) and plan from their summaries, keeping file contents out of the main thread. Beyond the obvious (README, `src/`, tests, recent log on each branch in `branches`), look for:

- Config changes without a `hook_update_N` or `*.post_update.php`, and config keys missing from `config/schema`.
- Test types Drupal expects (`tests/src/Unit`, `Kernel`, `Functional`, `FunctionalJavascript`) missing for a critical path.

Three drupal.org-specific sources of well-scoped issues:

- **Core compatibility.** `core_version_requirement` against the current and next Drupal major, plus `@deprecated` usage; not installing on the next major is the biggest risk.
- **Forgiven CI jobs that are red.** Read the newest default-branch pipeline job by job (`allow_failure: true` hides them); each red one is a ready-made issue.
- **Release hygiene.** A default branch far ahead of the newest of `tags` is unreleased work, a plan item of its own.

### 5. Establish goals and current state

Summarize for the user:

```
Project: <machine name and human title>
Goal: <what the project does, and for whom>
Status: <where it stands today. Supported branches and the newest release, active workstreams from the queue and the open merge requests, the biggest gaps or risks between now and its goals>
```

### 6. Build the plan

Aim for **3-10** issues that move the project toward its goals, each one coherent unit of work (split epics), with a title under 70 characters, a category, a priority justified by Step 5, an effort and impact, and a branch from `branches`. "The default branch" is an answer, not a default: name why when it is another.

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
<n>. <Title>  [<branch> · <category> · <priority> · effort <S/M/L> · impact <L/M/H>]
    <one line: what is wrong or missing, and where>
    <one line: why now, against the goals in Step 5>
    <"Blocked by <n>", when it depends on another item>
```

After it, list **Already covered**: each candidate dropped in Step 6 with the issue or merge request that covers it, so the user sees the idea was considered and where it lives. Then ask which issues to file. Do **not** file anything without explicit approval.

Make each approved issue self-contained: carry Step 4's grounding (paths, line references, commits, links), Step 5's reason, and each dependency on an issue filed earlier in this run on a line of its own, as `Blocked by #3615838`. `loachbot-gitlab-issue` reads that line and leaves the issue alone until the other is closed. Include facts from memory or notes only if fit for a public queue: no client or personal details, credentials or internal URLs.

Write the title and the body to files, the body using drupal.org's issue summary headings and ending with `AI-Generated: Yes`:

```bash
cat > <tmp>/planned-title.txt <<'EOF'
<title>
EOF
cat > <tmp>/planned-issue.md <<'EOF'
### Problem/Motivation

<what is wrong or missing, with file references, and why it matters for the project's goals>

### Proposed resolution

<how it could be addressed, and which branch it lands on>

### Remaining tasks

<the steps a contributor would take>

### How to test

<how we would know it is done>

AI-Generated: Yes
EOF
```

Before the first filing, confirm where it lands:

```bash
glab api --hostname "${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}" "projects/<namespace>%2F<project>" | jq -r '.web_url'
```

It must print the project the user approved the plan for; anything else, or nothing, means the wrong host, namespace or name: stop and file nothing.

File in plan order, so later issues can reference earlier ones by number and so they are worked in that order: `loachbot-gitlab-issue` takes untouched issues oldest first.

```bash
glab api --hostname "${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}" -X POST "projects/<namespace>%2F<project>/issues" \
    -f "title=$(cat <tmp>/planned-title.txt)" \
    -f "labels=<comma-separated labels>" \
    -F "description=@<tmp>/planned-issue.md" |
    jq -r '"\(.web_url) iid=\(.iid) labels=\(.labels | join(","))"'
```

GitLab silently drops labels a non-member may not set, so check the `labels=` it echoes. Apply any missing ones through drupalbot, one verbatim `/do:` line each. Post these notes once every issue is filed, in **reverse** plan order: a note makes an issue "commented on", which `loachbot-gitlab-issue` takes most recently updated first, so the plan's first item has to be noted last.

```bash
glab issue note <new-iid> -R "${LOACHBOT_GITLAB_HOST:-git.drupalcode.org}/<namespace>/<project>" -m "$(cat <<'EOF'
/do:label ~"category::bug"
/do:label ~"priority::normal"
EOF
)"
```

- **Labels only from Step 3's `labels` list**, for category and priority. An undefined label is created on filing, a near-duplicate spelling in the queue; omit rather than guess. Never a `state::` label: triage is the maintainers', and `loachbot-gitlab-issue` already treats an issue with no `state::` label as ready.
- **No assignee.** A claim is a `/do:assign me` comment; pre-assigning claims work you have not started.

When Step 3 reported `issue_queue: "drupal.org"`, there is nothing to POST to. Hand the approved issues to the user as ready-to-paste summaries and point them at the form:

> `https://www.drupal.org/node/add/project-issue/<project>`

### 8. Report and clean up

Remove the plan worktree; git runs it from the base clone:

```bash
git -C <worktree-path> worktree remove --force <worktree-path>
```

Report, in plan order, each filed issue's URL or drafted body. Do not list unapproved items as pending. Close with what happens next: `loachbot-gitlab-issue` can pick the filed ones up right away, since they are yours, unassigned and carry no `state::` label; it works them in plan order, a comment on one pulls it to the front, and one marked `Blocked by` waits for its blocker to close. Maintainers may still triage them (component, version, a `state::` label).

## Rules

- Write nothing to drupal.org except the issues the user explicitly approved, plus a `/do:label` note when filing dropped their labels: no other comments or `/do:` commands, no labels on existing items, no branches, no merge requests, no code edits.
- Never file into a queue you could not check for duplicates without saying so first.
<!-- SHARED: ai-disclosure -->
- End everything you write to drupal.org (an issue, a description, a comment, a review finding) with `AI-Generated: Yes`, on a line of its own above any `/do:` lines: drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) covers text as well as code, and names comments. A comment that is only a `/do:` command needs none.
<!-- /SHARED: ai-disclosure -->
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Prefer specificity over volume: five sharp issues beat ten vague ones. Ground each in something concrete (a file path, a commit, a red-but-forgiven CI job, a missing test); no generic items like "add more tests".
