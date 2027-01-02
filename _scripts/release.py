"""Index AU results, check each Windows job, and publish tested bytes only."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

ENV = os.environ
FAMILIES = ("aleapp", "ileapp")


def emit(key, value):
    with open(ENV["GITHUB_OUTPUT"], "a", encoding="utf8") as out:
        print(key + "=" + json.dumps(value, separators=(",", ":")), file=out)


def report(message):
    print(message, flush=True)
    with open(ENV["GITHUB_STEP_SUMMARY"], "a", encoding="utf8") as out:
        print(message, file=out)


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def index():
    selected = set()
    releases = {}
    report("Package | Result | SHA256\n---|---|---")
    for name in json.loads(ENV["PACKAGES"]):
        path = Path("reports", "report-" + name, "candidate.json")
        if not path.exists():
            report(f"{name} | build failed or report missing | -")
            continue
        data = read(path)
        if data["package"] != name:
            raise ValueError("Unexpected report")
        if data.get("unchanged"):
            report(f"{name} | unchanged | -")
            continue
        selected.add(name)
        report(f"{name} | {data['version']} | `{data['sha256']}`")
        if ENV["MODE"] == "discover" or (ENV["MODE"] == "manual" and name == ENV["REQUESTED"]):
            releases[name] = data["sha256"]
    families = []
    for family in FAMILIES:
        pair = {family, family + "-gui"}
        if selected & pair:
            families.append(family)
            selected |= pair
    emit("packages", sorted(selected))
    emit("families", families)
    emit("releases", releases)


def required(name):
    family = name.removesuffix("-gui")
    names = [name]
    checks = []
    if family in FAMILIES:
        names = [family, family + "-gui"]
        checks.append(f"{family} CLI/GUI coexistence")
    for package in names:
        checks.extend([f"Build {package}", f"{package} (fresh)", f"{package} (upgrade)"])
    return checks


def gate():
    # Read conclusions from GitHub, never pass/fail flags supplied by installed tools.
    pages = subprocess.check_output([
        "gh", "api", "--paginate", "--slurp",
        f"repos/{ENV['GITHUB_REPOSITORY']}/actions/runs/{ENV['GITHUB_RUN_ID']}/jobs?filter=latest&per_page=100"
    ])
    passed = {job["name"] for page in json.loads(pages) for job in page["jobs"]
              if job["conclusion"] == "success"}
    releases = json.loads(ENV["RELEASES"])
    ready = {}
    for name in json.loads(ENV["PACKAGES"]):
        missing = set(required(name)) - passed
        if missing:
            report(f"- {name} held back. Missing successful jobs: {', '.join(sorted(missing))}")
        else:
            report(f"- {name} passed validation")
            if name in releases:
                ready[name] = releases[name]
    emit("ready", ready)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def identity(xml):
    metadata = ET.fromstring(xml).find("{*}metadata")
    return metadata.findtext("{*}id"), metadata.findtext("{*}version")


def verify(directory, name, expected):
    manifest = read(directory / "candidate.json")
    version = manifest["version"]
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*", name) or not re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,3}", version):
        raise ValueError("Invalid package or version")
    archive, = directory.glob("*.nupkg")
    if (manifest["package"] != name or manifest["sourceCommit"] != ENV["GITHUB_SHA"]
            or manifest["archive"] != archive.name or manifest.get("unchanged")
            or manifest["sha256"] != expected or archive.is_symlink()):
        raise ValueError("Unexpected release manifest")
    with archive.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest().upper() != expected:
            raise ValueError("Candidate SHA256 mismatch")
    with zipfile.ZipFile(archive) as package:
        spec, = [p for p in package.namelist() if p.lower().endswith(".nuspec")]
        if identity(package.read(spec)) != (name, version):
            raise ValueError("Archive identity mismatch")
        for file in ("chocolateyinstall.ps1", "VERIFICATION.txt"):
            source = directory / "metadata" / file
            if source.exists() and package.read("tools/" + file) != source.read_bytes():
                raise ValueError(f"Source mismatch for {file}")
    if identity((directory / "metadata" / (name + ".nuspec")).read_bytes()) != (name, version):
        raise ValueError("Metadata identity mismatch")
    return archive, version


def check_build():
    directory = Path(ENV["RUNNER_TEMP"], "candidate")
    verify(directory, ENV["PACKAGE"], read(directory / "candidate.json")["sha256"])


def upload(archive, key):
    # NuGet v2 multipart PUT. Do not put the API key in argv or follow redirects.
    status = subprocess.check_output([
        "curl", "--silent", "--show-error", "--max-time", "600", "--output", os.devnull,
        "--write-out", "%{http_code}", "--request", "PUT", "--header", "@-",
        "--form", f"package=@{archive};type=application/octet-stream",
        "https://push.chocolatey.org/api/v2/package"
    ], input=f"X-NuGet-ApiKey: {key}\n", text=True)
    if status not in {"200", "201", "202", "204"}:
        raise RuntimeError(f"Chocolatey returned HTTP {status}")


def publish_one(name, expected, directory, key):
    subprocess.run(["gh", "run", "download", ENV["GITHUB_RUN_ID"], "-n",
                    "candidate-" + name, "-D", str(directory)], check=True)
    archive, version = verify(directory, name, expected)
    tag = f"{name}-{version}"
    pending = f"pending/{tag}"
    if git("ls-remote", "--tags", "origin", "refs/tags/" + tag, "refs/tags/pending/" + name + "-*"):
        raise RuntimeError("Existing release or unresolved submission. Check tags before retrying")
    if git("ls-remote", "origin", "refs/heads/master").split()[0] != git("rev-parse", "HEAD"):
        raise RuntimeError("master advanced. Start a fresh run")
    # Only copy known package metadata. Never execute artifact code with credentials.
    for rel in (name + ".nuspec", "tools/VERIFICATION.txt", "tools/chocolateyinstall.ps1"):
        target = Path(name, rel)
        if target.is_file():
            content = (directory / "metadata" / target.name).read_bytes()
            # Restore repository line endings after a Windows build.
            if b"\r\n" not in target.read_bytes():
                content = content.replace(b"\r\n", b"\n")
            target.write_bytes(content)
            git("add", "--", str(target))
    git("commit", "--allow-empty", "-m", f"Release {tag} [skip ci]",
        "-m", f"Actions run {ENV['GITHUB_RUN_ID']} SHA256 {expected}")
    # Persist recovery metadata before attempting the irreversible upload.
    git("push", "origin", f"HEAD:refs/tags/{pending}")
    report(f"- Submitting {tag} ({expected}). Recovery tag: `{pending}`")
    upload(archive, key)
    report(f"- {tag} accepted by Chocolatey")
    git("push", "--atomic", "origin", "HEAD:refs/heads/master", f"HEAD:refs/tags/{tag}",
        f":refs/tags/{pending}")
    report(f"- {tag} synchronized")


def publish():
    key = ENV.pop("CHOCO_API_KEY", "")
    if not key or ENV["GITHUB_REF"] != "refs/heads/master" or git("rev-parse", "HEAD") != ENV["GITHUB_SHA"]:
        raise RuntimeError("Missing credentials or invalid release checkout")
    git("config", "user.name", "github-actions[bot]")
    git("config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com")
    failed = []
    for name, digest in json.loads(ENV["READY"]).items():
        base = git("rev-parse", "HEAD")
        try:
            with tempfile.TemporaryDirectory() as tmp:
                publish_one(name, digest, Path(tmp), key)
        except Exception as error:
            failed.append(name)
            report(f"- {name} failed. Check pending tags and moderation before retrying. {error}")
            # Reset only the disposable runner checkout. Pending tags retain the release commit.
            git("reset", "--hard", base)
    if failed:
        raise RuntimeError(f"Submission failures: {failed}")


if __name__ == "__main__":
    {"verify": check_build, "index": index, "gate": gate, "publish": publish}[sys.argv[1]]()
