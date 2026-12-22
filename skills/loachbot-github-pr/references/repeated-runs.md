# Repeated runs

<!-- SHARED: repeated-runs -->
When the user asks for several runs ("five times", "until there aren't any left", "a sub-agent for each"):

1. Pick every item first, in this session: run Step 1's search up to the number asked (or until it finds nothing), adding each pick to the items to pass over, since search results lag and overlapping runs would pick the same item. Picking only reads: lift no park, claim nothing, push nothing. Stop early on "Nothing to do".
2. Give each pick its own sub-agent, at most three at a time, and never two whose items share a base clone (the same `<owner>/<repo>` or drupal.org project): those wait for the one before to report. Its prompt carries the skill name, the item to pass to Step 1 as the one named, "Follow the skill from Step 1", and "Wait for your own sub-agents to finish before reporting".
3. Without sub-agents that run in parallel, run the picks one at a time, each after the previous one has reported.
4. Finish with one table (run, item, outcome, link, the run's `Next` line), then the items this session parked, once each, the count of others passed over, and how many runs completed out of how many asked.
<!-- /SHARED: repeated-runs -->
