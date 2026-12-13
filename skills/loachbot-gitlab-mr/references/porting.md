# Porting a merge request

For "a new merge request doing what !\<iid\> does, but targeting \<branch\>", or a forward-port. The placeholders are `SKILL.md`'s.

Run Steps 1-2 on the original, then let its setup prepare the remotes, and branch from the target instead:

```bash
RC=0
bash <this skill's directory>/scripts/setup-worktree.sh <project> mr <iid> >/dev/null || RC=$?
echo "setup-worktree.sh exit $RC"
```

Exit **0** or **3** → continue: a port branches from the target, so the original's rebase conflict does not matter. **4**, **7** or any other non-zero → handle it as in Step 3, and do not continue.

```bash
cd "${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/drupalcode/<project>"
WT="$PWD.worktrees/port-<iid>-<branch>"
echo "WT=$WT"
git worktree add -b port-<iid>-<branch> "$WT" upstream/<branch> &&
    git -C "$WT" cherry-pick -x <oldest-sha>^..<newest-sha>
```

The printed `WT=` is `<port-worktree-path>`. Resolve conflicts by Step 3's rule: mechanical only, else ask per Step 5. Then push a new branch and open the merge request **on the fork** (`source_project_id=` from Step 1's pick), targeting the project. The title is the original's, read from the pick, not retyped:

```bash
git -C <port-worktree-path> push -u fork-mr-<iid> "HEAD:refs/heads/<issue-ref>-<branch>" &&
    echo "pushed=$(git -C <port-worktree-path> rev-parse HEAD)"
printf 'Port of !%s to %s.\n\nAI-Generated: Yes\n' <iid> <branch> > <tmp>/mr-description.md
TITLE=$(jq -r '.title' <tmp>/mr.json) || exit 1
TARGET_ID=$(glab api --hostname git.drupalcode.org "projects/<namespace>%2F<project>" | jq -r '.id // empty')
if [[ $TARGET_ID =~ ^[0-9]+$ ]]; then
    glab api --hostname git.drupalcode.org -X POST "projects/<source-project-id>/merge_requests" \
        -f "source_branch=<issue-ref>-<branch>" -f "target_branch=<branch>" \
        -f "target_project_id=$TARGET_ID" \
        -f "title=$TITLE (<branch>)" -F "description=@<tmp>/mr-description.md" |
        jq -r '"\(.web_url) iid=\(.iid)"'
else
    echo "cannot read the project id; nothing created"
fi
```

A number after `iid=` is the new merge request's `<iid>`; anything else means it was not created: report it and stop.

Then Steps 4 and 6 on the new merge request, in `<port-worktree-path>`. It still pushes to `fork-mr-<iid>`, the original's remote on the same fork, with `<fork-branch>` now `<issue-ref>-<branch>` and `<remote-sha>` the `pushed=` printed above.

Tear down both worktrees, since setup also made `mr-<iid>`. The port goes first, while the remote it was pushed to still exists:

```bash
for WT in <port-worktree-path> "${LOACHBOT_PROJECTS_DIR:-$HOME/Projects}/drupalcode/<project>.worktrees/mr-<iid>"; do
    bash <this skill's directory>/scripts/teardown-worktree.sh "$WT" || echo "teardown-worktree.sh exit $? for $WT"
done
```

Exit **7** means that worktree was kept, and stderr says why: usually commits that were never pushed. Leave it, and tell the user where it is. Any other non-zero means a git command failed: report it, and remove nothing by hand.

For a big forward-port, first triage the candidate commits (already on the target, applies cleanly, needs adapting, not applicable) in parallel read-only sub-agents, one per slice, then cherry-pick only what they cleared.
