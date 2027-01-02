import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile
from urllib.error import HTTPError, URLError

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.root)
        env = patch.dict(os.environ, GITHUB_OUTPUT="outputs", GITHUB_STEP_SUMMARY="summary",
                         GITHUB_SHA="abc", GITHUB_RUN_ID="123", GITHUB_REPOSITORY="test/test", BUILD_RESULT="success")
        env.start()
        self.addCleanup(env.stop)

    def output(self):
        return {key: value if key == "mode" else json.loads(value) for key, value in
                (line.split("=", 1) for line in Path("outputs").read_text().splitlines())}

    def test_dispatch_and_schedule(self):
        # Run the real catalog planner against this checkout without updating files.
        repo = Path(__file__).resolve().parents[1]

        def plan(event, **settings):
            env = dict(os.environ, EVENT=event, CRON="", REVISION="", RELEASE="false",
                       REQUESTED_PACKAGE="", GITHUB_OUTPUT=str(self.root / "outputs"))
            env.update(settings)
            subprocess.run([sys.executable, "_scripts/plan_package_tests.py"], cwd=repo,
                           env=env, check=True, capture_output=True)
            return self.output()

        auto = plan("schedule", CRON="17 */6 * * *")
        self.assertEqual(auto["mode"], "discover")
        self.assertEqual(auto["packages"], sorted(p.parent.name for p in repo.glob("*/update.ps1")))
        weekly = plan("schedule", CRON="37 3 * * 0")
        self.assertEqual(weekly["mode"], "validate")
        self.assertEqual(weekly["packages"], sorted(p.parent.name for p in repo.glob("*/*.nuspec")))
        pair = plan("workflow_dispatch", REQUESTED_PACKAGE="aleapp-gui", RELEASE="true")
        self.assertEqual(pair, {"packages": ["aleapp", "aleapp-gui"], "mode": "manual"})
        for settings in ({"RELEASE": "true"}, {"REVISION": "1.2"},
                         {"REQUESTED_PACKAGE": "aleapp", "REVISION": "1.2 bad"}):
            with self.assertRaises(subprocess.CalledProcessError):
                plan("workflow_dispatch", **settings)

    def test_index(self):
        for name in ("dcode", "aleapp", "aleapp-gui"):
            path = Path("reports", "report-" + name)
            path.mkdir(parents=True)
            (path / "candidate.json").write_text(json.dumps({
                "package": name, "version": "1.2", "unchanged": name != "aleapp", "sha256": "hash"}))
        with patch.dict(os.environ, MODE="discover", BUILD_RESULT="failure", PACKAGES='["dcode","aleapp","aleapp-gui","missing"]'):
            release.index()
        self.assertEqual(self.output(), {"packages": ["aleapp", "aleapp-gui"],
                                         "families": ["aleapp"], "releases": {"aleapp": "hash"},
                                         "checks": [{"package": "aleapp", "mode": "fresh"},
                                                    {"package": "aleapp-gui", "mode": "fresh"},
                                                    {"package": "aleapp", "mode": "upgrade"}]})

    def test_single_flattened_report_gets_runtime_check(self):
        reports = Path("reports")
        reports.mkdir()
        (reports / "candidate.json").write_text(json.dumps({
            "package": "tableau-imager", "version": "20.3.0.1",
            "unchanged": False, "sha256": "hash"}))
        with patch.dict(os.environ, MODE="validate", PACKAGES='["tableau-imager"]'):
            release.index()
        self.assertEqual(self.output(), {"packages": ["tableau-imager"], "families": [],
                                         "releases": {}, "checks": [{"package": "tableau-imager", "mode": "fresh"}]})
        Path("outputs").unlink()
        with patch.dict(os.environ, MODE="manual", REQUESTED="tableau-imager", PACKAGES='["tableau-imager"]'):
            release.index()
        self.assertEqual(self.output()["checks"], [{"package": "tableau-imager", "mode": "fresh"},
                                                   {"package": "tableau-imager", "mode": "upgrade"}])

    def test_missing_reports_fail_closed_on_green_build(self):
        with patch.dict(os.environ, MODE="validate", PACKAGES='["tableau-imager"]'):
            with self.assertRaisesRegex(ValueError, "Missing candidate reports"):
                release.index()
        reports = Path("reports")
        reports.mkdir()
        (reports / "candidate.json").write_text(json.dumps({
            "package": "tableau-imager", "version": "20.3.0.1", "sha256": "hash"}))
        with patch.dict(os.environ, MODE="discover", PACKAGES='["tableau-imager","dcode"]'):
            with self.assertRaisesRegex(ValueError, "Missing candidate reports"):
                release.index()
        with patch.dict(os.environ, MODE="discover", BUILD_RESULT="failure", PACKAGES='["tableau-imager","dcode"]'):
            release.index()
        self.assertEqual(self.output()["releases"], {"tableau-imager": "hash"})

    def test_ambiguous_or_wrong_flat_report_rejected(self):
        reports = Path("reports")
        reports.mkdir()
        flat = reports / "candidate.json"
        flat.write_text(json.dumps({"package": "dcode", "unchanged": True}))
        with patch.dict(os.environ, MODE="discover", PACKAGES='["tableau-imager"]'):
            with self.assertRaisesRegex(ValueError, "Unexpected or duplicate report"):
                release.index()
        flat.write_text(json.dumps({"package": "tableau-imager", "unchanged": True}))
        with patch.dict(os.environ, MODE="validate", PACKAGES='["tableau-imager"]'):
            with self.assertRaisesRegex(ValueError, "did not produce a candidate"):
                release.index()
        nested = reports / "report-tableau-imager"
        nested.mkdir()
        (nested / "candidate.json").write_bytes(flat.read_bytes())
        with patch.dict(os.environ, MODE="discover", PACKAGES='["tableau-imager"]'):
            with self.assertRaisesRegex(ValueError, "Ambiguous report layout"):
                release.index()

    def test_isolation(self):
        releases = ("dcode", "aleapp", "hindsight")
        jobs = [{"name": n, "conclusion": "success"} for p in releases
                for n in release.required(p, releases) if n not in ("aleapp CLI/GUI coexistence", "hindsight (upgrade)")]
        with patch.dict(os.environ, PACKAGES='["dcode","aleapp","hindsight"]',
                        RELEASES='{"dcode":"x","aleapp":"y","hindsight":"z"}'), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output()["ready"], {"dcode": "x"})

    def test_routine_validation_has_no_upgrade_or_release(self):
        for name in ("dcode", "aleapp", "aleapp-gui"):
            path = Path("reports", "report-" + name)
            path.mkdir(parents=True)
            (path / "candidate.json").write_text(json.dumps({
                "package": name, "version": "1.2", "unchanged": False, "sha256": "hash"}))
        names = ["aleapp", "aleapp-gui", "dcode"]
        with patch.dict(os.environ, MODE="validate", PACKAGES=json.dumps(names)):
            release.index()
        self.assertEqual(self.output(), {"packages": names, "families": ["aleapp"], "releases": {},
                                         "checks": [{"package": p, "mode": "fresh"} for p in names]})
        Path("outputs").unlink()
        jobs = [{"name": n, "conclusion": "success"} for p in names for n in release.required(p, {})]
        with patch.dict(os.environ, PACKAGES=json.dumps(names), RELEASES="{}"), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output(), {"ready": {}})
        self.assertIn("no release upgrade requested", Path("summary").read_text())

    def test_release_upgrade_remains_mandatory(self):
        names = ["aleapp", "aleapp-gui"]
        for name in names:
            path = Path("reports", "report-" + name)
            path.mkdir(parents=True)
            (path / "candidate.json").write_text(json.dumps({
                "package": name, "version": "1.2", "unchanged": False, "sha256": name}))
        with patch.dict(os.environ, MODE="manual", REQUESTED="aleapp", PACKAGES=json.dumps(names)):
            release.index()
        self.assertEqual(self.output(), {"packages": names, "families": ["aleapp"],
                                         "releases": {"aleapp": "aleapp"},
                                         "checks": [{"package": p, "mode": "fresh"} for p in names]
                                                   + [{"package": "aleapp", "mode": "upgrade"}]})
        Path("outputs").unlink()
        jobs = [{"name": n, "conclusion": "success"} for p in names for n in release.required(p, {})]
        with patch.dict(os.environ, PACKAGES=json.dumps(names), RELEASES='{"aleapp":"aleapp"}'), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output(), {"ready": {}})
        self.assertIn("aleapp (upgrade)", Path("summary").read_text())
        Path("outputs").unlink()
        jobs.append({"name": "aleapp (upgrade)", "conclusion": "success"})
        with patch.dict(os.environ, PACKAGES=json.dumps(names), RELEASES='{"aleapp":"aleapp"}'), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output(), {"ready": {"aleapp": "aleapp"}})
        # If both packages are real releases, the unchanged-companion
        # exception cannot turn either missing upgrade into a pass.
        Path("outputs").unlink()
        with patch.dict(os.environ, PACKAGES=json.dumps(names), RELEASES='{"aleapp":"aleapp","aleapp-gui":"gui"}'), \
                patch("subprocess.check_output", return_value=json.dumps([{"jobs": jobs}])):
            release.gate()
        self.assertEqual(self.output(), {"ready": {}})

    def candidate(self, name="demo", *, version="1.2", source_spec=None, packed_spec=None, unchanged=False):
        spec = f"<package><metadata><id>{name}</id><version>{version}</version></metadata></package>".encode()
        Path("metadata").mkdir()
        Path("metadata", name + ".nuspec").write_bytes(source_spec or spec)
        archive = name + ".nupkg"
        with zipfile.ZipFile(archive, "w") as package:
            package.writestr(name + ".nuspec", packed_spec or spec)
        digest = hashlib.sha256(Path(archive).read_bytes()).hexdigest().upper()
        Path("candidate.json").write_text(json.dumps({
            "version": version, "package": name, "sourceCommit": "abc",
            "sha256": digest, "archive": archive, "unchanged": unchanged,
            "previousVersion": version if unchanged else "1.1"}))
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

    def test_unchanged_companion_build_not_release(self):
        sha = self.candidate("aleapp-gui", unchanged=True)
        # This is the real build entry point used by the Windows job.
        Path("candidate").mkdir()
        for file in (Path("candidate.json"), Path("aleapp-gui.nupkg"), Path("metadata")):
            file.rename(Path("candidate", file.name))
        with patch.dict(os.environ, RUNNER_TEMP=str(self.root), PACKAGE="aleapp-gui"):
            release.check_build()
        with self.assertRaisesRegex(ValueError, "Unexpected release manifest"):
            release.verify(self.root / "candidate", "aleapp-gui", sha)
        selected = Path("reports/report-aleapp")
        selected.mkdir(parents=True)
        (selected / "candidate.json").write_text(json.dumps({"package": "aleapp", "unchanged": False,
                                                              "version": "1.3", "sha256": "new"}))
        companion = Path("reports/report-aleapp-gui")
        companion.mkdir()
        (companion / "candidate.json").write_bytes(Path("candidate/candidate.json").read_bytes())
        with patch.dict(os.environ, MODE="discover", PACKAGES='["aleapp","aleapp-gui"]'):
            release.index()
        self.assertEqual(self.output(), {"packages": ["aleapp", "aleapp-gui"],
                                         "families": ["aleapp"], "releases": {"aleapp": "new"},
                                         "checks": [{"package": "aleapp", "mode": "fresh"},
                                                    {"package": "aleapp-gui", "mode": "fresh"},
                                                    {"package": "aleapp", "mode": "upgrade"}]})
        Path("outputs").unlink()
        (selected / "candidate.json").write_text(json.dumps({"package": "aleapp", "unchanged": True}))
        with patch.dict(os.environ, MODE="discover", PACKAGES='["aleapp","aleapp-gui"]'):
            release.index()
        self.assertEqual(self.output(), {"packages": [], "families": [], "releases": {}, "checks": []})

    def test_test_only_requires_real_unchanged_leapp_version(self):
        sha = self.candidate("aleapp", unchanged=True)
        manifest = json.loads(Path("candidate.json").read_text())
        manifest["previousVersion"] = "1.1"
        Path("candidate.json").write_text(json.dumps(manifest))
        with self.assertRaisesRegex(ValueError, "Unexpected release manifest"):
            release.verify(self.root, "aleapp", sha, allow_test_only=True)

    def test_nuspec_semantic_comparison(self):
        source = b"""<package xmlns="http://schemas.microsoft.com/packaging/2011/08/nuspec.xsd">
            <metadata><id>demo</id><version>1.2</version><description>hello</description>
            <dependencies><dependency id="python3" version="3.10"/></dependencies>
            </metadata><files><file src="tools/**" target="tools"/></files></package>"""
        packed = b"""<package xmlns="http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd">
            <metadata><id>demo</id><version>1.2.0</version><requireLicenseAcceptance>false</requireLicenseAcceptance>
            <dependencies><dependency version="3.10.0" id="python3"/></dependencies>
            <description>hello</description></metadata></package>"""
        digest = self.candidate(source_spec=source, packed_spec=packed)
        release.verify(self.root, "demo", digest)
        for bad in (source.replace(b"3.10", b"3.11"),
                    source.replace(b"hello", b"changed"),
                    source.replace(b"</metadata>", b"<requireLicenseAcceptance>true</requireLicenseAcceptance></metadata>"),
                    source.replace(b'<dependencies><dependency id="python3" version="3.10"/></dependencies>', b'')):
            Path("metadata/demo.nuspec").write_bytes(bad)
            with self.assertRaisesRegex(ValueError, "Nuspec metadata differs"):
                release.verify(self.root, "demo", digest)

    def test_feed_preflight(self):
        ns = "http://schemas.microsoft.com/ado/2007/08/dataservices/metadata"
        absent = f"""<error xmlns="{ns}"><code/><message>Resource not found for the segment 'Packages'.</message></error>""".encode()
        missing_page = b'<div id="error404Message">Error 404: Page Not Found.</div>'
        url = "https://community.chocolatey.org/api/v2/Packages(Id='demo',Version='1.2.0')"
        page = "https://community.chocolatey.org/packages/demo/1.2.0"

        def http(endpoint, code, body):
            return HTTPError(endpoint, code, "failure", {}, io.BytesIO(body))

        with patch("release.urlopen", side_effect=[http(url, 404, absent), http(page, 404, missing_page)]) as lookup:
            release.ensure_unpublished("demo", "1.2")
            self.assertEqual([c.args[0].full_url for c in lookup.call_args_list], [url, page])

        for code, body in [(404, b'<html/>'), (429, absent), (503, absent)]:
            with patch("release.urlopen", side_effect=http(url, code, body)):
                with self.assertRaisesRegex(RuntimeError, "preflight failed"):
                    release.ensure_unpublished("demo", "1.2")
        with patch("release.urlopen") as lookup:
            with self.assertRaisesRegex(RuntimeError, "already has"):
                release.ensure_unpublished("demo", "1.2.0.0")
            self.assertEqual(lookup.call_args.args[0].full_url, url)

        # Rejected versions may not appear in OData but exist as version pages.
        with patch("release.urlopen", side_effect=[http(url, 404, absent), unittest.mock.MagicMock()]):
            with self.assertRaisesRegex(RuntimeError, "already has"):
                release.ensure_unpublished("demo", "1.2")
        for failure in (http(page, 404, b'<html/>'), http(page, 503, missing_page),
                        http(page + "/redirect", 404, missing_page)):
            with patch("release.urlopen", side_effect=[http(url, 404, absent), failure]):
                with self.assertRaisesRegex(RuntimeError, "preflight failed"):
                    release.ensure_unpublished("demo", "1.2")
        with patch("release.urlopen", side_effect=URLError("unavailable")):
            with self.assertRaises(URLError):
                release.ensure_unpublished("demo", "1.2")
        with patch("release.urlopen", side_effect=http(url + "/redirect", 404, absent)):
            with self.assertRaisesRegex(RuntimeError, "preflight failed"):
                release.ensure_unpublished("demo", "1.2")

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

        with patch("subprocess.run", side_effect=fake_download), patch("release.upload") as upload, \
                patch("release.ensure_unpublished") as preflight:
            # Existing feed version must stop before a commit, recovery tag or HTTP PUT.
            preflight.side_effect = RuntimeError("Chocolatey already has demo 1.2")
            with self.assertRaisesRegex(RuntimeError, "already has"):
                release.publish_one("demo", digest, self.root, "")
            self.assertEqual(release.git("rev-parse", "HEAD"), base)
            self.assertFalse(release.git("ls-remote", "origin", "refs/tags/*"))
            upload.assert_not_called()
            preflight.side_effect = None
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
