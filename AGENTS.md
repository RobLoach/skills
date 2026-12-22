# Working on this repository

Every skill here is a `SKILL.md` plus the scripts beside it, under `skills/<name>/`, and
optionally `references/*.md`: guidance only some runs need, linked from `SKILL.md` and
read on demand. CI runs two checks on push and pull request, and they are worth running
first rather than last:

```bash
python3 .github/scripts/validate-skills.py
bash tests/run.sh
```

The first holds the skills to the invariants below. The second runs their scripts
against canned API responses and checks exit codes, output and what was never posted;
it needs `bash` and `jq`, and no network.

No dependencies beyond `python3`, plus ShellCheck when it is installed. CI pins ShellCheck
(a checksummed release tarball, version set in `.github/workflows/validate.yml`) and fails
if it is not that version, while the validator only skips ShellCheck when it is missing,
so a laptop without it passes a weaker check than the pull request will — and one with a
different version may disagree with CI. PyYAML is used as an extra frontmatter check when
it can be imported; the built-in parser is stricter, so its absence changes nothing.

## The invariants it enforces

Most of these are not guessable from reading one skill, which is why they are written
down here rather than left to be rediscovered:

- **Frontmatter is YAML that real loaders accept.** Quote any value that contains `: ` or
  ` #`, or starts with one of `` [ ] { } , & * ! | > ' " % @ ` # ``; the validator rejects
  it unquoted, because `description: Note: fix one` is an error to an agent's YAML parser.
- **`name` matches the directory, and `metadata.homepage` is exactly
  `https://github.com/RobLoach/skills/blob/main/skills/<name>/SKILL.md`.** Any `github-*`
  key fails: those are added to an installed copy by `gh skills install`; do not commit
  them.
- **Every `bash`, `sh` and `shell` block must parse** — in each `SKILL.md`, each
  `references/*.md`, `README.md` and this file. The validator substitutes `<placeholders>` and runs `bash -n`, so a snippet
  can be a template but not a fragment.
- **Every `scripts/*.sh` must be referenced from its `SKILL.md` or a reference file, and
  every referenced script must exist.** An unreferenced script is dead weight the agent
  will never run. A script only ever called by a sibling, as `"$HERE/<name>.sh"`, counts
  as referenced: `pick-issue.sh` runs `check-parked.sh` so the agent does not have to.
- **Every `references/*.md` must be linked from its `SKILL.md`, and every linked
  reference must exist.** Same reasoning as scripts.
- **A script marked `# SHARED:` must be byte-identical in every skill that carries a
  copy.** Sharing is opt-in, by that marker, rather than inferred from the filename — two
  skills can legitimately each have their own `setup-worktree.sh`. If you change one copy,
  change all of them in the same commit.
- **A `# SHARED-BLOCK: name` … `# /SHARED-BLOCK: name` region must be identical in every
  script that carries it, and appear in at least two.** For the function two otherwise
  different scripts must agree on - how a pipeline's jobs are read, what makes an
  `origin` the right one - where sharing the whole file is not possible.
- **A `<!-- SHARED: name -->` … `<!-- /SHARED: name -->` section must be identical
  wherever it appears, and must appear in at least two files (`SKILL.md` or
  `references/*.md`).** Same
  reasoning: the skills are standalone copies rather than includes, so shared guidance
  drifts a sentence at a time unless something holds it together. Markers are exact —
  each alone on its line, a lowercase-hyphenated name, no trailing space — and anything
  resembling one that is not exact fails rather than being ignored. Every opener needs
  its matching closer, sections do not nest, and a name appears once per file.
- **A script's `# Exit codes:` block must list exactly the codes it really exits with.**
  Not more, not fewer. `64` for usage and `0` for success are exempt.
- **`SKILL.md` and its reference files must say what the agent should do about every
  code a script can hand back, at every place they name the script.** The exit code exists only to steer the
  agent, so one with no instruction beside it is a branch met at runtime with nothing to
  go on. Each `scripts/<name>.sh` mention is checked on its own, over the text from it to
  the next script mention or the next heading at the same or a higher level than the one
  it sits under. A script run by bare name inside a shell block (`bash <name>.sh`,
  `./<name>.sh`) is a call site too, while a bare name in prose is only a mention; codes count as `**4**`, in a bullet or in prose. Handling a code at one
  call site does not cover another call of the same script, so a second call of a
  template needs its own bullets, or "Any other non-zero", which covers everything
  unlisted in that region only. A skill whose `SKILL.md` carries the default rule (in
  the shared `conventions` section: a code not listed where its script runs means relay
  stderr, report it and stop) is exempt: there, list a code beside a call only when it
  does something else — park, retry, continue, skip, or a warning such as "never run it
  again". A bullet that only says "report it and stop" restates the default; leave it
  out. The validator matches the rule's opening sentence verbatim (`DEFAULT_EXIT_RULE`),
  so reword it there and in every skill together. `loachbot-triage`, `loachbot-status`
  and `loachbot-cleanup` do not carry it, so every code still needs a line at every
  call site there.
- **`README.md` lists every skill, and anchors resolve.** Each skill must appear as
  `/<name>` (the slash command list). In `README.md`, each `SKILL.md` and each reference
  file, every `](#anchor)` must match a heading of the same file by GitHub's slug rules:
  a section renamed or moved out otherwise leaves the steps that point at it pointing
  at nothing.
- **Scripts start with a shebang and pass ShellCheck.**

## Conventions the validator cannot check

- **Exit codes are the interface.** A script hands control back to the agent through its
  exit code and its stderr; the `SKILL.md` turns each one into a decision. Prefer a new
  code over a new output format. A code should mean the same thing in every script, so an
  agent that has learned one skill is not wrong in the next. New codes follow this table:

  | Code | Meaning |
  |------|---------|
  | `3` | A conflict the script will not resolve for you |
  | `4` | Held by another worktree or run |
  | `5` | Could not be read: unknown, never "no" |
  | `6` | Nothing to do, or not yet |
  | `7` | Not yours to touch |

  One known exception: `job-log.sh` exits `7` for a log it could not read, where the
  table says `5`. The two CI waiters and `compare-to-target.sh` share a second family: `1` failures this branch introduced, `2`
  only failures the target already had, `7` no verdict, `8` still pending, `9` usable
  with a warning.
- **A write with an order, a lease or a guard is a script's job.** Parking (`park.sh`,
  `park-mr.sh`), pushing and opening a Pull Request or merge request (`push-fix.sh`,
  `push-pr.sh`, `push-fork.sh`, `open-mr.sh`), filing a plan (`file-plan.sh`) and removing
  a worktree (`teardown-worktree.sh`) each
  have a step that must come first or a read that must not fail open. Written out as a
  `bash` block, that logic is retyped by the agent every run and tested by nobody.
  `teardown-worktree.sh` is the only thing that removes a run's worktree, at the end of
  a run and at the start of the next: it keeps one whose commits are on no remote, which
  a forced `git worktree remove` would not, and the setup scripts exit `4` when it does.
- **Picking is a script's job.** `pick-issue.sh`, `pick-pr.sh`, `find-issues.sh`,
  `pick-mr.sh` and `find-reviews.sh` apply the ordering and every skip rule, and print a
  `skipped <ref>: <reason>` line on stderr for each candidate passed over. The agent
  relays those; it does not re-derive them. A new reason to skip belongs in the script
  and in `tests/run.sh`, not in prose. The four fixers' picks also judge one named item
  by the same rules, and only read: repeated runs pick every item up front, then hand
  each to its own sub-agent, three at a time and never two on one base clone.
- **Composed text travels in a file.** A title, body or comment the agent wrote goes
  through `--body-file`, `git commit -F` or a quoted heredoc, and a title read back from
  the API goes into a variable. Retyped inside double quotes, a backtick or `$` in it is
  run by the shell.
- **Everything posted to drupal.org says `AI-Generated: Yes`.** The policy covers text
  as well as code, so that means comments too, not only merge request descriptions.
- **A read whose absence is meaningful is taken in two steps.** `gh` and `glab` exit
  non-zero on a 404, and under `set -euo pipefail` that ends the run before it can act on
  what it found. Assign first, then test — never `X=$(api … | jq …)` where a missing `X`
  is the case you care about.
- **Configuration is `LOACHBOT_`-prefixed.** `LOACHBOT_PROJECTS_DIR`,
  `LOACHBOT_GITLAB_HOST`, `LOACHBOT_CHECKS_INTERVAL` and so on. A bare `INTERVAL` collides
  with whatever the caller happens to have exported.
- **Comment why, not what.** The headers here explain the trap that made the code look
  the way it does — two hostnames for one service, a green pipeline hiding red jobs, a
  `201` that silently dropped a comment's position. That is the part a reader cannot
  recover from the code.
- **A report is copied, not composed, where a script knows the answer.** The CI waiters
  end stdout with `report: <sentence>`, and the handback and the closing report quote
  it: "the pipeline is green" is otherwise the sentence most easily said of a pipeline
  with forgiven failures, or of a project with no CI. The four fixers share one report
  shape (`closing-lines`): outcome, `Next`, `Changed`, `Verified`, the skill's own
  lines, then a count of what else waits on the user. `log-run.sh` keeps one line per run in
  `<projects dir>/.loachbot/runs.tsv` for `loachbot-status` to read.
- **Say what a run must not do.** Each skill's `Rules` section bounds it: what it may post,
  what it may push to, what it may never set. New behaviour usually needs a new rule.
- **Parking is per-skill and not shared.** The GitHub skills and `loachbot-gitlab-mr` park
  by renaming to ` (Needs Info)`; `loachbot-gitlab-issue` parks with a `state::blocked`
  label, because an issue in somebody else's queue is not a title to rewrite. The three
  share a 0/5/6 contract but not an implementation. Each script's header says which it is.
  `park.sh` and `park-mr.sh` do the parking for the first two, and `--lift` undoes it.
  `loachbot-status` recognises both, so a new way to park needs a line there.

## Tests

`tests/run.sh` puts a fake `gh`, `glab` and `docker` (`tests/bin/`) first on `PATH`; git
itself is real, run against repositories in a temporary directory. Each serves a
fixture per endpoint from a per-test directory, fails like a 404 when there is none, and
logs every call, so a test can assert that nothing was posted. A new script, exit code
or skip rule gets a test there; the failure paths matter most, since those are the ones
a live run rarely exercises.

## Adding a skill

Copy the nearest existing skill and work from it — `loachbot-github-issue` for a GitHub
workflow, `loachbot-gitlab-issue` for a drupal.org one — then run the validator. Add the
skill to `README.md`: the feature list, its own section with examples, and the slash
command list under Installation. If it leaves anything waiting on the user, teach
`loachbot-status` to show it.
