"""Chạy: python3 -m unittest discover -s spike/tests"""
import os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import spike  # noqa: E402

FAKE = os.path.join(HERE, "fake_claude.py")


class SpikeWithFakeClaude(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.home = tempfile.mkdtemp()
        cls.old_home = os.environ["HOME"]
        os.environ["HOME"] = cls.home
        os.chmod(FAKE, 0o755)
        cls.wd = tempfile.mkdtemp()

    @classmethod
    def tearDownClass(cls):
        os.environ["HOME"] = cls.old_home

    def test_version(self):
        self.assertTrue(spike.t_version(FAKE)["ok"])

    def test_multiturn(self):
        r = spike.t_multiturn(FAKE, self.wd)
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["turns"][2]["text"], "one two")

    def test_parallel(self):
        r = spike.t_parallel(FAKE, self.wd, n=3)
        self.assertTrue(r["ok"], r)

    def test_mcp_allow(self):
        r = spike.t_mcp(FAKE, self.wd, policy="allow")
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["app_calls"], ["ping_app", "permission_prompt"])
        self.assertIn("pong from app", r["ping_turn"]["text"])

    def test_mcp_deny(self):
        r = spike.t_mcp(FAKE, self.wd, policy="deny")
        self.assertEqual(r["bash_turn"]["text"], "denied")

    def test_resume(self):
        r = spike.t_resume(FAKE, self.wd)
        self.assertTrue(r["ok"], r)
        self.assertTrue(r["transcript_found"])

    def test_bad_token_rejected(self):
        app = spike.FakeApp()
        try:
            env = dict(os.environ, CLAUDETEAM_SOCK=app.path, CLAUDETEAM_TOKEN="wrong")
            sys.path.insert(0, os.path.dirname(HERE))
            import claudeteam_mcp
            old = dict(os.environ)
            os.environ.update(env)
            with self.assertRaises(RuntimeError):
                claudeteam_mcp.call_app("ping_app", {})
            os.environ.clear(); os.environ.update(old)
        finally:
            app.close()

    def test_cache(self):
        r = spike.t_cache(FAKE, self.wd)
        self.assertTrue(r["ok"], r)
        self.assertTrue(r["one_hour_ttl_honored"])
        self.assertIn("d_fork_of_a", r)

    def test_worktree(self):
        repo = tempfile.mkdtemp()
        subprocess.run(["git", "init", "-q", "-b", "main", repo], check=True)
        subprocess.run(["git", "-C", repo, "-c", "user.email=t@t", "-c", "user.name=t",
                        "commit", "-q", "--allow-empty", "-m", "init"], check=True)
        r = spike.t_worktree(FAKE, self.wd, repo=repo)
        self.assertTrue(r["ok"], r)
        branches = subprocess.run(["git", "-C", repo, "branch"], capture_output=True, text=True).stdout
        self.assertNotIn("claude-team/spike", branches)

    def test_full_run_writes_report(self):
        out = tempfile.mkdtemp()
        code = spike.main(["--claude", FAKE, "--out", out, "--only", "version,multiturn"])
        self.assertEqual(code, 0)
        self.assertTrue(any(f.endswith(".md") for f in os.listdir(out)))


if __name__ == "__main__":
    unittest.main()
