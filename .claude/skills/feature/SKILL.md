---
name: feature
description: Takes a feature request or bug report from idea to merged pull request using the pm, architect, backend, frontend, qa and reviewer agents. Use when the user types /feature or asks the team of agents to build or fix something.
argument-hint: <what you want>
---
Run the team on this request: $ARGUMENTS

You coordinate. Give each agent the issue number and what it needs from earlier steps, and relay the results in a line or two
between steps. Skip an agent only when it has nothing to do (no design change, no UI change), and say so. The reviewer is
never skipped.

1. **pm** writes the issue. If it comes back with a question for the user, ask it before going on.
2. Start a branch from an up-to-date main.
3. **architect** updates the design.
4. **backend** and **frontend** build at the same time, in one message with two Agent calls. They own different folders.
5. **qa** adds tests and runs the Core tests.
6. Commit, push, and open a PR that says what changed and how it was tested, with `Closes #<issue>`.
7. At the same time, **reviewer** reviews the PR and **qa** checks CI and the screenshots.
8. **pm** checks the result against the criteria.
9. When the reviewer approved the latest commit, and QA and the PM passed it:
   `gh pr merge <pr> --auto --squash --delete-branch`. Confirm it merged and that CI on main is green.

Send problems from steps 5 to 8 back to the agent that owns the code (SendMessage keeps its context), then repeat from
step 5. Any new commit needs a new review. After three rounds without passing, stop and tell the user what's stuck and what
you'd suggest.

Finish with: what changed, the PR link, what still needs checking on a real iPhone, and an offer to send a TestFlight build.
