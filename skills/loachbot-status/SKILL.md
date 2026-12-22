---
name: loachbot-status
description: Show what the LoachBot skills have left waiting on you across GitHub and drupal.org - parked questions to answer, Pull Requests and merge requests to review, unresolved review threads, and what is still queued for the fixers. Read-only. Use when the user asks what is waiting on them, what LoachBot is blocked on, for a status or overview of their open issues, Pull Requests and merge requests, or to "run LoachBot Status".
effort: low
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-status/SKILL.md
    license: MIT
---
# LoachBot Status

Every other LoachBot skill works one item and hands something back to you: a question, a
review, a thread to resolve. This is the view across all of them. It reads and reports,
and changes nothing on either service.

## Prerequisites

`jq`, and at least one of:

- `gh`, authenticated (`gh auth status`), for GitHub.
- `glab`, authenticated for `git.drupalcode.org`
  (`glab auth status --hostname git.drupalcode.org`), for drupal.org.

A service whose CLI is missing or logged out
is reported as not checked, never as empty.

## Step 1: Read both services

Run each of the two whose CLI is installed, in parallel.

```bash
bash <this skill's directory>/scripts/github-status.sh
```

Add `<owner>/<repo>` to look at one repository when the user named one.

- **0** - one line per item on stdout: `<kind>`, reference, URL, title, tab-separated.
- **5** - a search could not be read. Report GitHub as unavailable, with the message
  from stderr, and carry on with the other service.
- **6** - nothing of yours is open on GitHub. Say so in one line.

```bash
bash <this skill's directory>/scripts/gitlab-status.sh
```

- **0** - one line per item, in the same four columns.
- **5** - the user or a list could not be read. Report drupal.org as unavailable, with
  the message from stderr.
- **6** - nothing is open on drupal.org. Say so in one line.

```bash
bash <this skill's directory>/scripts/recent-runs.sh
```

- **0** - the last 20 runs on this machine, newest first: time (UTC), skill, how it ended, link, and what the run said to do next.
- **6** - no run has been logged here. Leave the group out.

## Step 2: Report

Group by whose move it is, not by service, and put your moves first. Leave out any
heading with nothing under it. Every item is a link.

```
**Waiting on you**
- Answer: <link> - <title>
- Review: <link> - <title>
- Resolve threads: <link> - <title>

**Waiting on a fixer**
- <link> - <title>, and the skill that takes it

**Waiting on somebody else**
- <link> - <title>

**Recent runs**
- <date> <skill> <outcome>: <link> - <next>

**Not checked**: <service>, and why
```

What each kind means, and where it goes:

| Kind | Service | Meaning | Group |
|------|---------|---------|-------|
| `answer` | both | Parked with a question for you. Reply on the item; the next fixer run resumes it. | You |
| `review` | GitHub | A ready Pull Request: review it, send it back to Draft with comments, or merge. | You |
| `review` | drupal.org | Somebody else's merge request naming you reviewer: `loachbot-gitlab-review`. | You |
| `threads` | drupal.org | Your merge request has unresolved review threads; it is not handed back until they are dealt with. | You |
| `queued` | GitHub | An assigned issue: `loachbot-github-issue` takes it. | Fixer |
| `draft` | GitHub | A draft Pull Request: `loachbot-github-pr` takes it once it has feedback from you. | Fixer |
| `conflict` | drupal.org | Your merge request no longer merges: `loachbot-gitlab-mr`. | Fixer |
| `claimed` | drupal.org | An issue still assigned to you. If no run is working on it, one stopped early: `loachbot-gitlab-issue` resumes it. | Fixer |
| `open` | drupal.org | Your merge request, waiting on a maintainer. | Somebody else |

An `answer` item you have already replied to still shows as `answer` until a fixer run
un-parks it: say so once under the group; do not open each one to check.

End by offering the single most useful next command, such as "Run LoachBot Issues" when
only `queued` items are left.

## Rules

<!-- SHARED: plain-report -->
- Report plainly. No preamble, no recap of the steps taken, no praise, no hedging, no filler: every line is a fact, a link or an instruction.
<!-- /SHARED: plain-report -->
- **Read-only.** No comment, label, title, assignment, reaction or push, not even to
  un-park an item the user has clearly answered.
- **Do not start another skill**, and do not open items one by one: the three scripts are
  the whole budget.
- **Never report a service you could not read as empty.**
