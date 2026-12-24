## Building

Run the scripts from the repository directory on Linux as root. The build
requires `curl`, `wget`, GNU `tar`, `gzip`, `xz`, and ImageMagick's `magick`
command. AL2027 builds also require `jq`.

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

Either a stable or preview tag counts as published for a given AL2027 version.
If AWS changes a version from preview to stable without changing its version
number, build and publish that version manually.

## Tests

Run `sudo bash tests/workflows.sh` to exercise the build and publishing flows
with local fixture images and mocked network, GitHub, and ImageMagick commands.
The tests require `jq`.

Run `bash tests/check-version.sh` to test version checks without pulling,
building, publishing, or making network requests.

## See also

* [Prebuilt WSL files](https://github.com/clarson/amazon-linux-wsl/releases)
* [AL2023 images](https://cdn.amazonlinux.com/al2023/os-images/latest/)
* [AL2027 images](https://cdn-al2027.amazonlinux.com/os-images/latest/)
* [Building WSL distributions](https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro)
* [AWS icons](https://awsicons.dev/) (source of `ec2icon.svg`)
