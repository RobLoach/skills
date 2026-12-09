<!-- SHARED: repeated-runs -->
# Repeated runs

When the user asks for several runs ("five times", "until there aren't any left", "a sub-agent for each"):

1. Run them one at a time, never overlapping: search results lag, so overlapping runs pick the same item.
2. Keep a list of every item a run ended on, whatever the outcome, and hand it to the next run's pick as items to pass over. A run that stops without parking leaves its item looking untouched, so the next run would otherwise pick it again, and so would the one after that.
3. With sub-agents, give each run its own, launched only after the previous one has reported. Its prompt carries the skill name and arguments, "Follow the skill from Step 1", that list, and "Wait for your own sub-agents to finish before reporting".
4. Stop early on "Nothing to do".
5. Finish with one table: run, item, outcome, link, and what is waiting on the user. The outcome is the run's closing line: `done`, `parked` (with the question), `stopped` (with the reason: CI still pending, a refused push, an unreadable API) or `nothing to do`.
6. Under the table, list once each the items the picks passed over that wait on the user, then say how many runs completed out of how many asked.
<!-- /SHARED: repeated-runs -->
