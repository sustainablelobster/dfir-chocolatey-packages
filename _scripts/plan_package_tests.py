"""Fail closed when a changed package lacks an installed-program smoke test."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

CATALOGS = (
    "_scripts/zimmerman-test-catalog.json",
    "_scripts/leapp-test-catalog.json",
    "_scripts/other-test-catalog.json",
)
SHARED = {
    "_scripts/Build-PackageCandidate.ps1",
    "_scripts/Build-ManualPackage.ps1",
    "_scripts/release.py",
    "_scripts/Test-PackageInstall.ps1",
    "_scripts/Test-LeappCoInstall.ps1",
    "_scripts/plan_package_tests.py",
    "_scripts/test_plan_package_tests.py",
    ".github/workflows/package-install-test.yml",
    *CATALOGS,
}


def git_paths(*args):
    output = subprocess.check_output(["git", *args])
    return [os.fsdecode(p) for p in output.split(b"\0") if p]


def package_dirs(paths):
    return {
        path.split("/")[0]
        for path in paths
        if re.fullmatch(r"[^/]+/[^/]+\.nuspec", path, flags=re.IGNORECASE)
    }


def shared_change(path):
    return path in SHARED or (
        path.startswith("_scripts/Smoke-") and path.endswith(".ps1")
    )


def select_packages(known, changed, base_packages, head_packages,
                    requested=None, dispatch=False):
    if dispatch:
        if requested and requested not in known:
            raise ValueError(f"No runtime smoke-test configuration for {requested}")
        return [requested] if requested else sorted(known)

    changed_packages = {
        path.split("/")[0] for path in changed
    } & (base_packages | head_packages)
    missing = changed_packages - known
    removed = changed_packages - head_packages
    errors = []
    if missing:
        errors.append("Changed package(s) missing runtime smoke-test configuration: "
                      + ", ".join(sorted(missing)))
    if removed:
        errors.append("Changed package(s) absent from candidate tree; "
                      "review the removal explicitly: " + ", ".join(sorted(removed)))
    if errors:
        raise ValueError("; ".join(errors))
    if any(shared_change(path) for path in changed) or not changed_packages:
        return sorted(known)
    return sorted(changed_packages)


def main():
    known = set()
    for catalog in CATALOGS:
        entries = json.loads(Path(catalog).read_text(encoding="utf-8-sig"))
        for name in entries:
            if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*", name) or name in known:
                raise ValueError(f"Invalid or duplicate package catalog entry: {name}")
            known.add(name)
    if not known:
        raise ValueError("Runtime smoke-test catalogs are empty")

    event = os.environ["EVENT"]
    packages = package_dirs(git_paths("ls-files", "-z"))
    if packages != known:
        raise ValueError(f"Package/catalog mismatch: {sorted(packages ^ known)}")
    requested = os.environ.get("REQUESTED_PACKAGE", "")
    revision = os.environ.get("REVISION", "")
    mode = "validate"
    if event == "workflow_dispatch":
        selected = select_packages(known, [], set(), set(), requested=requested, dispatch=True)
        if revision and not re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,3}", revision):
            raise ValueError("Invalid revision")
        if os.environ.get("RELEASE") == "true" or revision:
            if not requested:
                raise ValueError("Manual release or revision requires one package")
            mode = "manual"
    elif event == "push":
        selected = ["bulk-extractor", "fastfinder", "hindsight", "loki-scanner"]
    elif event == "schedule":
        if os.environ.get("CRON") == "37 3 * * 0":
            selected = sorted(known)
        else:
            mode = "discover"
            selected = sorted(p for p in known if Path(p, "update.ps1").is_file())
    elif event == "pull_request":
        base = os.environ["BASE_SHA"]
        head = os.environ["HEAD_SHA"]
        changed = git_paths("diff", "--name-only", "--no-renames", "-z",
                            f"{base}...{head}")
        base_packages = package_dirs(git_paths("ls-tree", "-r", "--name-only", "-z", base))
        head_packages = package_dirs(git_paths("ls-tree", "-r", "--name-only", "-z", head))
        selected = select_packages(known, changed, base_packages, head_packages)
    else:
        raise ValueError(f"Unsupported event: {event}")

    for family in ("aleapp", "ileapp"):
        pair = {family, family + "-gui"}
        if pair.intersection(selected):
            selected = sorted(set(selected) | pair)
    print("Selected runtime tests:", ", ".join(selected))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"packages={json.dumps(selected, separators=(',', ':'))}\n")
        output.write(f"mode={mode}\n")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, subprocess.CalledProcessError) as error:
        print(f"::error::{error}", file=sys.stderr)
        sys.exit(1)
