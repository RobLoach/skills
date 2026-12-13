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
- **4** → another live worktree has the branch, or an earlier run's worktree or branch holds commits on no remote; stderr names it. Report it and stop, never removing it by hand: it may be the only copy of somebody's work. `loachbot-cleanup` clears what is safe to lose.
- Any other non-zero → stderr names what failed. Report it and stop.

Fix only the findings the user picked, by their review number. One commit per finding when asked, each message written to a file and committed with `git -C <worktree-path> commit -F <tmp>/commit-message.txt`, as `Issue #<issue-ref>: <the finding, briefly>`. Then push and wait for every job, forgiven ones included.

<!-- SHARED: gitlab-push -->
```bash
bash <this skill's directory>/scripts/push-fork.sh <worktree-path> <fork-remote> <fork-branch> <remote-sha>
```

`<fork-remote>`, `<fork-branch>` and `<remote-sha>` are the `remote=`, `fork_branch=` and `remote_sha=` setup printed; leave `<remote-sha>` off when it was empty. The push is forced but leased against that SHA, so somebody else's push to the shared fork since then is refused, not overwritten. Each later push in this run (a CI fix) replaces `<remote-sha>` with the last `pushed=` value.

- **0** → pushed. Note `pushed=`.
- **3** → somebody else pushed since. Stop and say so, never fetch and retry; the next run builds on their work.
- **7** → `<fork-remote>` is not a fork remote of this clone, and nothing was pushed. Report it and stop.
- Any other non-zero → git's message is on stderr. Report it and stop.
<!-- /SHARED: gitlab-push -->

```bash
bash <this skill's directory>/scripts/wait-for-pipeline.sh <project> <iid> "$(git -C <worktree-path> rev-parse HEAD)"
```

<!-- SHARED: gitlab-wait-for-pipeline -->
Run it with a 10-minute tool timeout (600000 ms): it waits up to `LOACHBOT_PIPELINE_TIMEOUT` (7 minutes) and ends, comparison included, within `LOACHBOT_PIPELINE_CEILING` (9 minutes), and a shorter limit kills it before it can exit with a code.

Act on its exit code:

- **0** → every job passed, or the commit configures no CI. Its output says which: with "treating the project as having no CI", nothing verified the change, so say that wherever "the pipeline is green" would be said. Continue.
- **1** → `new:` lists what this branch introduced. **Fix all of it, forgiven or not**, delegating as Sub-agents says, with the worktree path and the proving command, then push and wait again; at most two attempts. `+` lines are a log diff with numbers masked: a lead, not a verdict. A job failing on both branches whose logs could not be compared is listed here too, since it cannot be proven pre-existing.
- **2** → every failure also fails on the target branch. Fix nothing and work around nothing (skipped tests, baseline entries, `allow_failure` edits); name them as pre-existing wherever "the pipeline is green" would be said.
- **7** → the pipeline could not be read, or it ended other than success with no failed job to show for it (a blocking manual job, a canceled run, a downstream pipeline it cannot read). Unknown is not passing: stop here, and report it with the URL.
- **8** → still running, or no pipeline has appeared yet, when the call ended. Run it again; after three runs, stop here, and report the pending jobs with the URL.

Read a failing job's log before guessing from its name, from the pipeline project the wait prints (it may be the parent, not the fork):

```bash
bash <this skill's directory>/scripts/job-log.sh <pipeline-project> <job-id>
```

Exit **7** means the wrong project or job id: check both. Then reproduce it locally before pushing a guess.
<!-- /SHARED: gitlab-wait-for-pipeline -->

After two failed attempts, or after **7** or **8**, report the failing or pending jobs and stop without resolving threads.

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
