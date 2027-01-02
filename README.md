# DFIR Chocolatey packages

[Windows validation and updates](https://github.com/sustainablelobster/dfir-chocolatey-packages/actions/workflows/package-install-test.yml) · [Chocolatey packages](https://community.chocolatey.org/profiles/sustainablelobster)

These packages install digital forensics and incident response tools on Windows. Each package has a directory named after its Chocolatey ID. Keep its nuspec, icon, documentation and tools together. An `update.ps1` script marks a package as automatic.

## GitHub Actions

The **Chocolatey packages** workflow uses Windows PowerShell, Chocolatey and AU 2022.10.24. GitHub Actions handles both validation and releases.

| Trigger | Work performed |
| --- | --- |
| Pull request | Build changed packages and test fresh installation, runtime and removal. Shared build/test changes validate all packages. |
| Every six hours at 00:17, 06:17, 12:17 and 18:17 UTC | Discover upstream updates, test candidates and submit eligible updates when publishing is enabled. |
| Sunday at 03:37 UTC | Rebuild and test fresh installation, runtime and removal for all packages without publishing. |
| Run workflow | Validate all packages or choose one ID. Optionally specify an exact higher revision and request publication. |

Use **Run workflow** on `master` with `release` unchecked to preview a change. Set `package` to an ID such as `dcode`, and use `revision` for a package-only correction. AU must produce the requested version or the build fails. For packages without an updater, the workflow packs the committed nuspec, optionally overriding its version. Update the payload URL, filename and SHA256 together when changing an embedded manual installer. The workflow downloads and verifies these payloads before packing. TimeApp and XWFIM discover official .NET 10 ZIPs and check the embedded executable version and redistribution terms before packing. Eric Zimmerman Tools updates its minimum dependencies only to stable versions available on the public Chocolatey feed.

Publication requires an enabled production environment and a scheduled update or an explicit release request for one package on `master`. Commit messages have no publishing effect in Actions. Check the **publish** job before assuming that a successful validation submitted anything.

## Release settings

Store the Chocolatey publishing key as `CHOCO_API_KEY` in the [chocolatey environment](https://github.com/sustainablelobster/dfir-chocolatey-packages/settings/environments). Restrict deployments to `master`. The publish job uses the built-in GitHub token to update master and tags. No personal GitHub token is required. Pushes that change the workflow check credential availability without uploading.

To pause releases, set the repository variable `CHOCO_PUBLISH` to `false` and check active runs. Remove the variable to resume. Without the key a submission fails before any remote change. Do not retry a pending submission without reconciling it first.

## Validation and recovery

Each candidate is built once. Every candidate gets a clean install, installed-archive digest check, actual program runtime check and uninstall check. Routine PR and weekly validation are not releases, so they do not invent an upgrade from an old version. For scheduled-discovery or explicitly requested release candidates, an independent upgrade job installs the newest older public Chocolatey version, upgrades to the exact candidate, runs the program and verifies cleanup. An absent or broken older version fails that release check. ALEAPP and iLEAPP additionally require their CLI and GUI packages to coexist and uninstall independently. An unchanged companion gets fresh and coexistence tests, not a pointless upgrade, and cannot be published. If both companions are release candidates, both need successful upgrade tests. A failed or missing required check blocks that package or pair; unrelated successful release candidates remain eligible.

Inspect the **candidates** and **gate** summaries even if the overall run failed. Download `candidate-<id>` for the archive, SHA256, source commit and package metadata. Reports and artifacts are retained for 14 days. The publish job serializes submissions, verifies the archive and its complete packed nuspec metadata against the Git write-back files, and checks both Chocolatey’s exact-version feed and public version page before creating a recovery tag. A known version (including rejected or pending versions) or an inconclusive lookup blocks submission. It writes a recovery tag before uploading. A successful submission updates `master`, creates `<id>-<version>` and removes the recovery tag in one atomic Git push. Submission does not imply moderation approval.

If a `pending/<id>-<version>` tag remains, stop retries for that package. Compare the recorded run and hash with the Chocolatey submission, including moderation history. For a confirmed submission, integrate the tagged metadata into master, create the final version tag on the integrated commit and remove the pending tag. For confirmed non-delivery, remove only that pending tag and start a new run. Leave ambiguous cases blocked until resolved.

## Local development

Use a disposable Windows checkout with Chocolatey installed. Run in elevated Windows PowerShell from the repository root.

```powershell
Install-Module AU -RequiredVersion 2022.10.24 -Scope CurrentUser
$out = Join-Path $env:TEMP 'aleapp-candidate'
.\_scripts\Build-PackageCandidate.ps1 -Package aleapp -OutputDirectory $out
.\_scripts\Test-PackageInstall.ps1 -Package aleapp -Mode fresh -SmokeTest .\_scripts\Smoke-Leapp.ps1 -CandidateDirectory $out
```

Repeat with `-Mode upgrade` on a clean machine. The build writes package files, so review `git diff`. Add a runtime check and catalog entry for each new package. Run `python -m unittest discover -s _scripts` with Python 3.11+ for planner, release integrity and recovery tests. These tests use temporary Git repositories and simulated submissions.
