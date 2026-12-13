# Skills

A collection of AI agent skills for maintaining open-source projects: they plan issues, fix them, and tidy the pull requests, one item at a time, with you as the reviewer.

## Features

- [GitHub Planner](#github-planner): Creates issues aligned with project goals
- [GitHub Issue Fixer](#github-issue-fixer): Implements one assigned issue at a time and opens a Pull Request
- [GitHub Pull Request Fixer](#github-pull-request-fixer): Addresses feedback within draft Pull Requests
- [GitLab Planner](#gitlab-planner): Plans issues for a drupal.org project and files the approved ones
- [GitLab Issue Fixer](#gitlab-issue-fixer): Claims one drupal.org issue and opens a merge request for it
- [GitLab Merge Request Fixer](#gitlab-merge-request-fixer): Rebases one drupal.org merge request and makes every CI job green
- [GitLab Merge Request Reviewer](#gitlab-merge-request-reviewer): Reviews one drupal.org merge request and posts its findings inline
- [Triage](#triage): Reads the issues other people filed and proposes what to do with each
- [Status](#status): Shows what is waiting on you, and what is waiting on a fixer, across both
- [Cleanup](#cleanup): Removes the worktrees, branches and containers interrupted runs left behind

## The loop

The GitHub skills chain together through GitHub itself — self-assignment is the handoff, and you are the review step in the middle:

```
Planner       files the issues you approve, assigned to you
                  │
Issue Fixer       picks one up, opens a Pull Request, assigned to you
                  │
You               review it, leave inline comments, set it back to Draft
                  │
PR Fixer          addresses the comments, marks it ready for review
                  │
You               merge it
```

The GitLab skills chain the same way, with a `state::` label on the issue as the handoff:

```
Planner           files the issues you approve, unassigned in the project's queue
                      │
Issue Fixer       claims an issue, opens a merge request, unassigns, state::needsReview
                      │
Reviewer          reads it against the issue, comments inline, state::needsWork
                      │
You               decide what the findings are worth, address them, resolve the threads
                      │
MR Fixer          rebases onto the target branch, makes every CI job green, state::needsReview
                      │
A maintainer      reviews and commits it
```

Nothing moves without you, and none of the skills merges, approves, or sets `state::rtbc`. Issues other people file enter either loop through [Triage](#triage), and when you lose track of whose move it is, [Status](#status) tells you.

## Installation

1. Ensure you have the dependencies available:
   - Coding agent like [OpenCode](https://opencode.ai/) or [Claude Code](https://claude.com/claude-code)
   - [GitHub CLI](https://cli.github.com/) (`gh`), authenticated `gh auth status`
   - `git` and [`jq`](https://jqlang.org/)
   - For the GitLab skills: [GitLab CLI](https://gitlab.com/gitlab-org/cli) (`glab`), authenticated `glab auth status --hostname git.drupalcode.org`; an SSH key on your drupal.org account; `git` 2.38 or newer
   - Optional, for the GitLab skills: [DDEV](https://ddev.com/) or Docker to run tests locally before pushing, and [`drupalorg`](https://github.com/mglaman/drupalorg-cli) for projects whose issues never moved to GitLab, Drupal core among them

2. Install every skill with `gh`:
   ```bash
   for skill in $(gh api repos/robloach/skills/contents/skills --jq '.[].name'); do
       gh skills install robloach/skills "$skill" --scope user --agent claude-code --force
   done
   ```
   Swap `--agent` for your agent (`gh skills install --help` lists them). `gh skills` is in preview, so check `--help` if the flags have changed. Or copy each `skills/<name>/` folder into your agent's skills directory, such as `~/.claude/skills/`.

3. You're good to go! Run "Plan some issues for my most popular repo" to try it out.

Each skill also answers to its own name as a slash command — `/loachbot-github-planner`, `/loachbot-github-issue`, `/loachbot-github-pr`, `/loachbot-gitlab-planner`, `/loachbot-gitlab-issue`, `/loachbot-gitlab-mr`, `/loachbot-gitlab-review`, `/loachbot-triage`, `/loachbot-status`, `/loachbot-cleanup` — on agents that support them.

To update them later: `gh skills update --all`. An update leaves behind a script that was renamed upstream; the skill no longer calls it, so it is harmless.

## Skills

### GitHub Planner

Reads a repository, learns its goals, and proposes a numbered, prioritized plan. Pick the items to file as issues; the Issue Fixer works them from there. It can plan several repositories at once.

```
Run LoachBot Planner
Plan some issues for my most popular repo
Plan pntr_physfs and pntr_pixelfont, then file P1 and F2
```

### GitHub Issue Fixer

Picks one issue *created by and assigned to you*, implements the fix in a git worktree, opens a Pull Request, and verifies CI. For feedback, comment inline and set the PR back to Draft for the *Pull Request Fixer*.

Commenting on an issue moves it to the front; untouched issues are taken oldest first. An issue whose body says `Blocked by #<n>` waits until that one is closed.

```
Run LoachBot Issues
Run LoachBot Issues six times
LoachBot Issue fixes until there aren't any more left
```

### GitHub Pull Request Fixer

Finds a draft Pull Request with feedback from you, addresses it in a dedicated worktree, reacts with 🚀 to each comment it handled, verifies CI, then marks the PR ready for review.

A Pull Request has to be **open**, a **draft**, **authored by you** and **assigned to you** to be picked up. A draft with no feedback on it is left alone.

```
Run LoachBot Pull Requests
Address the feedback on my recent pull request
Run LoachBot Pull Requests until there aren't any left
```

### GitLab Planner

Reads a [drupal.org](https://www.drupal.org) project, learns its goals, and proposes a set of issues to file in its GitLab queue. Every issue names the branch it lands on and uses only the project's existing labels.

Everything it files is unassigned and waits for your explicit approval first.

```
Run LoachBot GitLab Planner
Plan some issues for ai_ckeditor
Plan issues for https://www.drupal.org/project/ai_ckeditor
```

### GitLab Issue Fixer

Picks up one open [drupal.org](https://www.drupal.org) issue you reported, claims it with `/do:assign me`, implements the fix on the issue's fork, opens a merge request, then unassigns itself and sets `state::needsReview`.

It only claims issues **you reported**, unless you name one directly, and skips anything with an open merge request, already in review, or blocked by an open issue. Each run ends with a todo list of what it could not do for you, such as recording your contribution credit.

```
Work on https://git.drupalcode.org/project/ai_ckeditor/-/work_items/3615836
Pick up the next drupal.org issue on ai_image_crop
Run LoachBot GitLab Issues until there aren't any left
```

### GitLab Merge Request Fixer

Takes one of your open [drupal.org](https://www.drupal.org) merge requests, rebases it onto its target branch, resolves what it safely can, and makes **every** CI job green — including the ones a green badge forgives (see the [FAQ](#faq)) — before handing the issue back for review.

Name a merge request, or let it find one of yours with a failing job or a conflict. It pushes only to the issue fork, and will not hand back while review threads are unresolved.

```
Rebase https://git.drupalcode.org/project/ai_ckeditor/-/merge_requests/23
Fix the merge conflicts and pipeline on ai_image_crop!14
Make a new MR that does what ai!33 does, but targets 2.x
Run LoachBot MRs until there aren't any left
```

### GitLab Merge Request Reviewer

Reviews one [drupal.org](https://www.drupal.org) merge request — yours or somebody else's — against its issue and Drupal's conventions, then posts its findings as resolvable inline threads plus one summary. It sets `state::needsWork` only when a finding blocks.

Ask for the review "here" to get a numbered list without posting, or ask it to fix the findings afterwards.

```
Review https://git.drupalcode.org/project/ai_ckeditor/-/merge_requests/23
Review the MR for https://www.drupal.org/i/3586558, just give me the review here
Review the merge requests waiting on me
```

### Triage

Lists the open issues other people filed on your GitHub repositories or drupal.org projects that nobody has looked at, checks each for duplicates, missing information and whether it is already fixed, and proposes a verdict and a reply. It applies only the ones you approve.

An accepted issue becomes work for a fixer. On GitHub that means a new issue in your own words that references the report, because the Issue Fixer only works issues you wrote.

```
Run LoachBot Triage
Triage the new issues on RobLoach/node-raylib
Go through the untriaged issues on ai_ckeditor
```

### Status

Reads GitHub and drupal.org and reports whose move everything is: questions waiting on your answer, reviews waiting on you, and what is still queued for a fixer. It also lists the most recent runs on this machine, from the run log. Read-only.

```
Run LoachBot Status
What is LoachBot waiting on me for?
```

### Cleanup

Finds what interrupted runs left on your machine — worktrees, their branches and fork remotes, DDEV projects, database containers — and removes it. Anything with uncommitted or unpushed work is kept and listed. Local only.

```
Run LoachBot Cleanup
What worktrees has LoachBot left behind?
```

## Customization

The skills bake in a few defaults, so feel free to bend them to your own workflow:

- **Run log**: each fixer and review run appends one line (time, skill, outcome, link, what to do next) to `~/Projects/.loachbot/runs.tsv`.
- **Clone location**: base clones go in `~/Projects/<owner>/<repo>` (`~/Projects/drupalcode/<project>` for GitLab), with throwaway worktrees beside them in `<base>.worktrees/`. Set `LOACHBOT_PROJECTS_DIR` to move them. The skills treat the base clone as theirs, so don't share it with your own working clone; they stop rather than discard unpushed work.
- **Namespace and host**: the GitLab skills assume drupal.org's `project/` namespace at `git.drupalcode.org`. `LOACHBOT_GITLAB_NAMESPACE` and `LOACHBOT_GITLAB_HOST` override both.
- **Waiting**: how long a script waits on CI or drupalbot is set by `LOACHBOT_*` variables, listed in that script's header.
- **Commit style**: inherited from your global settings. The GitLab skills additionally follow drupal.org's `Issue #<id>: <description>` convention.

Record changes in your agent's memory or project instructions rather than editing `SKILL.md`, which `gh skills update` overwrites — or pin with `gh skills install --pin <tag-or-sha>`.

## Development

Run the checks CI runs before opening a Pull Request:

```bash
python3 .github/scripts/validate-skills.py
bash tests/run.sh
```

See [`AGENTS.md`](AGENTS.md) for what they check and the conventions they cannot.

## FAQ

**Why does my issue/PR title end with "(Needs Info)"?**

A run hit something needing your judgment, so it posted a comment saying what it needs and parked the item. Reply to that comment; the next run resumes with your answer. The *GitLab Issue Fixer* parks with a `state::blocked` label instead of renaming.

**Why does it react with 🚀 instead of resolving my review comments?**

A reaction works on every kind of feedback, not just inline threads, and survives force-pushes. Since LoachBot runs as you, a 🚀 you add yourself hides that comment from later runs — use another emoji.

**Why is everything on drupal.org marked `AI-Generated: Yes`?**

Drupal.org's [AI policy](https://www.drupal.org/docs/develop/issues/issue-procedures-and-etiquette/policy-on-the-use-of-ai-when-contributing-to-drupal) requires disclosure, for comments as well as code.

**Does it record my drupal.org contribution credit?**

No — there is no API for it. The *GitLab Issue Fixer* reminds you in its closing todo list.

**Do the GitLab skills work on Drupal core, whose issues are still on drupal.org?**

Mostly. The MR Fixer and Reviewer work normally, reading the issue with the `drupalorg` CLI. The Planner hands you its plan to file by hand. The Issue Fixer can't claim there, so it stops.

**My drupal.org pipeline is green. Why do the GitLab skills say a job failed?**

Drupal.org's CI template marks some jobs `allow_failure: true`, so they fail without failing the pipeline. The skills read each job's own result: the Fixers fix them, the Reviewer raises them, and the Planner files issues for standing ones.

**Can I point it at a single repository?**

Yes — name it, e.g. "run LoachBot Issues on RobLoach/skills", or ask from inside a checkout. With none named, the fixers search your whole account. The GitLab skills also take a reference directly: `ai_ckeditor!23`, `ai_ckeditor#3615836`, or a URL.

## License

[MIT](LICENSE)
