"""Index AU results, check each Windows job, and publish tested bytes only."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.error import HTTPError
from urllib.request import Request, urlopen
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
    planned = json.loads(ENV["PACKAGES"])
    build_result = ENV["BUILD_RESULT"]
    if build_result not in ("success", "failure", "skipped"):
        raise ValueError("Unexpected build result")
    reports = Path("reports")
    # download-artifact extracts a single matching artifact directly into
    # its destination, but multiple artifacts into named subdirectories.
    # Treat both layouts identically and reject mixed/ambiguous reports.
    flat = reports / "candidate.json"
    nested = list(reports.glob("report-*/candidate.json"))
    if flat.exists() and nested:
        raise ValueError("Ambiguous report layout")
    found = {}
    for path in ([flat] if flat.exists() else nested):
        data = read(path)
        name = data["package"]
        if (name not in planned or name in found
                or (path != flat and path.parent.name != "report-" + name)):
            raise ValueError("Unexpected or duplicate report")
        found[name] = data
    report("Package | Result | SHA256\n---|---|---")
    missing = set(planned) - found.keys()
    for name in planned:
        if name not in found:
            report(f"{name} | build failed or report missing | -")
            continue
        data = found[name]
        if data.get("unchanged"):
            if ENV["MODE"] != "discover":
                raise ValueError(f"Validation build for {name} did not produce a candidate")
            report(f"{name} | unchanged | -")
            continue
        selected.add(name)
        report(f"{name} | {data['version']} | `{data['sha256']}`")
        if ENV["MODE"] == "discover" or (ENV["MODE"] == "manual" and name == ENV["REQUESTED"]):
            releases[name] = data["sha256"]
    if missing and build_result != "failure":
        raise ValueError("Missing candidate reports after successful build: " + ", ".join(sorted(missing)))
    families = []
    for family in FAMILIES:
        pair = {family, family + "-gui"}
        if selected & pair:
            families.append(family)
            selected |= pair
    # Routine validation needs a fresh install, actual program execution
    # and uninstall. Only a release candidate gets a real upgrade test.
    checks = [{"package": name, "mode": "fresh"} for name in sorted(selected)]
    checks += [{"package": name, "mode": "upgrade"} for name in sorted(releases)]
    emit("packages", sorted(selected))
    emit("families", families)
    emit("releases", releases)
    emit("checks", checks)


def required(name, releases):
    family = name.removesuffix("-gui")
    names = [name]
    checks = []
    if family in FAMILIES:
        names = [family, family + "-gui"]
        checks.append(f"{family} CLI/GUI coexistence")
    for package in names:
        checks.extend([f"Build {package}", f"{package} (fresh)"])
        if package in releases:
            checks.append(f"{package} (upgrade)")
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
        missing = set(required(name, releases)) - passed
        if missing:
            report(f"- {name} held back. Missing successful jobs: {', '.join(sorted(missing))}")
        else:
            if name in releases:
                report(f"- {name} passed fresh and upgrade validation")
            else:
                report(f"- {name} passed fresh validation; no release upgrade requested")
            if name in releases:
                ready[name] = releases[name]
    emit("ready", ready)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def normalize_version(value):
    # NuGet normalizes two-component versions, leading zeroes and a zero
    # fourth component. The feed's exact-version key uses that spelling.
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,3}", value):
        raise ValueError("Invalid numeric package version")
    parts = [str(int(part)) for part in value.split(".")]
    parts += ["0"] * (3 - len(parts))
    if len(parts) == 4 and parts[-1] == "0":
        parts.pop()
    return ".".join(parts)


def metadata_element(xml):
    metadata, = ET.fromstring(xml).findall("{*}metadata")
    return metadata


def identity(xml):
    metadata = metadata_element(xml)
    return metadata.findtext("{*}id"), normalize_version(metadata.findtext("{*}version"))


def metadata_signature(xml):
    """Compare packed metadata, ignoring only NuGet's known normalizations."""
    metadata = metadata_element(xml)

    def node(element):
        name = element.tag.rsplit("}", 1)[-1]
        attrs = dict(element.attrib)
        text = (element.text or "").strip()
        if name == "version":
            text = normalize_version(text)
        elif name == "requireLicenseAcceptance":
            text = text.lower()
        elif name == "dependency" and re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,3}", attrs.get("version", "")):
            attrs["version"] = normalize_version(attrs["version"])
        return name, tuple(sorted(attrs.items())), text, (element.tail or "").strip(), tuple(sorted(node(child) for child in element))

    # NuGet inserts its default requireLicenseAcceptance=false if omitted.
    if metadata.find("{*}requireLicenseAcceptance") is None:
        ET.SubElement(metadata, "requireLicenseAcceptance").text = "false"
    return node(metadata)


def verify(directory, name, expected, *, allow_test_only=False):
    manifest = read(directory / "candidate.json")
    version = manifest["version"]
    normalized = normalize_version(version)
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*", name):
        raise ValueError("Invalid package")
    # An unchanged LEAPP companion is a real test artifact, never a release.
    # The builder records the prior version when it forces a companion build.
    test_only = (allow_test_only and name.removesuffix("-gui") in FAMILIES
                 and manifest.get("previousVersion") == version)
    archive, = directory.glob("*.nupkg")
    if (manifest["package"] != name or manifest["sourceCommit"] != ENV["GITHUB_SHA"]
            or manifest["archive"] != archive.name or (manifest.get("unchanged") and not test_only)
            or manifest["sha256"] != expected or archive.is_symlink()):
        raise ValueError("Unexpected release manifest")
    with archive.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest().upper() != expected:
            raise ValueError("Candidate SHA256 mismatch")
    with zipfile.ZipFile(archive) as package:
        spec, = [p for p in package.namelist() if p.lower().endswith(".nuspec")]
        packed_spec = package.read(spec)
        if identity(packed_spec) != (name, normalized):
            raise ValueError("Archive identity mismatch")
        for file in ("chocolateyinstall.ps1", "VERIFICATION.txt"):
            source = directory / "metadata" / file
            packaged = "tools/" + file
            if source.exists() != (packaged in package.namelist()):
                raise ValueError(f"Missing source or archive entry for {file}")
            if source.exists() and package.read(packaged) != source.read_bytes():
                raise ValueError(f"Source mismatch for {file}")
    source_spec = (directory / "metadata" / (name + ".nuspec")).read_bytes()
    if identity(source_spec) != (name, normalized):
        raise ValueError("Metadata identity mismatch")
    if metadata_signature(source_spec) != metadata_signature(packed_spec):
        raise ValueError("Nuspec metadata differs from the tested archive")
    return archive, version


def check_build():
    directory = Path(ENV["RUNNER_TEMP"], "candidate")
    verify(directory, ENV["PACKAGE"], read(directory / "candidate.json")["sha256"],
           allow_test_only=True)


def ensure_unpublished(name, version):
    """Check both public version views before creating a recovery tag."""
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*", name):
        raise ValueError("Invalid package")
    version = normalize_version(version)
    url = ("https://community.chocolatey.org/api/v2/Packages"
           f"(Id='{name}',Version='{version}')")
    page = f"https://community.chocolatey.org/packages/{name}/{version}"
    headers = {"User-Agent": "Chocolatey Command Line/2.5.1"}

    def missing_feed(body):
        try:
            root = ET.fromstring(body)
        except ET.ParseError:
            return False
        ns = "{http://schemas.microsoft.com/ado/2007/08/dataservices/metadata}"
        return (root.tag == ns + "error"
                and root.findtext(ns + "message") == "Resource not found for the segment 'Packages'.")

    def missing_page(body):
        # The Community Repository uses this error page for a genuinely
        # absent version. A generic CDN/proxy 404 is not sufficient.
        return b'id="error404Message"' in body and b"Error 404: Page Not Found." in body

    for endpoint, accept, is_missing in ((url, "application/atom+xml", missing_feed),
                                          (page, "text/html", missing_page)):
        request = Request(endpoint, headers={**headers, "Accept": accept})
        try:
            with urlopen(request, timeout=30):
                # A successful lookup means the version exists, even if
                # rejected, unlisted or pending rather than approved.
                raise RuntimeError(f"Chocolatey already has {name} {version}; do not resubmit")
        except HTTPError as error:
            # Only the repository's explicit not-found response counts.
            if (error.code == 404 and error.geturl() == endpoint
                    and is_missing(error.read(1024 * 1024))):
                continue
            raise RuntimeError(f"Chocolatey version preflight failed (HTTP {error.code})") from error
    # Rejected versions can be absent from OData but still have a public
    # version page. Require absence from both; otherwise fail closed.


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
    ensure_unpublished(name, version)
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
