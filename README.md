# Swipe to Delete

Clear out your iPhone photo library: swipe left to delete, right to keep. Nothing is deleted until you confirm it, and
your photos never leave your phone.

SwiftUI, iOS 18+. No server and no third-party packages.

## Development
- `sh Core/test.sh` runs the logic tests in Docker; no Mac needed.
- CI builds the app on a GitHub Mac, runs a smoke test on a simulator, and saves its screenshots with the run.
- In Claude Code, `/feature <what you want>` takes a request through six agents, from issue to merged PR: PM, Architect,
  Backend, Frontend, QA and Reviewer (`.claude/agents/`).
