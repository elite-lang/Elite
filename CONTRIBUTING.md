# Contributing to Elite

Create a short-lived branch from the latest `origin/master`. Use `feature/`,
`fix/`, `stdlib/`, `bootstrap/`, `ci/` or `docs/` to identify the change.
Open a pull request against `master`. Do not push directly to the branch,
force-push it or delete it.

Resolve all review threads and wait for the GitHub Actions [CI](.github/workflows/ci.yml)
job `build` to pass on the latest PR commit. No minimum approval count or
commit signature is required.

Once authorized to merge, use `gh pr merge <number>` to join the merge
queue for `master`. GitHub tests the PR with the latest base and preceding
changes before squash merging. Avoid pushing updates just to keep up with
`master`. If the PR leaves the queue without merging, resolve any conflicts
or failed checks before rejoining. Confirm the PR is marked `MERGED`.

For bootstrap work, land shared prerequisites before depending on them
in compiler sources. See the [bootstrap plan](doc/design/bootstrap.md#branches).
