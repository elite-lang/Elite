# Contributing to Elite

Create a short-lived branch from the latest `origin/master`. Use `feature/`,
`fix/`, `stdlib/`, `bootstrap/`, `ci/` or `docs/` to identify the change.
Open a pull request against `master`. Do not push directly to the branch,
force-push it or delete it.

Before merging, sync with the current `master`, resolve all review threads
and wait for the GitHub Actions [CI](.github/workflows/ci.yml) job `build`
to pass on the updated PR. No minimum approval count or commit signature
is required. Use **Squash and merge** and retire the merged head branch.

For bootstrap work, land shared prerequisites before depending on them
in compiler sources. See the [bootstrap plan](doc/design/bootstrap.md#branches).
