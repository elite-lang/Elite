"""Preflight Elite's merge queue and push one verified feature branch."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

MASTER = "refs/heads/master"
QUEUE = "refs/heads/gh-readonly-queue/master/"
QUERY = """query {
  repository(owner:"elite-lang", name:"Elite") {
    ref(qualifiedName:"refs/heads/master") { target { oid } }
    mergeQueue(branch:"master") {
      entries(first:100) {
        pageInfo { hasNextPage }
        nodes { position state pullRequest { number headRefOid } }
      }
    }
  }
}"""


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def git(*args):
    return run("git", *args)


def source():
    branch = git("symbolic-ref", "HEAD").removeprefix("refs/heads/")
    if branch == "master" or branch.startswith("gh-readonly-queue/"):
        raise RuntimeError("Switch to a feature branch first")
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise RuntimeError("Commit or set aside local changes before preflight")
    return branch, git("rev-parse", "HEAD")


def verify_origin():
    for options in [(), ("--push",)]:
        url = git("remote", "get-url", "--all", *options, "origin")
        if not re.fullmatch(r"(?:https://github.com/|git@github.com:|ssh://git@github.com/)elite-lang/Elite(?:\.git)?/?", url, re.I):
            raise RuntimeError("Expected one elite-lang/Elite origin for both fetch and push")
    if subprocess.run(["git", "config", "--bool", "--get", "remote.origin.mirror"],
                      capture_output=True, text=True).stdout.strip() == "true":
        raise RuntimeError("Refusing a mirror remote")


def register_hook():
    """Enable the tracked hook only when no hook policy is already in use."""
    configured = subprocess.run(["git", "config", "--get", "core.hooksPath"],
                                stdout=subprocess.PIPE, text=True)
    if configured.returncode == 0:
        if configured.stdout.rstrip("\n") != "tools/hooks":
            print("Keeping existing core.hooksPath; automatic setup skipped", file=sys.stderr)
        return
    if configured.returncode != 1:
        configured.check_returncode()

    hooks = Path(git("rev-parse", "--git-path", "hooks"))
    if hooks.is_symlink() or (hooks.exists() and any(
            not item.name.endswith(".sample") for item in hooks.iterdir())):
        print("Keeping existing Git hooks; automatic setup skipped", file=sys.stderr)
        return

    hook = Path(git("rev-parse", "--show-toplevel")) / "tools/hooks/pre-push"
    if not hook.is_file() or not os.access(hook, os.X_OK):
        raise RuntimeError("Missing or non-executable tools/hooks/pre-push")
    git("config", "--local", "core.hooksPath", "tools/hooks")
    print("Enabled tools/hooks/pre-push for this clone", flush=True)


def snapshot():
    repo = json.loads(run("gh", "api", "graphql", "--hostname", "github.com",
                          "-f", "query=" + QUERY))["data"]["repository"]
    if not repo["mergeQueue"]:
        raise RuntimeError("Merge queue unavailable")
    entries = repo["mergeQueue"]["entries"]
    if entries["pageInfo"]["hasNextPage"]:
        raise RuntimeError("Queue too long for a complete snapshot")
    queue = []
    for entry in sorted(entries["nodes"], key=lambda e: e["position"]):
        pr = entry["pullRequest"]
        queue.append((pr["number"], pr["headRefOid"]))
    return repo["ref"]["target"]["oid"], queue


def fetch(ref):
    oid, name = git("ls-remote", "--exit-code", "origin", ref).split()
    if name != ref:
        raise RuntimeError("Unexpected remote ref")
    git("fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
        "origin", oid)
    return oid


def merge(base, head, label):
    result = subprocess.run(["git", "merge-tree", "--write-tree", "--name-only", base, head],
                            stdout=subprocess.PIPE, text=True)
    tree, _, details = result.stdout.partition("\n")
    if result.returncode == 1:
        raise RuntimeError(f"Conflict with {label}:\n{details.strip()}")
    result.check_returncode()
    print(f"OK {label} ({base[:10]})", flush=True)
    return tree


def preflight(head, master, queue):
    if fetch(MASTER) != master:
        raise RuntimeError("master changed, retry")
    tree = merge(master, head, "master")
    base = master
    for number, oid in queue:
        if oid == head:
            raise RuntimeError(f"Already queued as #{number}")
        # Each queue ref names its predecessor. Never guess by PR number or age.
        ref = f"{QUEUE}pr-{number}-{base}"
        try:
            tip = fetch(ref)
        except subprocess.CalledProcessError as error:
            raise RuntimeError(f"Queue ref for #{number} unavailable, retry later") from error
        if git("rev-parse", tip + "^1") != base:
            raise RuntimeError(f"Unexpected queue base for #{number}, retry")
        tree = merge(tip, head, f"queue through #{number}")
        base = tip
    return base, tree


def test_merge(command, base, head, tree):
    # No branch points to this temporary commit.
    commit = git("-c", "user.name=Preflight", "-c", "user.email=preflight@localhost",
                 "commit-tree", tree, "-p", base, "-p", head, "-m", "Local preflight")
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "merged"
        git("worktree", "add", "--quiet", "--detach", str(path), commit)
        try:
            subprocess.run(command, cwd=path, check=True)
        finally:
            git("worktree", "remove", "--force", str(path))


def pull_request(branch, head, title, body):
    repo = "elite-lang/Elite"
    prs = json.loads(run("gh", "pr", "list", "--repo", repo, "--base", "master",
                         "--head", branch, "--state", "open", "--json", "url,isCrossRepository"))
    for pr in prs:
        if not pr["isCrossRepository"]:
            print("Updated", pr["url"])
            return
    if git("ls-remote", "--exit-code", "origin", "refs/heads/" + branch).split()[0] != head:
        raise RuntimeError("Remote branch changed before PR creation")
    subprocess.run(["gh", "pr", "create", "--repo", repo, "--base", "master", "--head", branch,
                    "--title", title, "--body", body], check=True)


def submit(check, command, pr=False, title=None, body=None, hook=False):
    verify_origin()
    branch, head = source()
    if not hook:
        register_hook()
    if hook:
        updates = sys.stdin.read().splitlines()
        if not updates:
            return
        if len(updates) != 1:
            raise RuntimeError("Push exactly one feature branch")
        _, oid, dest, old = updates[0].split()
        if oid != head or dest != "refs/heads/" + branch:
            raise RuntimeError("Only the current branch may be pushed to its matching remote branch")
        if old.strip("0"):
            git("merge-base", "--is-ancestor", old, head)
    master, queue = snapshot()
    if pr:
        title = title or git("log", "-1", "--format=%s", head)
        body = body or git("log", "--reverse", "--format=%s%n%b", master + ".." + head)
        if not body:
            raise RuntimeError("No commits for a PR")
    print(f"{branch} {head[:10]} | queue:", [n for n, _ in queue], flush=True)
    base, tree = preflight(head, master, queue)
    if command:
        test_merge(command, base, head, tree)
    if snapshot() != (master, queue) or source() != (branch, head):
        raise RuntimeError("Queue, master or local checkout changed, retry")
    if check:
        print("Preflight passed")
        return
    verify_origin()
    # Pin the exact tested object, even if HEAD changes while Git is starting.
    subprocess.run(["git", "push", "--no-follow-tags", "--recurse-submodules=no",
                    "origin", f"{head}:refs/heads/{branch}"], check=True)
    if pr:
        pull_request(branch, head, title, body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--pr", action="store_true", help="push and open or reuse a PR against master")
    mode.add_argument("--hook", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--title", help="new PR title (defaults to latest commit subject)")
    parser.add_argument("--body", help="new PR description (defaults to commit messages)")
    mode.add_argument("--check", action="store_true", help="only preflight, do not push")
    parser.add_argument("--run", nargs=argparse.REMAINDER, help="test command in a temporary merged worktree")
    args = parser.parse_args()
    if args.run == []:
        parser.error("--run requires a command")
    if (args.title or args.body) and not args.pr:
        parser.error("--title and --body require --pr")
    try:
        submit(args.check or args.hook, args.run, args.pr, args.title, args.body, args.hook)
    except (RuntimeError, subprocess.CalledProcessError, OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f"Preflight stopped: {error}")


if __name__ == "__main__":
    main()
