#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"
parse_build_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -gt 1 ]; then
  echo "Usage: $0 [version] [--distro AL2023|AL2027]" >&2
  exit 1
fi
resolve_build_version "${POSITIONAL_ARGS[0]:-}" || exit 1
select_artifacts || exit 1

run_gh() {
  if [ -n "${SUDO_USER:-}" ]; then
    su "$SUDO_USER" -s /bin/bash -c 'exec "$@"' -- bash gh "$@"
  else
    gh "$@"
  fi
}

if ! run_gh auth status >/dev/null 2>&1; then
  echo "You must be authenticated with the GitHub CLI. Run 'gh auth login' and try again." >&2
  exit 1
fi
"$SCRIPT_DIR/distribution_info.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1

RELEASE_TAG="AL$BUILD_VERSION"
RELEASE_ARGS=()
if [ "$BUILD_STATUS" = preview ]; then
  RELEASE_TAG="$RELEASE_TAG-Preview"
  RELEASE_ARGS+=(--prerelease)
fi
run_gh release create "$RELEASE_TAG" \
  "./$ARTIFACT_PREFIX-x86_64.wsl" "./$ARTIFACT_PREFIX-arm64.wsl" ./DistributionInfo.json \
  --repo clarson/amazon-linux-wsl \
  --title "$RELEASE_TAG" \
  --notes "Release of $ARTIFACT_PREFIX WSL distribution for version $BUILD_VERSION" \
  --target main "${RELEASE_ARGS[@]}"
