#!/bin/bash

set -o pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"

download_image() {
  local xzfile=$1
  local build_url="$IMAGE_BASE/$BUILD_VERSION/$CONTAINER/$xzfile"

  echo "Downloading $build_url"
  wget -q -O "$TEMP_DIR/$xzfile" "$build_url" || {
    echo "Download failed: $build_url" >&2
    return 1
  }
  mkdir "$TEMP_DIR/rootfs"
}

prepare_al2023_rootfs() {
  local xzfile="al2023-container-$BUILD_VERSION-$BUILD_ARCH.tar.xz"

  download_image "$xzfile" || return 1
  tar --numeric-owner -xf "$TEMP_DIR/$xzfile" -C "$TEMP_DIR/rootfs" || return 1
  BUILD_STATUS=stable
}

prepare_al2027_rootfs() {
  local sums xzfile manifest layer release_file release_type

  if ! command -v jq >/dev/null; then
    echo "Cannot find jq, required to read AL2027 container manifests" >&2
    return 1
  fi
  sums=$(curl -fsSL "$IMAGE_BASE/$BUILD_VERSION/$CONTAINER/SHA256SUMS") || return 1
  xzfile=$(printf '%s\n' "$sums" | awk '{print $2}' | grep -Ex "al2027(-preview)?-container-${BUILD_VERSION//./\\.}-$BUILD_ARCH\\.docker\\.tar\\.xz") || {
    echo "Cannot find the AL2027 container image for $BUILD_VERSION ($BUILD_ARCH)." >&2
    return 1
  }
  if [ "$(printf '%s\n' "$xzfile" | wc -l)" -ne 1 ]; then
    echo "Multiple AL2027 container images match $BUILD_VERSION ($BUILD_ARCH)." >&2
    return 1
  fi

  download_image "$xzfile" || return 1
  manifest=$(tar -xOf "$TEMP_DIR/$xzfile" manifest.json) || return 1
  layer=$(printf '%s' "$manifest" | jq -er '
    if length == 1 and (.[0].Layers | type == "array" and length == 1)
    then .[0].Layers[0] | select(type == "string" and test("^[a-zA-Z0-9_-]+(\\/[a-zA-Z0-9_-]+)*\\.tar$"))
    else empty end
  ') || {
    echo "Unsupported AL2027 Docker archive: expected exactly one image and one layer." >&2
    return 1
  }
  tar -xOf "$TEMP_DIR/$xzfile" "$layer" | tar --numeric-owner -xf - -C "$TEMP_DIR/rootfs" || return 1

  release_file="$TEMP_DIR/rootfs/usr/lib/os-release"
  if [ ! -f "$release_file" ]; then
    echo "AL2027 image is missing usr/lib/os-release." >&2
    return 1
  fi
  release_type=$(sed -n 's/^RELEASE_TYPE=["'\'']\{0,1\}\([a-z]*\)["'\'']\{0,1\}$/\1/p' "$release_file")
  case "$release_type" in
    development|experiment) BUILD_STATUS=preview ;;
    stable|lts) BUILD_STATUS=stable ;;
    *) echo "Unknown or missing AL2027 RELEASE_TYPE: $release_type" >&2; return 1 ;;
  esac
}

install_first_run_dependencies() {
  local rootfs="$TEMP_DIR/rootfs"
  local had_resolv=false

  if ! chroot "$rootfs" /usr/bin/true; then
    echo "Cannot execute $BUILD_ARCH programs in the image; configure QEMU binfmt for cross-architecture builds." >&2
    return 1
  fi

  if [ -e "$rootfs/etc/resolv.conf" ] || [ -L "$rootfs/etc/resolv.conf" ]; then
    mv "$rootfs/etc/resolv.conf" "$TEMP_DIR/resolv.conf.original" || return 1
    had_resolv=true
  fi
  cp -L /etc/resolv.conf "$rootfs/etc/resolv.conf" || return 1

  if ! unshare --mount --propagation private bash -c '
    set -e
    rootfs=$1
    mount -t proc proc "$rootfs/proc"
    mount --rbind /dev "$rootfs/dev"
    chroot "$rootfs" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 \
      /usr/bin/dnf install -y util-linux-core shadow-utils sudo
    chroot "$rootfs" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 \
      /usr/bin/dnf clean all
  ' bash "$rootfs"; then
    echo "Failed to install first-run dependencies in the $BUILD_DISTRO image." >&2
    return 1
  fi

  rm "$rootfs/etc/resolv.conf" || return 1
  if [ "$had_resolv" = true ]; then
    mv "$TEMP_DIR/resolv.conf.original" "$rootfs/etc/resolv.conf" || return 1
  fi
}

if [ "${1:-}" = clean ]; then
  shift
  parse_build_args "$@" || exit 1
  if [ "${#POSITIONAL_ARGS[@]}" -ne 0 ]; then
    echo "Usage: $0 clean [--distro AL2023|AL2027]" >&2
    exit 1
  fi
  echo "Cleaning $BUILD_DISTRO artifacts"
  rm -f "$BUILD_DISTRO-arm64.wsl" "$BUILD_DISTRO-x86_64.wsl" \
    "$BUILD_DISTRO-Preview-arm64.wsl" "$BUILD_DISTRO-Preview-x86_64.wsl" DistributionInfo.json
  exit
fi

parse_build_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -lt 1 ] || [ "${#POSITIONAL_ARGS[@]}" -gt 2 ]; then
  echo "Usage: $0 <x86_64|arm64> [version] [--distro AL2023|AL2027]" >&2
  exit 1
fi
BUILD_ARCH=${POSITIONAL_ARGS[0]}
case "$BUILD_ARCH" in
  x86_64) CONTAINER=container ;;
  arm64) CONTAINER=container-arm64 ;;
  *) echo "Invalid arch: $BUILD_ARCH. Choose x86_64 or arm64." >&2; exit 1 ;;
esac

if [ "$EUID" -ne 0 ]; then
  echo Must run as root >&2
  exit 1
fi

for file in terminal-profile.json wsl.conf wsl-distribution.conf ec2icon.svg oobe.sh; do
  if [ ! -f "$file" ]; then
    echo "Working directory is missing $file" >&2
    exit 1
  fi
done

resolve_build_version "${POSITIONAL_ARGS[1]:-}" || exit 1
for command in curl tar wget chroot mount unshare; do
  if ! command -v "$command" >/dev/null; then
    echo "Cannot find $command" >&2
    exit 1
  fi
done

if command -v magick >/dev/null; then
  IMAGEMAGICK_COMMAND=magick
elif command -v convert >/dev/null; then
  IMAGEMAGICK_COMMAND=convert
else
  echo "Cannot find ImageMagick: install magick or convert" >&2
  exit 1
fi

LASTDIR=$PWD
TEMP_DIR=$(mktemp -d -t build.XXXXXX) || exit 1
trap 'rm -rf "$TEMP_DIR"' EXIT

case "$BUILD_DISTRO" in
  AL2023) prepare_al2023_rootfs ;;
  AL2027) prepare_al2027_rootfs ;;
esac || exit 1
validate_requested_release || exit 1
install_first_run_dependencies || exit 1
artifact_prefix "$BUILD_STATUS"

cd "$TEMP_DIR/rootfs" || exit 1
mkdir -p usr/lib/wsl etc/sudoers.d || exit 1
printf 'DISTRO=%s\nVERSION=%s\nSTATUS=%s\n' "$BUILD_DISTRO" "$BUILD_VERSION" "$BUILD_STATUS" \
  > usr/lib/wsl/amazon-linux-build-info || exit 1
printf 'LANG=C.UTF-8\n' > etc/locale.conf || exit 1
printf '%%adm\tALL=(ALL)\tNOPASSWD: ALL\n' > etc/sudoers.d/adm || exit 1
chmod 400 etc/sudoers.d/adm || exit 1
sed "s/{BUILD_DISTRO}/$ARTIFACT_PREFIX/g" "$LASTDIR/wsl-distribution.conf" > etc/wsl-distribution.conf || exit 1
cp "$LASTDIR/terminal-profile.json" usr/lib/wsl/terminal-profile.json || exit 1
cp "$LASTDIR/oobe.sh" etc/oobe.sh || exit 1
chmod a+x etc/oobe.sh || exit 1
cp "$LASTDIR/wsl.conf" etc/wsl.conf || exit 1
"$IMAGEMAGICK_COMMAND" -density 256x256 -background transparent \
  -define icon:auto-resize=256,128,96,64,48,32,16 "$LASTDIR/ec2icon.svg" usr/lib/wsl/ec2.ico || exit 1
echo 'bash /etc/oobe.sh || exit 1' > root/.bash_profile || exit 1
chmod u+x root/.bash_profile || exit 1

echo "Creating $ARTIFACT_PREFIX-$BUILD_ARCH.wsl ($BUILD_VERSION)"
tar --numeric-owner -cf - . | gzip --best > "$TEMP_DIR/output.wsl" || exit 1
mv "$TEMP_DIR/output.wsl" "$LASTDIR/$ARTIFACT_PREFIX-$BUILD_ARCH.wsl" || exit 1
echo "Created $ARTIFACT_PREFIX-$BUILD_ARCH.wsl ($BUILD_VERSION, $BUILD_STATUS)"
