## Building

Run the scripts from the repository directory on Linux as root. The build
requires `curl`, `wget`, GNU `tar`, `gzip`, `xz`, and ImageMagick's `magick`
or `convert` command (`magick` is preferred when both are available).
It also requires `chroot`, `mount`, `unshare`, a working DNS resolver, and
network access to the image's Amazon Linux package repository. Cross-architecture
builds require QEMU user-mode emulation registered with `binfmt_misc` using
the `F` (fix-binary) flag.
AL2027 builds also require `jq`.

The default distro is AL2023, so existing commands continue to work:

```sh
sudo ./build-all.sh                         # Latest AL2023, both architectures
sudo ./build-all.sh 2023.11.20260413.0       # A specific AL2023 version
sudo ./build.sh x86_64                       # Latest AL2023, x86_64 only
sudo ./build.sh arm64 2023.11.20260413.0    # A specific AL2023 version, arm64
```

Select AL2027 explicitly:

```sh
sudo ./build-all.sh --distro AL2027
sudo ./build-all.sh 2027.0.20261218.3 --distro AL2027
sudo ./build-all.sh AL2027.0.20261218.3-Preview --distro AL2027
sudo ./build.sh x86_64 --distro AL2027
sudo ./build.sh arm64 2027.0.20261218.3 --distro AL2027
```

AL2027 container images currently ship as Docker archives. The build supports
archives containing one image and one filesystem layer; other layouts fail
explicitly. It reads `RELEASE_TYPE` from the image: `development` and
`experiment` produce `AL2027-Preview-<arch>.wsl`; `stable` and `lts` produce
`AL2027-<arch>.wsl`. Missing or unrecognized release types fail rather than
being published as stable. AWS may change image naming, layout, or metadata
when AL2027 reaches general availability.

To clean artifacts for a distro, run `./build.sh clean` for AL2023 or
`./build.sh clean --distro AL2027` for AL2027. Both commands also remove the
local `DistributionInfo.json`.

First-run setup mounts `C:` to read the Windows user's regional format using
Windows PowerShell at its standard `C:\Windows` location. It installs the
matching `glibc-langpack` and writes the Linux locale to `/etc/locale.conf`.
If the culture cannot be mapped, setup offers `C.UTF-8` as a fallback. It
reports an error if PowerShell is unavailable or the language package cannot
be installed.
Automatic mounting of fixed Windows drives is enabled by default. To disable
it, set `enabled=false` in the `[automount]` section of `/etc/wsl.conf`, then
run `wsl.exe --terminate <distribution-name>` from Windows and start the
distribution again. WSL handles mounting without the Linux `autofs` package.
The build preinstalls `util-linux-core`, `shadow-utils`, and `sudo`; only the
matching locale package is downloaded during setup. Restart the distribution
to apply the locale and automount settings.

## Publishing

Build both architectures for the same version, authenticate with `gh auth
login`, and then run:

```sh
./publish.sh 2023.11.20260413.0
./publish.sh 2027.0.20261218.3 --distro AL2027
```

Omitting the version selects the latest image for the selected distro. The
publisher verifies that both artifacts have matching versions and release
status. AL2023 artifacts created before build metadata was introduced remain
supported, but their version cannot be verified automatically.

Each release includes a separate `DistributionInfo.json` for its distro.
Preview releases use a `-Preview` tag and are marked as GitHub prereleases.
Use a release-tagged catalog URL to select a particular distro; a shared
`releases/latest/download/DistributionInfo.json` URL refers only to the latest
non-prerelease. Existing preview releases remain previews after a stable
release is published.

To replace the assets on an existing release with rebuilt images, use:

```sh
./publish.sh 2023.11.20260413.0 --replace-assets
./publish.sh 2027.0.20261218.3 --distro AL2027 --replace-assets
./publish.sh AL2027.0.20261218.3-Preview --distro AL2027 --replace-assets
```

Replacement requires an explicit version and an existing release matching the
images' stable or preview status. You can provide an image version or an exact
release tag; tags without `-Preview` select a stable release and will fail
if the image is a preview. It replaces both image assets and their
`DistributionInfo.json`, without changing the release tag, prerelease status,
or latest-release selection. URLs remain the same, but image checksums change.
Replacement is not atomic: GitHub deletes old assets before uploading their
replacements. An upload failure can leave assets missing or inconsistent;
retry the replacement and verify the release before using it.

## Automated version checks

Run the check as the user authenticated with `gh`. AL2023 is the default;
pass AL2027 to check it instead:

```sh
bash ./check-version.sh AL2023
bash ./check-version.sh AL2027
```

The check compares the latest image version with the corresponding GitHub
release tags, including AL2027 preview tags. If the version is not published,
it runs `git pull --ff-only`, cleans that distro's build artifacts and the
local `DistributionInfo.json`, builds both architectures, and publishes the
release. It requires `flock`, GitHub API access, and non-interactive sudo for
the build commands. A lock prevents overlapping checks in the same checkout.
When `GH_TOKEN` is set, the GitHub API requests use it for authentication;
otherwise those requests are anonymous.

Either a stable or preview tag counts as published for a given AL2027 version.
If AWS changes a version from preview to stable without changing its version
number, build and publish that version manually.

### Daily GitHub Actions updates

The `Daily distro updates` workflow checks AL2023 and AL2027 three times daily
at 06:15, 14:15, and 22:15 UTC, runs the build and version-check tests, and
automatically builds and publishes either distro when Amazon Linux has a new
image version. It runs on GitHub-hosted Linux runners, so no local machine
needs to stay online. You can also start it manually from the repository's
Actions tab.

To allow publishing, add a repository secret named
`AMAZON_LINUX_WSL_TOKEN` in this builder repository's Settings > Secrets and
variables > Actions. Its fine-grained personal access token must have
`Contents: Read and write` access to the `clarson/amazon-linux-wsl`
repository. The workflow's default `GITHUB_TOKEN` cannot publish releases to
that separate repository. If the secret is missing, the workflow reports the
setup requirement and fails before checking or publishing versions.
An HTTP 403 can also indicate a rate limit or a token permission restriction;
check the token's access to the release repository if the error persists.

### Rebuild an existing version with GitHub Actions

From the Actions tab, run `Rebuild an existing distro version` and enter an
existing Amazon Linux image version or exact release tag (for example
`2023.12.20261219.0` or `AL2027.0.20261218.3-Preview`). The workflow infers
the distro from the version, builds both architectures, and replaces the
assets on the matching existing release.
It uses the same token and concurrency group as the daily workflow. The
requested upstream image and its packages must still be available.

## Tests

Run `sudo bash tests/workflows.sh` to exercise the build and publishing flows
with local fixture images and mocked network, GitHub, and ImageMagick commands.
The tests require `jq`.

Run `bash tests/check-version.sh` to test version checks without pulling,
building, publishing, or making network requests.

To test real local images without publishing, build the host architecture for
both distros, then run from PowerShell 7 on Windows:

```powershell
pwsh -NoProfile -File .\tests\wsl-automount.ps1 -Al2023Image C:\path\AL2023-arm64.wsl -Al2027Image C:\path\AL2027-Preview-arm64.wsl
```

Use the appropriate image paths and architecture for the host. The test
imports uniquely named temporary distributions for WSL 1 and WSL 2, runs
first-run setup, restarts each distribution, verifies the Windows drive is
mounted without `autofs`, and unregisters the temporary distributions. It
requires WSL 1 and WSL 2 to be available, network access for first-run package
installation, and enough disk space for the temporary images.
Add `-WslVersion 2` to test only WSL 2 when WSL 1 is unavailable.
On some ARM64 hosts, WSL 1 may not report the CPU features required by Amazon
Linux, preventing either image from starting. The test reports this specific
glibc startup error as an expected failure without failing the run. Other
errors, including cleanup failures, still fail the run. If a full ARM64 WSL 1
test passes, it warns that the CPU-feature issue may be resolved and the WSL 2
recommendation and installer warning should be revisited.

Run `pwsh -NoProfile -File .\tests\wsl-automount.tests.ps1` to test this result
handling with mocked WSL commands, without importing distributions.

## See also

* [Prebuilt WSL files](https://github.com/clarson/amazon-linux-wsl/releases)
* [AL2023 images](https://cdn.amazonlinux.com/al2023/os-images/latest/)
* [AL2027 images](https://cdn-al2027.amazonlinux.com/os-images/latest/)
* [Building WSL distributions](https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro)
* [AWS icons](https://awsicons.dev/) (source of `ec2icon.svg`)
