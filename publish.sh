#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"
REPLACE_ASSETS=false
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --replace-assets)
      if [ "$REPLACE_ASSETS" = true ]; then
        echo "Specify --replace-assets only once." >&2
        exit 1
      fi
      REPLACE_ASSETS=true
      shift
      ;;
    *) args+=("$1"); shift ;;
  esac
done
parse_build_args "${args[@]}" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -gt 1 ]; then
  echo "Usage: $0 [version] [--distro AL2023|AL2027] [--replace-assets]" >&2
  exit 1
fi
if [ "$REPLACE_ASSETS" = true ] && [ -z "${POSITIONAL_ARGS[0]:-}" ]; then
  echo "Specify an image version when replacing release assets." >&2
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

REPO=clarson/amazon-linux-wsl
release_tag
if [ "$REPLACE_ASSETS" = true ]; then
  if ! run_gh release view "$RELEASE_TAG" --repo "$REPO" >/dev/null; then
    echo "Cannot find or access existing release $RELEASE_TAG; no assets were changed." >&2
    exit 1
  fi
  "$SCRIPT_DIR/distribution_info.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1
  echo "Replacing assets on $RELEASE_TAG"
  if ! run_gh release upload "$RELEASE_TAG" \
    "./$ARTIFACT_PREFIX-x86_64.wsl" "./$ARTIFACT_PREFIX-arm64.wsl" \
    --repo "$REPO" --clobber; then
    echo "Failed to replace image assets on $RELEASE_TAG; assets may be missing or inconsistent. Retry the replacement." >&2
    exit 1
  fi
  if ! run_gh release upload "$RELEASE_TAG" ./DistributionInfo.json \
    --repo "$REPO" --clobber; then
    echo "Failed to replace the catalog on $RELEASE_TAG; assets may be missing or inconsistent. Retry the replacement." >&2
    exit 1
  fi
  exit 0
fi

"$SCRIPT_DIR/distribution_info.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1
RELEASE_ARGS=(--target main)
if [ "$BUILD_STATUS" = preview ]; then
  RELEASE_ARGS+=(--prerelease)
fi
echo "Publishing $RELEASE_TAG"
if ! run_gh release create "$RELEASE_TAG" \
  "./$ARTIFACT_PREFIX-x86_64.wsl" "./$ARTIFACT_PREFIX-arm64.wsl" ./DistributionInfo.json \
  --repo "$REPO" \
  --title "$RELEASE_TAG" \
  --notes "Release of $ARTIFACT_PREFIX WSL distribution for version $BUILD_VERSION" \
  "${RELEASE_ARGS[@]}"; then
  echo "Failed to publish $RELEASE_TAG." >&2
  exit 1
fi
