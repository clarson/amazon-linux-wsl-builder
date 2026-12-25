#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"

if [ "$#" -eq 1 ] && [[ "$1" != --* ]]; then
  set -- --distro "$1"
fi
parse_build_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -ne 0 ]; then
  echo "Usage: bash $0 [AL2023|AL2027] (or --distro AL2023|AL2027)" >&2
  exit 1
fi

cd "$SCRIPT_DIR" || exit 1
if ! command -v flock >/dev/null; then
  echo "Cannot find flock, required to prevent overlapping builds." >&2
  exit 1
fi
lock_file=$(git rev-parse --git-path check-version.lock) || exit 1
exec 9>"$lock_file" || exit 1
if ! flock -n 9; then
  echo "Another version check is already running." >&2
  exit 1
fi

resolve_build_version "" || exit 1
API_URL=https://api.github.com/repos/clarson/amazon-linux-wsl

http_status() {
  local url=$1 status token
  if [ -n "${GH_TOKEN:-}" ]; then
    token=$GH_TOKEN
    if [[ "$token" == *$'\n'* || "$token" == *$'\r'* ]]; then
      echo "GH_TOKEN must not contain newline characters." >&2
      return 1
    fi
    token=${token//\\/\\\\}
    token=${token//\"/\\\"}
    status=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
      curl -sS --config - -o /dev/null -w '%{http_code}' "$url") || {
      echo "Cannot query GitHub: $url" >&2
      return 1
    }
  else
    status=$(curl -sS -o /dev/null -w '%{http_code}' "$url") || {
      echo "Cannot query GitHub: $url" >&2
      return 1
    }
  fi
  HTTP_STATUS=$status
}

http_status "$API_URL" || exit 1
if [ "$HTTP_STATUS" != 200 ]; then
  echo "Cannot access GitHub repository (HTTP $HTTP_STATUS)." >&2
  exit 1
fi

tags=("AL$BUILD_VERSION")
if [ "$BUILD_DISTRO" = AL2027 ]; then
  tags+=("AL$BUILD_VERSION-Preview")
fi
for tag in "${tags[@]}"; do
  http_status "$API_URL/releases/tags/$tag" || exit 1
  case "$HTTP_STATUS" in
    200)
      echo "$BUILD_DISTRO $BUILD_VERSION is already published as $tag."
      exit 0
      ;;
    404) ;;
    *) echo "Cannot check release $tag (HTTP $HTTP_STATUS)." >&2; exit 1 ;;
  esac
done

echo "New $BUILD_DISTRO image version: $BUILD_VERSION"
git pull --ff-only || exit 1

run_as_root() {
  if [ "$EUID" -eq 0 ]; then
    "$@"
  else
    sudo -n "$@"
  fi
}

run_as_root "$SCRIPT_DIR/build.sh" clean --distro "$BUILD_DISTRO" || exit 1
run_as_root "$SCRIPT_DIR/build-all.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1
"$SCRIPT_DIR/publish.sh" "$BUILD_VERSION" --distro "$BUILD_DISTRO" || exit 1
