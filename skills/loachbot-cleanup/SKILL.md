---
name: loachbot-cleanup
description: Find and remove what LoachBot runs left behind on this machine - stale git worktrees, their branches and fork remotes, DDEV projects and database containers - keeping anything with uncommitted or unpushed work. Local only. Use when the user wants to clean up after LoachBot, free the disk or ports old runs hold, asks what worktrees are left over, or asks to "run LoachBot Cleanup".
effort: low
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-cleanup/SKILL.md
    license: MIT
---
# LoachBot Cleanup

Every LoachBot run works in a throwaway worktree and removes it when it ends. A run
that is interrupted, or stops on an error, does not. This skill finds what was left
under `~/Projects` (or `LOACHBOT_PROJECTS_DIR`) and removes the part that is provably
safe to lose. It never fetches, pushes or calls an API.

## Prerequisites

`git`. `docker`, `ddev` and `jq` are used when present, to find the containers and DDEV
projects that outlive a deleted worktree; without them those are simply not looked for.

Do not run this while another LoachBot run is working: a worktree it made in the last
hour is kept for that reason, but a longer run is not protected.

## Step 1: List

```bash
bash <this skill's directory>/scripts/cleanup.sh
```

- **0** → one line per item, tab-separated: `remove` or `keep`, the kind (`worktree`,
  `branch`, `remote`, `ddev`, `container`), its name, the base clone, and why.
- **6** → nothing was left behind. Say so and stop.
- **1** → only `--apply` exits 1; without it, treat it as a failure to report.

Show the user both groups, `keep` first, since those are the ones that need them:

```
**Kept** - these hold work that exists nowhere else
- <worktree path>: <why> (uncommitted changes, 2 commit(s) on no remote, …)

**To remove**
- <n> worktrees, <n> branches, <n> remotes, <n> DDEV projects, <n> containers
  <the list, when it is short; per base clone, when it is long>
```

If the user only asked what is left over, stop here.

## Step 2: Remove

When the user asked for a cleanup, or approves the list:

```bash
bash <this skill's directory>/scripts/cleanup.sh --apply
```

It judges everything again, so anything that changed since Step 1 is kept.

- **0** → each `remove` line is now `removed`. Report the counts.
- **1** → something could not be removed; its `failed` line names the command. Report
  what was removed and what failed, and do not retry by hand with more force.
- **6** → nothing was left to remove.

## Step 3: Report

Say what was removed, in counts, then list every `keep` line with its path and reason:
those are the user's to look at. For a worktree kept for unpushed commits, the useful
next step is usually to re-run the skill that made it (`issue-<n>` and `fix/issue-<n>`
are an Issue Fixer's, `mr-<n>` the MR Fixer's), which picks the work up where it
stopped.

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- **Remove only through the script.** Never `rm -rf` a worktree, `git branch -D` or
  `git worktree remove --force` by hand to get past a `keep` or a `failed`: the script's
  refusal is the safeguard.
- **Never touch a base clone's own checkout**, a branch whose name is not a run's, or
  any clone without a `<base>.worktrees` directory beside it.
- **Nothing remote.** No push, no branch deletion on a remote, no closing of anything.
  Deleting the remote branch of a merged Pull Request is the hosting service's job.
