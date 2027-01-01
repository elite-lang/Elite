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

## Queue-aware publishing

Use Python 3.10+, Git 2.38+ and an authenticated GitHub CLI. Run from a
clean feature branch with `origin` pointing to `elite-lang/Elite`.

```sh
python3 tools/push.py --check
python3 tools/push.py --pr --title "Describe the change" --body "Summary and test results"
```

Without `--pr` the default action is push only. A new PR defaults to the
latest commit subject and all branch commit messages. Review these before
publishing. An existing open PR for this branch against master receives the
new commits and keeps its title and description. If PR creation fails after
the push, repeat the command. This never requests a merge.

The tool checks master and each cumulative GitHub queue ref in queue order.
If the queue is empty it checks master alone. Missing refs, changed snapshots,
conflicts and test failures stop publication. Retry when the queue stabilizes.
For a queue-only conflict coordinate with the preceding PR or wait for it to
land. Never merge a queue ref into a feature branch. A preflight covers one
snapshot and cannot reserve a queue position. Repeat `--check` before enqueueing.

To test a trusted combined tree, put a command last, for example
`python3 tools/push.py --check --run python3 -B tools/test_push.py`.
It runs in a temporary detached worktree, which is removed afterwards.
This is not a sandbox. Review queued code before running it. Default checks
only simulate merges. Run the tool tests locally with `python3 -B tools/test_push.py`.

For a local guard against accidental raw pushes, opt in with
`git config --local core.hooksPath tools/hooks` only if there are no existing
hooks or hooksPath settings to preserve. This affects the whole clone and
runs the checked-out hook on branches that contain it. The hook only allows
a single matching feature branch on origin and repeats preflight. Other
clones need their own setup. Local hooks are bypassable, so keep branch
protection and queue CI enabled.
