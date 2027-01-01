"""Local integration tests. Only GitHub metadata and origin identity are mocked."""
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import push

TOOLS = Path(__file__).resolve().parent


class PushTest(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        env.start()
        self.addCleanup(env.stop)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        push.git("init", "-q", "--bare", "remote")
        push.git("init", "-q", "-b", "master", "repo")
        os.chdir("repo")
        push.git("config", "user.name", "Test")
        push.git("config", "user.email", "test@localhost")
        push.git("config", "core.hooksPath", "/dev/null")
        push.git("remote", "add", "origin", str(Path("../remote").resolve()))
        self.master = self.commit("a", "base")
        push.git("push", "-q", "origin", "master")
        push.git("switch", "-qc", "feature")
        self.head = self.commit("a", "mine")
        self.queue = []
        for name, value in [("verify_origin", None), ("snapshot", (self.master, self.queue))]:
            mock = patch.object(push, name, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)

    def commit(self, path, content):
        Path(path).write_text(content)
        push.git("add", path)
        push.git("commit", "-qm", content)
        return push.git("rev-parse", "HEAD")

    def enqueue(self, number, base, path):
        push.git("switch", "-q", "--detach", base)
        tip = self.commit(path, str(number))
        push.git("push", "-q", "origin", f"HEAD:{push.QUEUE}pr-{number}-{base}")
        push.git("switch", "-q", "feature")
        self.queue.append((number, tip))
        return tip

    def remote(self):
        return push.git("ls-remote", "origin", "refs/heads/feature")

    def test_push_only_head_after_testing_tail(self):
        first = self.enqueue(38, self.master, "b")
        self.enqueue(37, first, "c")
        push.submit(False, [sys.executable, "-c",
                            "assert [open(p).read() for p in 'abc'] == ['mine','38','37']"])
        self.assertEqual(self.remote().split()[0], self.head)
        self.assertFalse(Path("b").exists())
        self.assertEqual(push.git("worktree", "list").count("[feature]"), 1)

    def test_conflict(self):
        self.enqueue(9, self.master, "a")
        with self.assertRaisesRegex(RuntimeError, "#9"):
            push.submit(False, None)
        self.assertFalse(self.remote())

    def test_queue_change(self):
        push.snapshot.side_effect = [(self.master, []), (self.master, [(1, self.head)])]
        with self.assertRaisesRegex(RuntimeError, "changed"):
            push.submit(False, None)
        self.assertFalse(self.remote())

    def test_failure_cleanup(self):
        with self.assertRaises(subprocess.CalledProcessError):
            push.submit(False, [sys.executable, "-c", "raise SystemExit(1)"])
        self.assertEqual(len(push.git("worktree", "list").splitlines()), 1)
        self.assertFalse(self.remote())

    def test_empty_and_protected(self):
        push.submit(True, None)
        push.git("switch", "-q", "master")
        with self.assertRaisesRegex(RuntimeError, "feature branch"):
            push.submit(False, None)
        self.assertFalse(self.remote())

    def test_missing_ref(self):
        self.queue.append((99, self.master))
        with self.assertRaisesRegex(RuntimeError, "unavailable"):
            push.submit(False, None)
        self.assertFalse(self.remote())

    def test_auto_register_once_and_guard_raw_push(self):
        push.git("config", "--unset", "core.hooksPath")
        Path("tools/hooks").mkdir(parents=True)
        for name in ("hooks/pre-push", "push.py"):
            target = Path("tools") / name
            target.write_bytes((TOOLS / name).read_bytes())
            target.chmod(0o755)
        push.git("add", "tools")
        push.git("commit", "-qm", "install tool")
        push.submit(True, None)
        self.assertEqual(push.git("config", "--local", "--get", "core.hooksPath"), "tools/hooks")
        before = Path(".git/config").stat().st_mtime_ns
        push.submit(True, None)
        self.assertEqual(Path(".git/config").stat().st_mtime_ns, before)
        # The actual hook must reject this local origin before contacting GitHub.
        result = subprocess.run(["git", "push", "origin", "feature"], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Expected one elite-lang/Elite origin", result.stderr)
        self.assertFalse(self.remote())

    def test_preserve_hooks_path(self):
        push.submit(True, None)
        self.assertEqual(push.git("config", "--get", "core.hooksPath"), "/dev/null")

    def test_preserve_default_hooks(self):
        push.git("config", "--unset", "core.hooksPath")
        hook = Path(".git/hooks/pre-commit")
        hook.parent.mkdir(exist_ok=True)
        hook.write_text("# existing hook")
        push.submit(True, None)
        self.assertEqual(hook.read_text(), "# existing hook")
        self.assertEqual(subprocess.run(["git", "config", "--get", "core.hooksPath"]).returncode, 1)

    def test_hook_rejects_wrong_destination(self):
        update = f"refs/heads/feature {self.head} refs/heads/master {self.master}"
        with patch.object(sys, "stdin", io.StringIO(update)):
            with self.assertRaisesRegex(RuntimeError, "matching remote branch"):
                push.submit(True, None, hook=True)
        self.assertFalse(self.remote())

    def test_master_conflict(self):
        push.git("switch", "-q", "master")
        new = self.commit("a", "upstream")
        push.git("push", "-q", "origin", "master")
        push.git("switch", "-q", "feature")
        push.snapshot.return_value = (new, [])
        with self.assertRaisesRegex(RuntimeError, "Conflict with master"):
            push.submit(False, None)
        self.assertFalse(self.remote())

    def test_create_and_reuse(self):
        with patch.object(push, "run", side_effect=['[]', self.head]), patch.object(subprocess, "run") as call:
            push.pull_request("feature", self.head, "Title", "Body")
            self.assertEqual(call.call_args.args[0][:3], ["gh", "pr", "create"])
        with patch.object(push, "run", return_value='[{"url":"pr","isCrossRepository":false}]'), patch.object(subprocess, "run") as call:
            push.pull_request("feature", self.head, "Title", "Body")
            call.assert_not_called()


if __name__ == "__main__":
    unittest.main()
