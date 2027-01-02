[![](https://ci.appveyor.com/api/projects/status/github/sustainablelobster/dfir-chocolatey-packages?svg=true)](https://ci.appveyor.com/project/sustainablelobster/dfir-chocolatey-packages)
[Update status](https://gist.github.com/sustainablelobster/9bec9a41eecea4b89447ad26780384ec)
[![](http://transparent-favicon.info/favicon.ico)](#)
[chocolatey/sustainablelobster](https://chocolatey.org/profiles/sustainablelobster)

This repository contains [chocolatey automatic packages](https://chocolatey.org/docs/automatic-packages).  
The repository is setup so that you can manage your packages entirely from the GitHub web interface (using AppVeyor to update and push packages) and/or using the local repository copy.

## Prerequisites

To run locally you will need:

- Powershell 5+.
- [Chocolatey Automatic Package Updater Module](https://github.com/majkinetor/au): `Install-Module au` or `cinst au`.

In order to setup AppVeyor update runner please take a look at the AU wiki [AppVeyor section](https://github.com/majkinetor/au/wiki/AppVeyor).

## Create a package

To create a new package see [Creating the package updater script](https://github.com/majkinetor/au#creating-the-package-updater-script).

## Testing the package

In a package directory, `Test-Package` can test packages locally or use the [chocolatey-test-environment](https://github.com/majkinetor/chocolatey-test-environment) via its `Vagrant` parameter. A successful build or install alone does not prove the installed program works.

The [Windows package installation workflow](.github/workflows/package-install-test.yml) builds a candidate archive once, verifies its hash, installs it on fresh Windows runners, exercises the actual installed program (including GUI launch where appropriate), and checks upgrade and uninstall behavior. It runs on relevant pull requests or by manual dispatch for a configured package. Changes to a package without a runtime smoke-test configuration fail planning rather than silently skipping that package; add the appropriate smoke test and catalog entry before changing an uncovered package. Do not publish from this test workflow. The AU update report above is separate from these runtime test results.


## Automatic package update

### Single package

Run from within the directory of the package to update that package:
   
    cd <package_dir>
    ./update.ps1
 
If this script is missing, the package is not automatic.  
Set `$au_Force = $true` prior to script call to update the package even if no new version is found.

### Multiple packages
 
To update all packages run `./update_all.ps1`. It accepts few options:

```powershell
./update_all.ps1 -Name a*                         # Update all packages which name start with letter 'a'
./update_all.ps1 -ForcedPackages 'cpu-z copyq'    # Update all packages and force cpu-z and copyq
./update_all.ps1 -ForcedPackages 'copyq:1.2.3'    # Update all packages but force copyq with explicit version
./update_all.ps1 -ForcedPackages 'libreoffice-streams\fresh:6.1.0]'    # Update all packages but force libreoffice-streams package to update stream `fresh` with explicit version `6.1.0`.
./update_all.ps1 -Root 'c:\packages'              # Update all packages in the c:\packages folder
```

The following global variables influence the execution of `update_all.ps1` script if set prior to the call:

```powershell
$au_NoPlugins = $true        #Do not execute plugins
$env:au_Push  = 'false'      #Disable Chocolatey pushing in update_all.ps1
```

You can also call AU method `Update-AUPackages` (alias `updateall`) on its own in the repository root. This will just run the updater for the each package without any other option from `update_all.ps1` script. For example to force update of all packages with a single command execute:

    updateall -Options ([ordered]@{ Force = $true })

## Testing all packages

`test_all.ps1` force-runs AU update/packaging checks with Chocolatey pushing disabled. It does not install and exercise each program:


```powershell
./test_all.ps1                            # Test force update on all packages
./test_all.ps1 'cdrtfe','freecad', 'p*'   # Test force update on only given packages
./test_all.ps1 'random 3'                 # Split packages in 3 groups and randomly select and test 1 of those each time
```


**Note**: This can modify package files. Use a disposable checkout or worktree so unrelated local changes are not lost. For real installation, runtime, upgrade, and uninstall coverage, use the Windows workflow above.

## Pushing To Community Repository Via Commit Message

The production AppVeyor build can update and publish packages. For ordinary commit-triggered builds (not scheduled or forced builds), it recognizes special commit-message directives. These are release actions, not tests. Verify the candidate and its upstream payload before publishing.

If the commit message includes `[AU <forced_packages>]`, the `forced_packages` string will be sent to the updater.

Examples:
- `[AU pkg1 pkg2]`  
Force the update for `pkg1` and `pkg2`; other automatic packages are still checked.
- `[AU pkg1:ver1 pkg2 non_existent]`  
Force `pkg1` and use explicit version `ver1`, force `pkg2` and ignore `non_existent`.

To see how versions behave when package update is forced see the [force documentation](https://github.com/majkinetor/au/blob/master/README.md#force-update).

The `[PUSH pkg1 ... pkgN]` directive is also a production action: AppVeyor locates each selected package's nuspec, runs its `update.ps1` if present, then packs and attempts to publish. The manual package path therefore does not guarantee that an automatic package is replayed unchanged. It does not reuse the exact archive from Windows CI, and unattended AU/AppVeyor publication is not gated by the PR runtime workflow. Do not use a push directive to test a package, bypass moderation, or assume tested bytes are identical to the subsequently rebuilt release.

## Start using AU with your own packages

To use this system with your own packages do the following steps:

* Fork this project. If needed, rename it to `au-packages`.
* Delete all existing packages.
* Edit the `README.md` header with your repository info.
* Set your environment variables. See [AU wiki](https://github.com/majkinetor/au/wiki#environment-variables) for details.

Add your own packages now, with this in mind:
* You can keep both manual and automatic packages together. To get only AU packages any time use `Get-AUPackages` function (alias `lsau` or `gau`)
* Keep all package additional files in the package directory (icons, screenshots etc.). This keeps everything related to one package in its own directory so it is easy to move it around or remove it.
 
