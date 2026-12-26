#!/bin/bash

set -euo pipefail

if [ "$EUID" -ne 0 ]; then
  echo "Run this test as root so tar can preserve image ownership." >&2
  exit 1
fi

REPO=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d -t amazon-linux-wsl-test.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT
export FIXTURES="$TEST_DIR/fixtures" GH_LOG="$TEST_DIR/gh.log"
mkdir -p "$FIXTURES" "$TEST_DIR/bin" "$TEST_DIR/work"
cp "$REPO"/{build-common.sh,build.sh,build-all.sh,distribution_info.sh,publish.sh,terminal-profile.json,wsl.conf,wsl-distribution.conf,ec2icon.svg,oobe.sh} "$TEST_DIR/work/"
export PATH="$TEST_DIR/bin:$PATH"

cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/bin/bash
url=${!#}
case "$url" in
  */al2023/os-images/latest/) printf '%s' "${url%latest/}2023.12.20261219.0/" ;;
  */latest/) printf '%s' "${url%latest/}2027.0.20261218.3/" ;;
  */SHA256SUMS)
    path=${url#*/os-images/}
    version=${path%%/*}
    case "$url" in */container-arm64/*) arch=arm64 ;; *) arch=x86_64 ;; esac
    cd "$FIXTURES" || exit 1
    files=(al2027*-container-"$version"-"$arch".docker.tar.xz)
    [ -f "${files[0]}" ] || exit 1
    sha256sum "${files[@]}"
    ;;
  *) echo "Unexpected curl URL: $url" >&2; exit 1 ;;
esac
EOF
cat > "$TEST_DIR/bin/wget" <<'EOF'
#!/bin/bash
while [ "$#" -gt 0 ]; do
  case "$1" in
    -O) output=$2; shift 2 ;;
    -q) shift ;;
    *) url=$1; shift ;;
  esac
done
cp "$FIXTURES/${url##*/}" "$output"
EOF
cat > "$TEST_DIR/bin/magick" <<'EOF'
#!/bin/bash
printf 'test icon' > "${!#}"
EOF
cat > "$TEST_DIR/bin/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >> "$GH_LOG"
case "$1 $2" in
  'release view')
    [ "${TEST_GH_FAIL:-}" != view ] || exit 1
    ;;
  'release upload')
    if [ "$4" = ./DistributionInfo.json ]; then
      [ "${TEST_GH_FAIL:-}" != catalog ] || exit 1
    else
      [ "${TEST_GH_FAIL:-}" != images ] || exit 1
    fi
    ;;
  'release create')
    [ "${TEST_GH_FAIL:-}" != create ] || exit 1
    ;;
esac
EOF
cat > "$TEST_DIR/bin/unshare" <<'EOF'
#!/bin/bash
[ "$1" = --mount ] && [ "$2" = --propagation ] && [ "$3" = private ] || exit 1
shift 3
exec "$@"
EOF
cat > "$TEST_DIR/bin/mount" <<'EOF'
#!/bin/bash
case "$*" in
  '-t proc proc '*|'--rbind /dev '*) exit 0 ;;
  *) echo "Unexpected mount: $*" >&2; exit 1 ;;
esac
EOF
cat > "$TEST_DIR/bin/chroot" <<'EOF'
#!/bin/bash
root=$1
shift
case "$*" in
  /usr/bin/true) [ "${TEST_CHROOT_FAIL:-0}" != 1 ] ;;
  '/usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 /usr/bin/dnf install -y util-linux-core shadow-utils sudo')
    [ "${TEST_PACKAGE_FAIL:-0}" != 1 ] || exit 1
    mkdir -p "$root/usr/bin" "$root/usr/sbin"
    for path in usr/bin/mount usr/bin/sudo usr/sbin/adduser usr/sbin/usermod; do
      printf '#!/bin/bash\nexit 0\n' > "$root/$path"
      chmod +x "$root/$path"
    done
    ;;
  '/usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 /usr/bin/dnf clean all') ;;
  *) echo "Unexpected chroot command: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$TEST_DIR/bin/"*

make_image() {
  local version=$1 arch=$2 release_type=$3 layers=${4:-1}
  local image_dir="$TEST_DIR/image-$version-$arch"
  local name=al2027-preview-container
  case "$release_type" in stable|lts) name=al2027-container ;; esac
  mkdir -p "$image_dir/rootfs/usr/lib" "$image_dir/rootfs/root" "$image_dir/rootfs/etc"
  printf 'original resolver\n' > "$image_dir/rootfs/etc/resolv.conf"
  printf 'NAME="Amazon Linux"\n' > "$image_dir/rootfs/usr/lib/os-release"
  if [ "$release_type" != missing ]; then
    printf 'RELEASE_TYPE=%s\n' "$release_type" >> "$image_dir/rootfs/usr/lib/os-release"
  fi
  tar -cf "$image_dir/layer.tar" -C "$image_dir/rootfs" .
  if [ "$layers" = 1 ]; then
    printf '[{"Layers":["layer.tar"]}]\n' > "$image_dir/manifest.json"
  else
    printf '[{"Layers":["layer.tar","other.tar"]}]\n' > "$image_dir/manifest.json"
  fi
  tar -cJf "$FIXTURES/$name-$version-$arch.docker.tar.xz" -C "$image_dir" manifest.json layer.tar
}

for arch in x86_64 arm64; do
  make_image 2027.0.20261218.3 "$arch" development
  make_image 2027.0.20261219.3 "$arch" stable
done
make_image 2027.0.20261220.3 x86_64 unknown
make_image 2027.0.20261221.3 x86_64 development 2
make_image 2027.0.20261222.3 x86_64 missing
make_image 2027.0.20261223.3 x86_64 lts
make_image 2027.0.20261223.3 arm64 experiment
mkdir -p "$TEST_DIR/al2023/usr/lib" "$TEST_DIR/al2023/root" "$TEST_DIR/al2023/etc"
printf 'NAME="Amazon Linux"\n' > "$TEST_DIR/al2023/usr/lib/os-release"
for arch in x86_64 arm64; do
  tar -cJf "$FIXTURES/al2023-container-2023.12.20261219.0-$arch.tar.xz" -C "$TEST_DIR/al2023" .
done

expect_failure() {
  local expected=$1
  shift
  if "$@" > "$TEST_DIR/failure.log" 2>&1; then
    echo "Expected failure: $*" >&2
    exit 1
  fi
  if ! grep -Fq "$expected" "$TEST_DIR/failure.log"; then
    cat "$TEST_DIR/failure.log" >&2
    echo "Expected error containing: $expected" >&2
    exit 1
  fi
}

cd "$TEST_DIR/work"
check_inferred_distro() (
  . ./build-common.sh
  infer_build_distro "$1" || return 1
  if [ "$BUILD_DISTRO" != "$2" ] || [ "$BUILD_VERSION" != "$3" ]; then
    echo "Incorrect distro or version inferred from $1" >&2
    return 1
  fi
)
check_inferred_distro 2023.12.20261219.0 AL2023 2023.12.20261219.0
check_inferred_distro AL2023.12.20261219.0 AL2023 2023.12.20261219.0
check_inferred_distro 2027.0.20261218.3 AL2027 2027.0.20261218.3
check_inferred_distro AL2027.0.20261218.3 AL2027 2027.0.20261218.3
check_inferred_distro AL2027.0.20261218.3-Preview AL2027 2027.0.20261218.3
expect_failure "Cannot infer distro" check_inferred_distro "" AL2027 ""
expect_failure "Cannot infer distro" check_inferred_distro AL2028.0.20261218.3 AL2027 ""
expect_failure "Invalid AL2027 image version" check_inferred_distro AL2027.invalid AL2027 ""
expect_failure "Invalid AL2023 image version" check_inferred_distro AL2023.12.20261219.0-Preview AL2023 ""

./build-all.sh AL2027.0.20261218.3-Preview --distro AL2027
test -f AL2027-Preview-x86_64.wsl
test -f AL2027-Preview-arm64.wsl
tar -xOzf AL2027-Preview-x86_64.wsl ./etc/wsl-distribution.conf | tr -d '\r' | grep -q '^defaultName = AL2027-Preview$'
test "$(tar -xOzf AL2027-Preview-x86_64.wsl ./etc/resolv.conf)" = 'original resolver'
tar -tzf AL2027-Preview-x86_64.wsl | grep -qx './usr/bin/sudo'
./distribution_info.sh 2027.0.20261218.3 --distro AL2027
x86_hash=$(sha256sum AL2027-Preview-x86_64.wsl | cut -d ' ' -f 1)
arm_hash=$(sha256sum AL2027-Preview-arm64.wsl | cut -d ' ' -f 1)
jq -e --arg x "$x86_hash" --arg a "$arm_hash" '
  .ModernDistributions.AmazonLinux | length == 1 and
  .[0].Name == "AL2027-Preview" and
  .[0].Amd64Url.Sha256 == $x and .[0].Arm64Url.Sha256 == $a and
  (.[0].Amd64Url.Url | endswith("/AL2027.0.20261218.3-Preview/AL2027-Preview-x86_64.wsl"))
' DistributionInfo.json >/dev/null
./publish.sh 2027.0.20261218.3 --distro AL2027
grep -qx -- '--prerelease' "$GH_LOG"

: > "$GH_LOG"
./publish.sh AL2027.0.20261218.3-Preview --distro AL2027 --replace-assets
cat > "$FIXTURES/expected-gh-log" <<'EOF'
auth
status
release
view
AL2027.0.20261218.3-Preview
--repo
clarson/amazon-linux-wsl
release
upload
AL2027.0.20261218.3-Preview
./AL2027-Preview-x86_64.wsl
./AL2027-Preview-arm64.wsl
--repo
clarson/amazon-linux-wsl
--clobber
release
upload
AL2027.0.20261218.3-Preview
./DistributionInfo.json
--repo
clarson/amazon-linux-wsl
--clobber
EOF
diff -u "$FIXTURES/expected-gh-log" "$GH_LOG"
jq -e --arg x "$x86_hash" --arg a "$arm_hash" '
  .ModernDistributions.AmazonLinux[0] |
  .Amd64Url.Sha256 == $x and .Arm64Url.Sha256 == $a and
  (.Amd64Url.Url | endswith("/AL2027.0.20261218.3-Preview/AL2027-Preview-x86_64.wsl")) and
  (.Arm64Url.Url | endswith("/AL2027.0.20261218.3-Preview/AL2027-Preview-arm64.wsl"))
' DistributionInfo.json >/dev/null
./distribution_info.sh AL2027.0.20261218.3-Preview --distro AL2027
: > "$GH_LOG"
expect_failure "Requested release AL2027.0.20261218.3 does not match image release AL2027.0.20261218.3-Preview" \
  ./publish.sh AL2027.0.20261218.3 --distro AL2027 --replace-assets
test ! -s "$GH_LOG"
expect_failure "Requested release AL2027.0.20261218.3 does not match image release AL2027.0.20261218.3-Preview" \
  ./build-all.sh AL2027.0.20261218.3 --distro AL2027
expect_failure "Invalid AL2027 image version" ./build-all.sh AL2023.12.20261219.0 --distro AL2027
expect_failure "Invalid AL2027 image version" ./build-all.sh AL2027.0.20261218.3-Preview-extra --distro AL2027
expect_failure "Invalid AL2023 image version" ./build-all.sh AL2023.12.20261219.0-Preview --distro AL2023
expect_failure "Specify an image version" ./publish.sh --distro AL2027 --replace-assets
expect_failure "Specify --replace-assets only once" ./publish.sh 2027.0.20261218.3 --replace-assets --replace-assets
expect_failure "Unknown option: --revision" ./publish.sh 2027.0.20261218.3 --revision auto
expect_failure "Unknown option: --revision" ./distribution_info.sh 2027.0.20261218.3 --revision 1
for failed_step in view images catalog; do
  : > "$GH_LOG"
  case "$failed_step" in
    view) error="Cannot find or access existing release" ;;
    images) error="Failed to replace image assets" ;;
    catalog) error="Failed to replace the catalog" ;;
  esac
  expect_failure "$error" env TEST_GH_FAIL="$failed_step" ./publish.sh 2027.0.20261218.3 --distro AL2027 --replace-assets
  if grep -qx 'create' "$GH_LOG"; then
    echo "Release creation attempted after $failed_step failure" >&2
    exit 1
  fi
  if [ "$failed_step" = view ] && grep -qx 'upload' "$GH_LOG"; then
    echo "Upload attempted for inaccessible release" >&2
    exit 1
  fi
  if [ "$failed_step" = images ] && grep -qx './DistributionInfo.json' "$GH_LOG"; then
    echo "Catalog uploaded after image upload failure" >&2
    exit 1
  fi
done

./build-all.sh 2027.0.20261219.3 --distro AL2027
test -f AL2027-x86_64.wsl
test -f AL2027-arm64.wsl
./distribution_info.sh AL2027.0.20261219.3 --distro AL2027
: > "$GH_LOG"
expect_failure "Requested release AL2027.0.20261219.3-Preview does not match image release AL2027.0.20261219.3" \
  ./publish.sh AL2027.0.20261219.3-Preview --distro AL2027 --replace-assets
test ! -s "$GH_LOG"
: > "$GH_LOG"
./publish.sh 2027.0.20261219.3 --distro AL2027
if grep -qx -- '--prerelease' "$GH_LOG"; then
  echo "Stable release was marked as a prerelease" >&2
  exit 1
fi
jq -e '.ModernDistributions.AmazonLinux[0].Name == "AL2027"' DistributionInfo.json >/dev/null

./build.sh x86_64 2027.0.20261223.3 --distro AL2027
tar -xOzf AL2027-x86_64.wsl ./usr/lib/wsl/amazon-linux-build-info | grep -qx 'STATUS=stable'
./build.sh arm64 2027.0.20261223.3 --distro AL2027
tar -xOzf AL2027-Preview-arm64.wsl ./usr/lib/wsl/amazon-linux-build-info | grep -qx 'STATUS=preview'
cp AL2027-arm64.wsl AL2027-Preview-arm64.wsl
expect_failure "Expected one matching pair" ./distribution_info.sh 2027.0.20261218.3 --distro AL2027
expect_failure "Unknown or missing AL2027 RELEASE_TYPE" ./build.sh x86_64 2027.0.20261220.3 --distro AL2027
expect_failure "Unsupported AL2027 Docker archive" ./build.sh x86_64 2027.0.20261221.3 --distro AL2027
expect_failure "Unknown or missing AL2027 RELEASE_TYPE" ./build.sh x86_64 2027.0.20261222.3 --distro AL2027
expect_failure "Invalid AL2027 image version" ./build.sh x86_64 2023.12.20261219.0 --distro AL2027
expect_failure "configure QEMU binfmt" env TEST_CHROOT_FAIL=1 ./build.sh x86_64 2027.0.20261218.3 --distro AL2027
expect_failure "Failed to install first-run dependencies" env TEST_PACKAGE_FAIL=1 ./build.sh x86_64 2027.0.20261218.3 --distro AL2027

./build-all.sh
test -f AL2023-x86_64.wsl
test -f AL2023-arm64.wsl
tar -xOzf AL2023-x86_64.wsl ./etc/locale.conf | grep -qx 'LANG=C.UTF-8'
./distribution_info.sh 2023.12.20261219.0
x86_hash=$(sha256sum AL2023-x86_64.wsl | cut -d ' ' -f 1)
arm_hash=$(sha256sum AL2023-arm64.wsl | cut -d ' ' -f 1)
jq -e --arg x "$x86_hash" --arg a "$arm_hash" '
  .ModernDistributions.AmazonLinux[0] |
  .Name == "AL2023" and .Amd64Url.Sha256 == $x and .Arm64Url.Sha256 == $a
' DistributionInfo.json >/dev/null
: > "$GH_LOG"
./publish.sh 2023.12.20261219.0
if grep -qx -- '--prerelease' "$GH_LOG"; then
  echo "AL2023 release was marked as a prerelease" >&2
  exit 1
fi
: > "$GH_LOG"
./publish.sh AL2023.12.20261219.0 --replace-assets
test "$(grep -xc 'AL2023.12.20261219.0' "$GH_LOG")" = 3
test "$(grep -xc -- '--clobber' "$GH_LOG")" = 2
if grep -qx 'create' "$GH_LOG" || grep -qx -- '--prerelease' "$GH_LOG"; then
  echo "Stable replacement must not create or modify a release" >&2
  exit 1
fi
jq -e '
  .ModernDistributions.AmazonLinux[0] |
  (.Amd64Url.Url | endswith("/AL2023.12.20261219.0/AL2023-x86_64.wsl")) and
  (.Arm64Url.Url | endswith("/AL2023.12.20261219.0/AL2023-arm64.wsl"))
' DistributionInfo.json >/dev/null

for arch in x86_64 arm64; do
  tar -czf "AL2023-$arch.wsl" -C "$TEST_DIR/al2023" .
done
./distribution_info.sh 2023.12.20261219.0
printf 'not an archive\n' > AL2023-arm64.wsl
expect_failure "Expected one matching pair" ./distribution_info.sh 2023.12.20261219.0
./build.sh clean --distro AL2027
test -f AL2023-x86_64.wsl
test ! -f AL2027-x86_64.wsl

imagemagick_bin="$TEST_DIR/imagemagick-bin"
mkdir "$imagemagick_bin"
for command in bash dirname curl tar wget mktemp rm mkdir sed cp chmod gzip mv xz chroot mount unshare; do
  ln -s "$(command -v "$command")" "$imagemagick_bin/$command"
done
cat > "$imagemagick_bin/magick" <<'EOF'
#!/bin/bash
printf '%s\n' "${0##*/}" > "${!#}"
EOF
chmod +x "$imagemagick_bin/magick"
cp "$imagemagick_bin/magick" "$imagemagick_bin/convert"
PATH="$imagemagick_bin" ./build.sh x86_64 2023.12.20261219.0
test "$(tar -xOzf AL2023-x86_64.wsl ./usr/lib/wsl/ec2.ico)" = magick
rm "$imagemagick_bin/magick"
PATH="$imagemagick_bin" ./build.sh x86_64 2023.12.20261219.0
test "$(tar -xOzf AL2023-x86_64.wsl ./usr/lib/wsl/ec2.ico)" = convert
rm "$imagemagick_bin/convert"
expect_failure "Cannot find ImageMagick: install magick or convert" \
  env PATH="$imagemagick_bin" ./build.sh x86_64 2023.12.20261219.0

OOBE_ROOT="$TEST_DIR/oobe-root"
export OOBE_ROOT
mkdir -p "$OOBE_ROOT/usr/bin" "$OOBE_ROOT/usr/sbin" "$OOBE_ROOT/etc" "$OOBE_ROOT/root"
printf '#!/bin/bash\nexit 0\n' > "$OOBE_ROOT/usr/bin/mount"
printf '#!/bin/bash\nexit 0\n' > "$OOBE_ROOT/usr/bin/sudo"
chmod +x "$OOBE_ROOT/usr/bin/mount" "$OOBE_ROOT/usr/bin/sudo"
mkdir -p "$OOBE_ROOT/windows"
printf 'C: /mnt/c drvfs rw 0 0\n' > "$OOBE_ROOT/mounts"
cat > "$OOBE_ROOT/windows/powershell.exe" <<'EOF'
#!/bin/bash
cat >/dev/null
if [ "${TEST_POWERSHELL_FAIL:-0}" = 1 ]; then exit 1; fi
printf '%s\r\n' "${TEST_WINDOWS_LOCALE:-en-US}"
EOF
cat > "$TEST_DIR/bin/locale" <<'EOF'
#!/bin/bash
printf '%s\n' C C.utf8 POSIX "${TEST_LINUX_LOCALE:-en_US.utf8}"
EOF
for command in adduser usermod; do
  printf '#!/bin/bash\nexit 0\n' > "$OOBE_ROOT/usr/sbin/$command"
done
cat > "$OOBE_ROOT/usr/sbin/adduser" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$OOBE_ROOT/adduser.log"
EOF
printf '#!/bin/bash\nexit 2\n' > "$TEST_DIR/bin/getent"
cat > "$TEST_DIR/bin/dnf" <<'EOF'
#!/bin/bash
if [ "$1" = '-q' ]; then
  case "${!#}" in
    glibc-langpack-en|glibc-langpack-de) printf '%s\n' "${!#}" ;;
    glibc-langpack-zz) ;;
    *) echo "Unexpected dnf query: $*" >&2; exit 1 ;;
  esac
  exit
fi
printf '%s\n' "$*" >> "$OOBE_ROOT/dnf.log"
case "$*" in
  'install -y glibc-langpack-en'|'install -y glibc-langpack-de') ;;
  *) echo "Unexpected dnf invocation: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$OOBE_ROOT/usr/sbin/"* "$OOBE_ROOT/windows/powershell.exe" "$TEST_DIR/bin/getent" "$TEST_DIR/bin/dnf" "$TEST_DIR/bin/locale"
sed -e "s|/usr/sbin/|$OOBE_ROOT/usr/sbin/|g" \
  -e "s|/usr/bin/mount|$OOBE_ROOT/usr/bin/mount|g" \
  -e "s|/usr/bin/sudo|$OOBE_ROOT/usr/bin/sudo|g" \
  -e "s|/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe|$OOBE_ROOT/windows/powershell.exe|g" \
  -e "s|/proc/mounts|$OOBE_ROOT/mounts|g" \
  -e "s|/etc/wsl.conf|$OOBE_ROOT/etc/wsl.conf|g" \
  -e "s|/etc/locale.conf|$OOBE_ROOT/etc/locale.conf|g" \
  -e "s|/root/.bash_profile|$OOBE_ROOT/root/.bash_profile|g" \
  "$REPO/oobe.sh" > "$TEST_DIR/oobe.sh"

tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
touch "$OOBE_ROOT/root/.bash_profile"
printf 'testuser\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
grep -qx 'install -y glibc-langpack-en' "$OOBE_ROOT/dnf.log"
grep -qx 'LANG=en_US.UTF-8' "$OOBE_ROOT/etc/locale.conf"
grep -qx 'default=testuser' "$OOBE_ROOT/etc/wsl.conf"
grep -qx 'mountFsTab=false' "$OOBE_ROOT/etc/wsl.conf"
grep -qx 'enabled=true' "$OOBE_ROOT/etc/wsl.conf"
if grep -qx 'enabled=false' "$OOBE_ROOT/etc/wsl.conf" || grep -qx '\[interop\]' "$OOBE_ROOT/etc/wsl.conf"; then
  echo "Automount settings were not enabled" >&2
  exit 1
fi
grep -Fq 'set enabled=false under [automount] in ' "$TEST_DIR/oobe.log"
if grep -Fq 'Automount the host file system on startup?' "$TEST_DIR/oobe.log"; then
  echo "Automount should not prompt during first-run setup" >&2
  exit 1
fi
grep -Fq 'exit Linux, then run these commands in Windows PowerShell' "$TEST_DIR/oobe.log"
grep -Fxq "  wsl.exe --terminate 'TestDistro'" "$TEST_DIR/oobe.log"
grep -Fxq "  wsl.exe --distribution 'TestDistro'" "$TEST_DIR/oobe.log"
test ! -f "$OOBE_ROOT/root/.bash_profile"

: > "$OOBE_ROOT/dnf.log"
tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf 'testuser\n' | WSL_DISTRO_NAME="Test Distro's" bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
test "$(cat "$OOBE_ROOT/dnf.log")" = 'install -y glibc-langpack-en'
grep -Fxq "  wsl.exe --terminate 'Test Distro''s'" "$TEST_DIR/oobe.log"
grep -Fxq "  wsl.exe --distribution 'Test Distro''s'" "$TEST_DIR/oobe.log"

tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
sed -i 's/^enabled=true$/enabled=false/' "$OOBE_ROOT/etc/wsl.conf"
printf 'testuser\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
grep -qx 'enabled=false' "$OOBE_ROOT/etc/wsl.conf"

mv "$OOBE_ROOT/usr/bin/mount" "$OOBE_ROOT/usr/bin/mount.saved"
expect_failure "Required first-run command is missing:" \
  env WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh"
mv "$OOBE_ROOT/usr/bin/mount.saved" "$OOBE_ROOT/usr/bin/mount"

: > "$OOBE_ROOT/dnf.log"
tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf 'testuser\n' | env TEST_WINDOWS_LOCALE=de-DE TEST_LINUX_LOCALE=de_DE.utf8 \
  WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
grep -qx 'install -y glibc-langpack-de' "$OOBE_ROOT/dnf.log"
grep -qx 'LANG=de_DE.UTF-8' "$OOBE_ROOT/etc/locale.conf"
if grep -qx 'enabled=false' "$OOBE_ROOT/etc/wsl.conf"; then
  echo "Automount was not enabled by default" >&2
  exit 1
fi

expect_failure "Could not read the Windows user locale" \
  env TEST_POWERSHELL_FAIL=1 WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh"
expect_failure "Cannot automatically map Windows locale" \
  env TEST_WINDOWS_LOCALE=zh-Hans-CN WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" <<< 'n'
expect_failure "is not available as en_US.UTF-8" \
  env TEST_LINUX_LOCALE=fr_FR.utf8 WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" <<< 'n'
expect_failure "No Amazon Linux language package" \
  env TEST_WINDOWS_LOCALE=zz-ZZ WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" <<< 'n'

tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf 'y\ntestuser\n' | env TEST_WINDOWS_LOCALE=zh-Hans-CN \
  WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log" 2> "$TEST_DIR/oobe.err"
grep -q "Cannot automatically map Windows locale" "$TEST_DIR/oobe.err"
grep -qx 'LANG=C.UTF-8' "$OOBE_ROOT/etc/locale.conf"
grep -qx 'default=testuser' "$OOBE_ROOT/etc/wsl.conf"

: > "$OOBE_ROOT/adduser.log"
tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf '\n   \ntestuser\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
test "$(grep -c '^Username cannot be empty\.$' "$TEST_DIR/oobe.log")" -eq 2
test "$(cat "$OOBE_ROOT/adduser.log")" = '--uid 1000 testuser'
grep -qx 'default=testuser' "$OOBE_ROOT/etc/wsl.conf"
expect_failure "No username provided; setup cancelled." \
  env WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" < /dev/null
echo "Workflow tests passed"
