# Clamperl

macOS 27 menu bar app (SwiftUI, Swift 6 strict concurrency). The Xcode project is generated from `project.yml` with XcodeGen.

## Working on it

- Run `./scripts/test.sh` before you open or update a PR. It regenerates the project and runs the tests, the same way CI does.
- When you add or remove files or change `project.yml`, run `xcodegen generate` and commit `Clamperl.xcodeproj`. CI fails if it's stale.
- Don't bump `MARKETING_VERSION` or `CURRENT_PROJECT_VERSION`. The release workflow sets the version from the tag.

## PRs

- PRs get squash merged, so the PR title becomes the commit on main, and the next version is picked from those titles. Use Conventional Commits:
  - `feat: ...` gives a minor bump, `fix: ...` or `perf: ...` a patch bump, and `feat!: ...` (or a `BREAKING CHANGE:` footer) a major bump.
  - `docs`, `chore`, `ci`, `refactor`, `test`, `build` and `style` don't trigger a release.
- Wait for the `CI` and `PR title` checks before merging: `gh pr checks <n> --watch`, then `gh pr merge <n> --squash --delete-branch`.

## Releasing

"Merge and release" means: merge the PR, then run `./scripts/release.sh`.

- Each push to main runs `release.yml`. It tests the commit, works out the next version, and builds a single unsigned draft release, replacing any older draft.
- `release.sh` waits for that run on the latest main, then signs the draft with the update key from the keychain and publishes it as latest. If nothing releasable has landed, it does nothing.
- It's safe to run from several threads at once. There's only ever one draft, and a lock in `/tmp` keeps the signing steps from overlapping. When two PRs land close together they ship as one release, which is fine.
- Never put the signing key in CI and never publish a release by hand. `sign-release.sh` checks build attestations, the version, and the embedded public key.
