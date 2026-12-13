# Fixing findings

Only when the user asks to apply findings to the merge request. This leaves the read-only review and works under `loachbot-gitlab-mr`'s rules: push only to `fork-mr-<iid>`, only with a `--force-with-lease` against a SHA you noted, and never merge. The placeholders are `SKILL.md`'s.

Take a worktree on the fork's branch, rebased:

```bash
RC=0
WT=$(bash <this skill's directory>/scripts/setup-worktree.sh <project> mr <iid>) || RC=$?
echo "setup-worktree.sh exit $RC WT=$WT"
```

Its stderr carries `remote=fork-mr-<iid>` (`<fork-remote>`, the merge request's own remote for its fork), `fork_branch=` (`<fork-branch>`) and `remote_sha=` (`<remote-sha>`). On **0**, the printed `WT=` is the `<worktree-path>` every later block works in. Act on the printed exit code:

- **3** → the rebase conflicted and was aborted. Leave it to `loachbot-gitlab-mr`; report it and stop.
- **7** → the branch lives in the project itself, not a fork, so pushing would rewrite the canonical repository. Report it and stop.
- **4** → another live worktree (named on stderr) has the branch. Remove it only if it is a LoachBot worktree under `<project>.worktrees/` and `git -C <stale-path> status --short` prints nothing: `git worktree remove <stale-path>`, then `git worktree prune`, and rerun. Otherwise it may hold somebody's uncommitted work: report it and stop.
- Any other non-zero → stderr names what failed. Report it and stop.

Fix only the findings the user picked, by their review number. One commit per finding when asked, each message written to a file and committed with `git -C <worktree-path> commit -F <tmp>/commit-message.txt`, as `Issue #<issue-ref>: <the finding, briefly>`. Then push and wait for every job, forgiven ones included.

<!-- SHARED: gitlab-push -->
Push to the fork, leased against the `remote_sha=` setup printed, not the remote-tracking ref: a fetch since then would move that onto somebody else's push to the shared fork, and the force would overwrite it. An empty `<remote-sha>` leases "must not exist yet".

```bash
git -C <worktree-path> push --force-with-lease="refs/heads/<fork-branch>:<remote-sha>" \
    <fork-remote> "HEAD:refs/heads/<fork-branch>" &&
    echo "pushed=$(git -C <worktree-path> rev-parse HEAD)"
```

`<fork-remote>` is the `remote=` setup printed. Each later push in this run (a CI fix) uses the same command with `<remote-sha>` replaced by the last `pushed=` value, so it is leased against your own push. If the lease is refused, somebody else pushed since: end as Stopped and say so, never fetch and retry; the next run builds on their work.
<!-- /SHARED: gitlab-push -->

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <iid> "$(git -C <worktree-path> rev-parse HEAD)"
```

Run it with a 10-minute tool timeout (600000 ms): it waits up to `LOACHBOT_PIPELINE_TIMEOUT` (7 minutes) and ends, comparison included, within `LOACHBOT_PIPELINE_CEILING` (9 minutes).

- **0** → every job passed, or the commit configures no CI. Continue.
- **1** → `new:` lists what the fixes broke. Fix it and push again; after two attempts, report the failing jobs and stop without resolving threads.
- **2** → only failures the target branch already has. Fix nothing; name them in the report.
- **7** → the pipeline could not be read, or it ended other than success with no failed job to show for it (a blocking manual job, a canceled run, a downstream pipeline it cannot read). Report it with the URL and stop.
- **8** → still running, or no pipeline has appeared yet. Run it again; after three runs, report the pending jobs and stop.

Read a failing job's log with Step 5's `job-log.sh`, from the pipeline project the wait prints.

Once pushed and green, reply on and resolve each fixed finding's thread, passing the commit that fixed it:

```bash
bash <this skill's directory>/scripts/resolve-threads.sh <project> <iid> <commit-sha> <discussion-id>...
```

- **0** → resolved. Report the commits.
- **1** → the threads named on stderr were not resolved; resolving needs the author or a maintainer. Report them.
- **5** → the merge request, or your own user, could not be read. Report it. A rerun is safe: a thread whose last note is already your reply is resolved without replying again.

Then tear down the worktree:

<!-- SHARED: teardown -->
```bash
bash <this skill's directory>/scripts/teardown-worktree.sh <worktree-path>
```

- **0** → the worktree, its local branch and its fork remote are gone.
- **7** → kept, and stderr says why: usually commits that were never pushed. Leave it, and tell the user where it is.
- Any other non-zero → stderr names the git command that failed. Report it; remove nothing by hand.
<!-- /SHARED: teardown -->

Report each finding fixed with its commit, each thread resolved, and any finding or thread left as it was and why. The head commit has moved, so the review's marker no longer matches it: a later `find-reviews.sh` lists the merge request as `reviewed=stale`, which is right.
