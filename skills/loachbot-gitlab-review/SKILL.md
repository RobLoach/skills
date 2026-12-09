---
name: loachbot-gitlab-review
description: Review one drupal.org merge request against its issue and Drupal's own standards, post findings as resolvable inline threads plus one summary, and set needs-work only when a finding blocks. Use when the user wants a review of a drupal.org merge request, asks what is wrong with one or how to improve it, wants the findings applied, or asks to "run LoachBot Review", including repeated runs like "review the next three".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-gitlab-review/SKILL.md
    license: MIT
---
# LoachBot GitLab Merge Request Reviewer

<!-- SHARED: gitlab-prerequisites -->
## Prerequisites

- `glab auth status --hostname git.drupalcode.org` succeeds; if not, report it and stop (`glab auth login --hostname git.drupalcode.org` fixes it).
- `jq` on `PATH`; the scripts parse JSON with it.
- Paths assume the `project/` namespace; set `LOACHBOT_GITLAB_NAMESPACE=sandbox` for sandboxes. `LOACHBOT_GITLAB_HOST` points the scripts at another GitLab; the commands written out here assume `git.drupalcode.org`.
<!-- /SHARED: gitlab-prerequisites -->
- [`drupalorg`](https://github.com/mglaman/drupalorg-cli) on `PATH` for projects whose issues never moved to GitLab, such as Drupal core; reads need no login. Without it, those issues cannot be read.
- For Step 8 only: SSH access to `git.drupal.org` for pushes, git 2.38 or later, and clones and worktrees in `~/Projects` (created if missing; `LOACHBOT_PROJECTS_DIR` overrides it).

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

**If the user named one** (a URL like `https://git.drupalcode.org/project/ai_ckeditor/-/merge_requests/23`, or `ai_ckeditor!23`), review that one and skip the search.

**If the user named an issue** (`.../-/issues/<n>`, `.../-/work_items/<n>`, `ai_ckeditor#<n>`, or `https://www.drupal.org/i/<n>`), review its open merge request, asking only if there are several:

```bash
# A GitLab issue or work item: <n> is the iid.
glab api --hostname git.drupalcode.org "projects/<namespace>%2F<project>/issues/<n>/related_merge_requests" |
    jq -r '.[] | select(.state == "opened") | .references.full'
# A drupal.org node (drupal.org/i/<n>, /node/<n>): if it moved to a work item, use the one named.
drupalorg mr:list <n> --format=llm
```

**Otherwise**, look for merge requests waiting on you, as reviewer or assignee. Each trailing `<project>!<iid>` names one to pass over: one this session already reviewed.

```bash
bash <this skill's directory>/scripts/find-reviews.sh [<project>!<iid>...]
```

- **0** → merge requests still to review, most recently updated first; take the first. `reviewed=stale` means you reviewed an earlier commit and the author has pushed since: review what changed, and say in the summary that it follows an earlier review.
- **6** → none waiting on you, or every one already reviewed at its current commit (the `skipped` lines on stderr). Report "Nothing to review" and stop.
- **5** → the search could not be read. Report it and stop.

If the author is you, review it when asked, but open the summary by saying you wrote it, so nobody mistakes it for an independent sign-off.

### 2. Gather the context

```bash
bash <this skill's directory>/scripts/review-context.sh <project> <iid> > <tmp>/review.json
```

Exit **5** means the merge request could not be read: report it and stop.

Read the existing threads before forming any opinion, so you don't repeat an earlier review:

```bash
jq -r '.discussions[] | "\(.id) \(if .resolved then "resolved" else "open" end) \(.path // "-"):\(.line // "-") \(.author): \(.body)"' <tmp>/review.json
```

Then resolve the issue:

```bash
ISSUE_REF=$(jq -r '.issue_ref // empty' <tmp>/review.json)
[ -n "$ISSUE_REF" ] && bash <this skill's directory>/scripts/read-issue.sh <project> "$ISSUE_REF" > <tmp>/issue.json
```

Exit codes are in [The issue lives in one of two places](#the-issue-lives-in-one-of-two-places). A null `issue_ref`, or exit **5**, means reviewing without the requirement: do it anyway, and say in the summary that you could not check it against the issue. Exit **7** means a different project's issue: discard it and treat the requirement as unavailable.

Note three values for the steps below: `<head-sha>` and `<base-sha>` (`jq -r '.diff_refs | "head_sha=\(.head_sha) base_sha=\(.base_sha)"' <tmp>/review.json`), and the issue number just read as `<issue-ref>`.

### 3. Read what was actually asked

The issue is the requirement; the merge request description is usually one line. Before opening any file, answer:

- What does the issue ask for, in one sentence?
- What does the diff do that the issue did not ask for?
- What does the issue ask for that the diff does not do?

```bash
jq -r '"\(.source) · \(.status)\n\n\(.title)\n\n\(.description)"' <tmp>/issue.json
```

Scope is the most common real finding.

### 4. Review the diff

The diff is in `<tmp>/review.json`. Fetch whole files only when the hunks are not enough:

```bash
jq -r '.files[] | "=== \(.new_path)\n\(.diff)"' <tmp>/review.json
jq -r '.files[] | select(.too_large or .collapsed) | .new_path' <tmp>/review.json

# <path> is URL-encoded: dots become %2E, slashes %2F.
glab api --hostname git.drupalcode.org \
    "projects/<namespace>%2F<project>/repository/files/<path>/raw?ref=<head-sha>"
```

A file flagged `too_large` or `collapsed` comes with an empty `diff`, which is not "nothing to review". Diff it yourself from the two raw files, `ref=<base-sha>` against `ref=<head-sha>`, with `diff -u`; a new or deleted file has only one side. If even that is too large to read, say in the summary which files went unreviewed.

For a diff of more than a few files, split the review across sub-agents by *concern*, not file, launched together per [Sub-agents](#sub-agents). A reasonable default is one each for correctness, Drupal API conventions, tests and security, each given the diff and the Step 3 summary.

Beyond ordinary code review, check:

- **Scope**: unrelated lint fixes, formatting sweeps and version bumps belong in their own issue; saying so is a legitimate finding.
- **`*.info.yml`**: `core_version_requirement` covers the target branch; dependencies use `project:module`; no `version` key in contrib (drupal.org adds it on packaging).
- **`composer.json`**: constraints agree with `core_version_requirement`; anything new is actually required.
- **Services**: constructor injection, not `\Drupal::` in classes that can take a container; new services declared in `*.services.yml` with their dependencies.
- **Translation**: user-facing strings go through `t()` or `StringTranslationTrait`, with placeholders, not concatenation.
- **Access and input**: routes carry `_permission`, `_entity_access` or `_custom_access`; queries are parameterized; no user input reaches `#markup` unescaped.
- **Render and cache**: render arrays over raw markup, with `#cache` contexts and tags matching what the output varies on.
- **Config**: new keys have schema in `config/schema/`; a shape change to existing config comes with a `hook_update_N`.
- **Hooks**: correct implementation name, and the `#[Hook]` attribute where the target branch supports it.
- **Tests**: new behaviour is covered, extending the right base class.
- **Deprecations**: nothing the target branch has deprecated or the next major removes.
- **Leftovers**: no `dpm()`, `kint()`, `var_dump()`, `dd()`, commented-out blocks or `@todo` without an issue number.

### 5. Read the pipeline, not the badge

A forgiven failure counts like any other, but a failure can predate the branch, so compare per job with the target branch before blaming the change:

```bash
bash <this skill's directory>/scripts/compare-to-target.sh <project> <iid>
```

- **0** → nothing failing, or all pre-existing: mention those in the summary as not this branch's, not as findings.
- **1** → `new:` failures are this branch's: findings. `+` lines are a log diff with numbers masked, so read the log before citing one.
- **6** → no target pipeline to compare: everything under `new:` is a finding, and say it could not be checked.
- **7** → no pipeline, its jobs unreadable, or it is not a success (still running, blocked on a manual job, canceled, red downstream) with no failed job to show: say so in the summary.

Read a log from `pipeline_project_id`, not the fork:

```bash
bash <this skill's directory>/scripts/job-log.sh "$(jq -r '.pipeline_project_id' <tmp>/review.json)" <job-id>
```

Exit **7** means the wrong project or job id: check both.

### 6. Post the findings

Number the findings, blocking first; the numbers are how the user picks which to have fixed in Step 8.

**Report here only** when the user asked for the review in chat, or not to post it: post nothing to GitLab and skip Step 7. Reply as in Step 9.

A finding tied to a line goes inline as a resolvable thread. Write the body to a file, ending with the disclosure line:

```bash
cat > <tmp>/finding.md <<'EOF'
<the finding: what is wrong, why it matters, and the fix>

AI-Generated: Yes
EOF
bash <this skill's directory>/scripts/post-inline-comment.sh <project> <iid> <head-sha> <path> <new-line> <tmp>/finding.md
```

Exit **3** means the author pushed since Step 2, so your line numbers point at other code; nothing was posted. Re-run Step 2, check each finding still holds against the new diff, and post again with the new `<head-sha>` and lines.

Exit **1** means one of:

- GitLab rejected the position, usually a context line without its old-side number. A line on both sides of the diff needs both: pass the old line as the seventh argument. The hunk header (`@@ -4,5 +4,6 @@`) carries the pair.
- GitLab returned `201` but dropped the position, leaving a plain Overview thread; the script detects this and fails.

Never retry with a guessed line number; a comment on the wrong code is worse than none. Fix the line pair or move the point into the summary.

Exit **5** means the merge request could not be read, almost always a transient API failure since Step 2 succeeded. Retry once; if it fails again, move the point into the summary and note the inline comment could not be posted.

A finding an existing thread already raises gets a reply there, not a new thread:

```bash
glab api --hostname git.drupalcode.org -X POST \
    "projects/<namespace>%2F<project>/merge_requests/<iid>/discussions/<discussion-id>/notes" \
    -F "body=@<tmp>/finding.md"
```

Then exactly one summary note, not resolvable, so it neither blocks merging nor counts as an open thread:

```bash
cat > <tmp>/summary.md <<'EOF'
**<verdict>** — <n> blocking, <n> suggestions. Reviewed at <the first 8 characters of head-sha>.

<whether the change does what the issue asked, and anything out of scope>

**Blocking**
1. <finding, with path:line>

**Suggestions**
2. <finding, with path:line>

**Pipeline**: <what Step 5 found: green, new failures, or failures the target branch already has>

AI-Generated: Yes

<!-- loachbot:review <head-sha> -->
EOF
glab mr note create <iid> -R git.drupalcode.org/<namespace>/<project> --resolvable=false -m "$(cat <tmp>/summary.md)"
```

The verdict is one of "Needs work" (something blocks), "Looks good, with suggestions" or "Looks good"; say plainly when the change is good, and drop a heading with nothing under it. The last line is a hidden marker with the full `<head-sha>`: it is how `find-reviews.sh` knows this commit has been reviewed, so never leave it out or shorten it.

### 7. Hand it back

Only when something blocks, and only when `writable` was `true` in Step 2, move the issue to needs-work. The `/do:` lines are drupal.org bot commands, so post them **verbatim**:

```bash
glab issue note <issue-ref> -R git.drupalcode.org/<namespace>/<project> -m "$(cat <<'EOF'
Reviewed [MR !<iid>](https://git.drupalcode.org/<namespace>/<project>/-/merge_requests/<iid>): <n> blocking, comments inline.

AI-Generated: Yes

/do:label ~"state::needsWork"
EOF
)"
```

A drupal.org-only issue has no `/do:` path, so do not attempt this: report the findings, link the issue's `url`, and leave the status change to the user.

When nothing blocks, **stop**. Do not set `state::rtbc`, approve or merge: say nothing blocks and let the user decide.

### 8. Fix it, when asked

Only when the user asks to apply findings to the merge request. This leaves the read-only review: read [references/fix-findings.md](references/fix-findings.md) and follow it.

### 9. Report

Reply with the same shape as the summary note, so a review reads the same wherever it lands:

> \<verdict\>: https://git.drupalcode.org/\<namespace\>/\<project\>/-/merge_requests/\<iid\> — \<n\> blocking, \<n\> suggestions, reviewed at \<short head sha\>
>
> \<the numbered findings, blocking first, each with `path:line` and the fix\>
>
> Pipeline: \<what Step 5 found\>
>
> \<what was posted: n inline threads and a summary, and whether the issue moved to needs work; or "nothing posted", in report-here-only mode\>
>
> **Over to you:**
> - \<decide which findings are worth addressing; "fix 1 and 3" has them applied and their threads resolved\>
> - \<threads stay open until resolved, and `loachbot-gitlab-mr` will not hand the issue back while any are\>
> - \<anything that could not be checked: the issue, a file too large to read, the pipeline\>

List only what applies.

## Rules

- Review exactly one merge request per run; for more, see [Repeated runs](#repeated-runs).
- Read-only against git unless Step 8 is requested: never clone, check out, push, rebase or merge; everything goes through the API, so it may run alongside any other LoachBot run.
<!-- SHARED: one-run-per-clone -->
- One run per base clone at a time. LoachBot skills share `~/Projects/<owner>/<repo>` (GitHub) or `~/Projects/drupalcode/<project>` (drupal.org); two runs fetching, resetting or deleting branches in one clone corrupt each other. Different clones, and sub-agents within a run, may overlap.
<!-- /SHARED: one-run-per-clone -->
- Never approve, set `state::rtbc` or merge. The most this skill sets is `state::needsWork`, and only when a finding genuinely blocks.
- Post inline comments only on lines the diff touches, and one summary note per run, carrying its `loachbot:review` marker; nothing in report-here-only mode.
<!-- SHARED: ai-disclosure -->
- End everything you write to drupal.org (an issue, a description, a comment, a review finding) with `AI-Generated: Yes`, on a line of its own above any `/do:` lines: drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) covers text as well as code, and names comments. A comment that is only a `/do:` command needs none.
<!-- /SHARED: ai-disclosure -->
- Judge the change against the issue and the target branch, not how you would have written it. Style preferences `phpcs` does not enforce are not findings.
