#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"
parse_build_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -gt 1 ]; then
  echo "Usage: $0 [version] [--distro AL2023|AL2027]" >&2
  exit 1
fi
if [ "$EUID" -ne 0 ]; then
  echo Must run as root >&2
  exit 1
fi
resolve_build_version "${POSITIONAL_ARGS[0]:-}" || exit 1
echo "Building $BUILD_DISTRO version $BUILD_VERSION"
"$SCRIPT_DIR/build.sh" x86_64 "${REQUESTED_RELEASE_TAG:-$BUILD_VERSION}" --distro "$BUILD_DISTRO" || exit 1
"$SCRIPT_DIR/build.sh" arm64 "${REQUESTED_RELEASE_TAG:-$BUILD_VERSION}" --distro "$BUILD_DISTRO" || exit 1
select_artifacts || exit 1
echo "To publish, run: ./publish.sh ${REQUESTED_RELEASE_TAG:-$BUILD_VERSION} --distro $BUILD_DISTRO"
