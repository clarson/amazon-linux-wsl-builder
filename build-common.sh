#!/bin/bash

parse_build_args() {
  BUILD_DISTRO=AL2023
  POSITIONAL_ARGS=()
  local distro_set=false

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --distro)
        if [ "$distro_set" = true ] || [ "$#" -lt 2 ]; then
          echo "Specify --distro once, followed by AL2023 or AL2027." >&2
          return 1
        fi
        BUILD_DISTRO=$2
        distro_set=true
        shift 2
        ;;
      --*)
        echo "Unknown option: $1" >&2
        return 1
        ;;
      *)
        POSITIONAL_ARGS+=("$1")
        shift
        ;;
    esac
  done

  case "$BUILD_DISTRO" in
    AL2023) IMAGE_BASE=https://cdn.amazonlinux.com/al2023/os-images ;;
    AL2027) IMAGE_BASE=https://cdn-al2027.amazonlinux.com/os-images ;;
    *) echo "Invalid distro: $BUILD_DISTRO. Choose AL2023 or AL2027." >&2; return 1 ;;
  esac
}

release_tag() {
  RELEASE_TAG="AL$BUILD_VERSION"
  if [ "$BUILD_STATUS" = preview ]; then
    RELEASE_TAG="$RELEASE_TAG-Preview"
  fi
}

validate_requested_release() {
  if [ -n "$REQUESTED_RELEASE_TAG" ]; then
    release_tag
    if [ "$REQUESTED_RELEASE_TAG" != "$RELEASE_TAG" ]; then
      echo "Requested release $REQUESTED_RELEASE_TAG does not match image release $RELEASE_TAG." >&2
      return 1
    fi
  fi
}

resolve_build_version() {
  local requested=$1 latest original
  REQUESTED_RELEASE_TAG=
  if [ -z "$requested" ]; then
    latest=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$IMAGE_BASE/latest/") || {
      echo "Cannot determine the latest $BUILD_DISTRO image version." >&2
      return 1
    }
    latest=${latest%/}
    requested=${latest##*/}
  fi

  original=$requested
  if [[ "$requested" == AL* ]]; then
    REQUESTED_RELEASE_TAG=$requested
    requested=${requested#AL}
    if [[ "$requested" == *-Preview ]]; then
      if [ "$BUILD_DISTRO" != AL2027 ]; then
        echo "Invalid $BUILD_DISTRO image version or release tag: $original" >&2
        return 1
      fi
      requested=${requested%-Preview}
    fi
  fi
  if [[ ! "$requested" =~ ^${BUILD_DISTRO#AL}\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid $BUILD_DISTRO image version or release tag: $original" >&2
    return 1
  fi
  BUILD_VERSION=$requested
}

infer_build_distro() {
  local requested=${1:-} distro
  case "$requested" in
    2023.*|AL2023.*) distro=AL2023 ;;
    2027.*|AL2027.*) distro=AL2027 ;;
    *) echo "Cannot infer distro from image version or release tag: $requested" >&2; return 1 ;;
  esac
  parse_build_args --distro "$distro" || return 1
  resolve_build_version "$requested"
}

artifact_prefix() {
  if [ "$1" = preview ]; then
    ARTIFACT_PREFIX="$BUILD_DISTRO-Preview"
  else
    ARTIFACT_PREFIX=$BUILD_DISTRO
  fi
}

select_artifacts() {
  local status arch file metadata expected matches=0 selected_status=
  local metadata_path=./usr/lib/wsl/amazon-linux-build-info

  for status in stable preview; do
    [ "$BUILD_DISTRO" != AL2023 ] || [ "$status" = stable ] || continue
    artifact_prefix "$status"
    local valid=true
    for arch in x86_64 arm64; do
      file="$ARTIFACT_PREFIX-$arch.wsl"
      if [ ! -f "$file" ]; then
        valid=false
        continue
      fi
      if ! metadata=$(tar -xOzf "$file" "$metadata_path" 2>/dev/null); then
        # AL2023 artifacts created before build metadata was introduced remain publishable.
        if [ "$BUILD_DISTRO" = AL2023 ] && [ "$status" = stable ] &&
          tar -tzf "$file" >/dev/null 2>&1; then
          continue
        fi
        valid=false
        continue
      fi
      expected=$(printf 'DISTRO=%s\nVERSION=%s\nSTATUS=%s' "$BUILD_DISTRO" "$BUILD_VERSION" "$status")
      if [ "$metadata" != "$expected" ]; then
        valid=false
      fi
    done
    if [ "$valid" = true ]; then
      matches=$((matches + 1))
      selected_status=$status
    fi
  done

  if [ "$matches" -ne 1 ]; then
    echo "Expected one matching pair of $BUILD_DISTRO artifacts for $BUILD_VERSION; found $matches." >&2
    echo "Build both architectures for the same version and release status before publishing." >&2
    return 1
  fi
  BUILD_STATUS=$selected_status
  artifact_prefix "$BUILD_STATUS"
  validate_requested_release
}
