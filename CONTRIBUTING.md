# Contributing to Elite

Run the relevant tests and commit your changes on a branch. Push the branch
and open a pull request against `master` on GitHub or with the GitHub CLI.

```sh
git push -u origin HEAD
gh pr create --base master
```

Once [CI](.github/workflows/ci.yml) passes the `build` check and review
threads are resolved, you can merge, squash, or rebase the PR.
