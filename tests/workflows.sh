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
EOF
chmod +x "$TEST_DIR/bin/"*

make_image() {
  local version=$1 arch=$2 release_type=$3 layers=${4:-1}
  local image_dir="$TEST_DIR/image-$version-$arch"
  local name=al2027-preview-container
  case "$release_type" in stable|lts) name=al2027-container ;; esac
  mkdir -p "$image_dir/rootfs/usr/lib" "$image_dir/rootfs/root"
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
mkdir -p "$TEST_DIR/al2023/usr/lib" "$TEST_DIR/al2023/root"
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
./build-all.sh --distro AL2027
test -f AL2027-Preview-x86_64.wsl
test -f AL2027-Preview-arm64.wsl
tar -xOzf AL2027-Preview-x86_64.wsl ./etc/wsl-distribution.conf | tr -d '\r' | grep -q '^defaultName = AL2027-Preview$'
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

./build-all.sh 2027.0.20261219.3 --distro AL2027
test -f AL2027-x86_64.wsl
test -f AL2027-arm64.wsl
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

./build-all.sh
test -f AL2023-x86_64.wsl
test -f AL2023-arm64.wsl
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
for command in bash dirname curl tar wget mktemp rm mkdir sed cp chmod gzip mv xz; do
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
for command in adduser usermod sudo; do
  printf '#!/bin/bash\nexit 0\n' > "$OOBE_ROOT/usr/sbin/$command"
done
printf '#!/bin/bash\nexit 2\n' > "$TEST_DIR/bin/getent"
cat > "$TEST_DIR/bin/dnf" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$OOBE_ROOT/dnf.log"
if [ "$*" != 'install -y util-linux-core' ]; then
  echo "Unexpected dnf invocation: $*" >&2
  exit 1
fi
printf '#!/bin/bash\nexit 0\n' > "$OOBE_ROOT/usr/bin/mount"
chmod +x "$OOBE_ROOT/usr/bin/mount"
EOF
chmod +x "$OOBE_ROOT/usr/sbin/"* "$TEST_DIR/bin/getent" "$TEST_DIR/bin/dnf"
sed -e "s|/usr/sbin/|$OOBE_ROOT/usr/sbin/|g" \
  -e "s|/usr/bin/mount|$OOBE_ROOT/usr/bin/mount|g" \
  -e "s|/etc/wsl.conf|$OOBE_ROOT/etc/wsl.conf|g" \
  -e "s|/root/.bash_profile|$OOBE_ROOT/root/.bash_profile|g" \
  "$REPO/oobe.sh" > "$TEST_DIR/oobe.sh"

tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
touch "$OOBE_ROOT/root/.bash_profile"
printf 'testuser\ny\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
test "$(cat "$OOBE_ROOT/dnf.log")" = 'install -y util-linux-core'
grep -qx 'default=testuser' "$OOBE_ROOT/etc/wsl.conf"
grep -qx 'mountFsTab=false' "$OOBE_ROOT/etc/wsl.conf"
if grep -qx 'enabled=false' "$OOBE_ROOT/etc/wsl.conf" || grep -qx '\[interop\]' "$OOBE_ROOT/etc/wsl.conf"; then
  echo "Automount settings were not enabled" >&2
  exit 1
fi
grep -q 'wsl.exe --terminate TestDistro' "$TEST_DIR/oobe.log"
test ! -f "$OOBE_ROOT/root/.bash_profile"

: > "$OOBE_ROOT/dnf.log"
tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf 'testuser\ny\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
test ! -s "$OOBE_ROOT/dnf.log"

rm "$OOBE_ROOT/usr/bin/mount"
tr -d '\r' < "$REPO/wsl.conf" > "$OOBE_ROOT/etc/wsl.conf"
printf 'testuser\nn\n' | WSL_DISTRO_NAME=TestDistro bash "$TEST_DIR/oobe.sh" > "$TEST_DIR/oobe.log"
test ! -s "$OOBE_ROOT/dnf.log"
grep -qx 'enabled=false' "$OOBE_ROOT/etc/wsl.conf"
grep -qx 'appendWindowsPath=false' "$OOBE_ROOT/etc/wsl.conf"
if grep -q 'wsl.exe --terminate' "$TEST_DIR/oobe.log"; then
  echo "Automount restart was requested after declining" >&2
  exit 1
fi
echo "Workflow tests passed"
