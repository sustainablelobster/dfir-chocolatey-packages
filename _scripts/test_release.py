import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.root)
        env = patch.dict(os.environ, GITHUB_OUTPUT="outputs", GITHUB_STEP_SUMMARY="summary",
                         GITHUB_SHA="abc", GITHUB_RUN_ID="123", GITHUB_REPOSITORY="test/test")
        env.start()
        self.addCleanup(env.stop)

    def output(self):
        return {key: json.loads(value) for key, value in
                (line.split("=", 1) for line in Path("outputs").read_text().splitlines())}

    def test_index(self):
        for name in ("dcode", "aleapp", "aleapp-gui"):
            path = Path("reports", "report-" + name)
            path.mkdir(parents=True)
            (path / "candidate.json").write_text(json.dumps({
                "package": name, "version": "1.2", "unchanged": name != "aleapp", "sha256": "hash"}))
        with patch.dict(os.environ, MODE="discover", PACKAGES='["dcode","aleapp","aleapp-gui","missing"]'):
            release.index()
        self.assertEqual(self.output(), {"packages": ["aleapp", "aleapp-gui"],
                                         "families": ["aleapp"], "releases": {"aleapp": "hash"}})

    def test_isolation(self):
        jobs = [{"name": n, "conclusion": "success"} for p in ("dcode", "aleapp", "hindsight")
                for n in release.required(p) if n not in ("aleapp CLI/GUI coexistence", "hindsight (upgrade)")]
        with patch.dict(os.environ, PACKAGES='["dcode","aleapp","hindsight"]',
                        RELEASES='{"dcode":"x","aleapp":"y","hindsight":"z"}'), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output()["ready"], {"dcode": "x"})

    def candidate(self):
        spec = b"<package><metadata><id>demo</id><version>1.2</version></metadata></package>"
        Path("metadata").mkdir()
        Path("metadata/demo.nuspec").write_bytes(spec)
        with zipfile.ZipFile("demo.nupkg", "w") as package:
            package.writestr("demo.nuspec", spec)
        digest = hashlib.sha256(Path("demo.nupkg").read_bytes()).hexdigest().upper()
        Path("candidate.json").write_text(json.dumps({
            "version": "1.2", "package": "demo", "sourceCommit": "abc",
            "sha256": digest, "archive": "demo.nupkg"}))
        return digest

    def test_integrity(self):
        digest = self.candidate()
        release.verify(self.root, "demo", digest)
        with patch.dict(os.environ, GITHUB_SHA="different"):
            with self.assertRaises(ValueError):
                release.verify(self.root, "demo", digest)
        Path("demo.nupkg").write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "SHA256"):
            release.verify(self.root, "demo", digest)

    def test_recovery(self):
        digest = self.candidate()
        remote = self.root / "remote.git"
        release.git("init", "--bare", str(remote))
        release.git("init", "-b", "master")
        release.git("config", "user.name", "test")
        release.git("config", "user.email", "test@example.invalid")
        Path("demo").mkdir()
        Path("demo/demo.nuspec").write_text("old")
        release.git("add", "demo")
        release.git("commit", "-m", "base")
        release.git("remote", "add", "origin", str(remote))
        release.git("push", "origin", "master")
        base = release.git("rev-parse", "HEAD")
        run = subprocess.run

        def fake_download(args, **kwargs):
            if args[0] != "gh":
                return run(args, **kwargs)

        with patch("subprocess.run", side_effect=fake_download), patch("release.upload") as upload:
            upload.side_effect = TimeoutError
            with self.assertRaises(TimeoutError):
                release.publish_one("demo", digest, self.root, "")
            release.git("reset", "--hard", base)
            with self.assertRaisesRegex(RuntimeError, "unresolved"):
                release.publish_one("demo", digest, self.root, "")
            upload.assert_called_once()
            release.git("push", "origin", ":refs/tags/pending/demo-1.2")
            upload.side_effect = None
            release.publish_one("demo", digest, self.root, "")
            self.assertFalse(release.git("ls-remote", "origin", "refs/tags/pending/*"))
            self.assertTrue(release.git("ls-remote", "origin", "refs/tags/demo-1.2"))


if __name__ == "__main__":
    unittest.main()
