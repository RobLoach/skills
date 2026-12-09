---
name: loachbot-status
description: Show what the LoachBot skills have left waiting on you across GitHub and drupal.org - parked questions to answer, Pull Requests and merge requests to review, unresolved review threads, and what is still queued for the fixers. Read-only. Use when the user asks what is waiting on them, what LoachBot is blocked on, for a status or overview of their open issues, Pull Requests and merge requests, or to "run LoachBot Status".
metadata:
    author: RobLoach
    homepage: https://github.com/RobLoach/skills/blob/main/skills/loachbot-status/SKILL.md
    license: MIT
---
# LoachBot Status

The other LoachBot skills each work one item and stop, and every one of them hands
something back to you: a question, a review, a thread to resolve. This skill is the view
across all of them - what is waiting on you, and what is waiting on a fixer.

It reads and reports. It changes nothing, on either service.

## Prerequisites

`jq`, and at least one of:

- `gh`, authenticated (`gh auth status`), for GitHub.
- `glab`, authenticated for `git.drupalcode.org`
  (`glab auth status --hostname git.drupalcode.org`), for drupal.org.

Run every script below from this skill's directory. A service whose CLI is missing or
logged out is left out of the report, and the report says so - a missing section must
never read as "nothing waiting there".

## Step 1: Read both services

Run each of the two for which the CLI is installed. They are independent; run them in
parallel.

```bash
bash scripts/github-status.sh
```

Add `<owner>/<repo>` to look at one repository when the user named one.

- **0** - one line per item on stdout: `<kind>`, reference, URL, title, tab-separated.
- **5** - a search could not be read. Report GitHub as unavailable, with the message
  from stderr, and carry on with the other service.
- **6** - nothing of yours is open on GitHub. Say so in one line.

```bash
bash scripts/gitlab-status.sh
```

- **0** - one line per item, in the same four columns.
- **5** - the user or a list could not be read. Report drupal.org as unavailable, with
  the message from stderr.
- **6** - nothing is open on drupal.org. Say so in one line.

## Step 2: Report

Group by whose move it is, not by service, and put your moves first. Leave out any
heading with nothing under it. Every item is a link.

```
**Waiting on you**
- Answer: <link> - <title>            (kind `answer`)
- Review: <link> - <title>            (kind `review`)
- Resolve threads: <link> - <title>   (kind `threads`)

**Waiting on a fixer**
- <link> - <title>, and the skill that takes it

**Waiting on somebody else**
- <link> - <title>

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

An `answer` item you have already replied to still shows as `answer`: only a fixer run
un-parks it. Do not open each one to check - say once, under the group, that answered
ones resume on the next run.

End with the single most useful next command, such as "Run LoachBot Issues" when the
only things left are `queued`. Offer it; do not run it.

## Rules

- **Read-only.** No comment, label, title, assignment, reaction or push - not even to
  un-park an item the user has clearly answered. That is the fixer's write.
- **Do not start another skill.** Name the one that takes each item and stop.
- **Do not open items one by one.** The two scripts are the whole budget; a status that
  costs a hundred API calls is one nobody runs.
- **Never report a service you could not read as empty.**
