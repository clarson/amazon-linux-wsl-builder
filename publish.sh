#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"
parse_release_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -gt 1 ]; then
  echo "Usage: $0 [version] [--distro AL2023|AL2027] [--revision auto|number]" >&2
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
if [ "$RELEASE_REVISION" = auto ]; then
  RELEASE_REVISION=
  release_tag
  base_tag=$RELEASE_TAG
  tags=$(run_gh api --paginate "repos/$REPO/tags?per_page=100" --jq '.[].name') || {
    echo "Cannot list existing release tags." >&2
    exit 1
  }
  releases=$(run_gh api --paginate "repos/$REPO/releases?per_page=100" --jq '.[].tag_name') || {
    echo "Cannot list existing releases." >&2
    exit 1
  }
  max_revision=0
  while IFS= read -r tag; do
    case "$tag" in
      "$base_tag"-r*)
        revision=${tag#"$base_tag"-r}
        if [[ "$revision" =~ ^[1-9][0-9]*$ ]]; then
          if [ "${#revision}" -gt 9 ]; then
            echo "Existing revision is too large: $tag" >&2
            exit 1
          fi
          if [ "$revision" -gt "$max_revision" ]; then
            max_revision=$revision
          fi
        fi
        ;;
    esac
  done < <(printf '%s\n%s\n' "$tags" "$releases")
  if [ "$max_revision" -ge 999999999 ]; then
    echo "Revision limit reached for $base_tag." >&2
    exit 1
  fi
  RELEASE_REVISION=$((max_revision + 1))
fi

release_tag
RELEASE_ARGS=()
if [ "$BUILD_STATUS" = preview ]; then
  RELEASE_ARGS+=(--prerelease)
fi
if [ -n "$RELEASE_REVISION" ]; then
  "$SCRIPT_DIR/distribution_info.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" \
    --revision "$RELEASE_REVISION" || exit 1
  main_sha=$(run_gh api "repos/$REPO/git/ref/heads/main" --jq '.object.sha') || {
    echo "Cannot resolve the release repository's main branch." >&2
    exit 1
  }
  if [[ ! "$main_sha" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Invalid release repository commit ID." >&2
    exit 1
  fi
  if ! run_gh api --method POST "repos/$REPO/git/refs" \
    -f "ref=refs/tags/$RELEASE_TAG" -f "sha=$main_sha" --silent; then
    echo "Cannot reserve $RELEASE_TAG; it may already exist. Retry with a new revision." >&2
    exit 1
  fi
  RELEASE_ARGS+=(--verify-tag --latest=false)
else
  "$SCRIPT_DIR/distribution_info.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1
  RELEASE_ARGS+=(--target main)
fi
echo "Publishing $RELEASE_TAG"
if ! run_gh release create "$RELEASE_TAG" \
  "./$ARTIFACT_PREFIX-x86_64.wsl" "./$ARTIFACT_PREFIX-arm64.wsl" ./DistributionInfo.json \
  --repo "$REPO" \
  --title "$RELEASE_TAG" \
  --notes "Release of $ARTIFACT_PREFIX WSL distribution for version $BUILD_VERSION" \
  "${RELEASE_ARGS[@]}"; then
  echo "Failed to publish $RELEASE_TAG." >&2
  if [ -n "$RELEASE_REVISION" ]; then
    echo "The reserved tag or an incomplete release may remain; review it before retrying." >&2
  fi
  exit 1
fi
