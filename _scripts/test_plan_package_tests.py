import unittest
from plan_package_tests import package_dirs, select_packages


class TestPlanner(unittest.TestCase):
    known = {"dcode", "aleapp", "aleapp-gui"}
    packages = known | {"hindsight"}

    def plan(self, *paths, head=None):
        return select_packages(self.known, paths, self.packages,
                               self.packages if head is None else head)

    def test_known_only(self):
        self.assertEqual(self.plan("dcode/tools/chocolateyInstall.ps1"), ["dcode"])

    def test_unknown_only(self):
        with self.assertRaisesRegex(ValueError, "missing.*hindsight"):
            self.plan("hindsight/update.ps1")

    def test_mixed(self):
        with self.assertRaisesRegex(ValueError, "missing.*hindsight"):
            self.plan("dcode/dcode.nuspec", "hindsight/tools/chocolateyInstall.ps1")

    def test_shared(self):
        for path in ("_scripts/Test-PackageInstall.ps1", "_scripts/Smoke-Other.ps1",
                     "_scripts/other-test-catalog.json",
                     ".github/workflows/package-install-test.yml"):
            with self.subTest(path=path):
                self.assertEqual(self.plan(path, "dcode/update.ps1"), sorted(self.known))

    def test_shared_and_unknown(self):
        with self.assertRaisesRegex(ValueError, "missing.*hindsight"):
            self.plan("_scripts/Test-PackageInstall.ps1", "hindsight/update.ps1")

    def test_new_package(self):
        with self.assertRaisesRegex(ValueError, "missing.*newtool"):
            self.plan("newtool/newtool.nuspec", head=self.packages | {"newtool"})

    def test_removed_package(self):
        with self.assertRaisesRegex(ValueError, "absent.*dcode"):
            self.plan("dcode/dcode.nuspec", head=self.packages - {"dcode"})

    def test_catalog_path_detection(self):
        self.assertEqual(package_dirs(["dcode/dcode.nuspec", "hindsight/hindsight.nuspec",
                                       "docs/example/fixture.nuspec", "README.md"]),
                         {"dcode", "hindsight"})

    def test_dispatch(self):
        self.assertEqual(select_packages(self.known, [], set(), set(),
                                         requested="dcode", dispatch=True), ["dcode"])
        self.assertEqual(select_packages(self.known, [], set(), set(),
                                         dispatch=True), sorted(self.known))
        with self.assertRaisesRegex(ValueError, "hindsight"):
            select_packages(self.known, [], set(), set(),
                            requested="hindsight", dispatch=True)


if __name__ == "__main__":
    unittest.main()
