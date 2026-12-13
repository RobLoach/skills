# Repeated runs

<!-- SHARED: repeated-runs -->
When the user asks for several runs ("five times", "until there aren't any left", "a sub-agent for each"):

1. Run them one at a time: search results lag, so overlapping runs pick the same item.
2. Keep a list of every item a run ended on, whatever the outcome, and hand it to the next run's pick as items to pass over; a run that stops without parking leaves its item looking untouched.
3. With sub-agents, launch each run's only after the previous one has reported. Its prompt carries the skill name and arguments, "Follow the skill from Step 1", that list, and "Wait for your own sub-agents to finish before reporting".
4. Stop early on "Nothing to do".
5. Finish with one table (run, item, the run's closing line, link, what is waiting on the user), then the passed-over items that wait on the user, once each, and how many runs completed out of how many asked.
<!-- /SHARED: repeated-runs -->
