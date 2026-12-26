#!/bin/bash

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$SCRIPT_DIR/build-common.sh"
parse_release_args "$@" || exit 1
if [ "${#POSITIONAL_ARGS[@]}" -gt 1 ]; then
  echo "Usage: $0 [version] [--distro AL2023|AL2027] [--revision number]" >&2
  exit 1
fi
if [ "$RELEASE_REVISION" = auto ]; then
  echo "A numeric revision is required to generate distribution metadata." >&2
  exit 1
fi
resolve_build_version "${POSITIONAL_ARGS[0]:-}" || exit 1
select_artifacts || exit 1

BINARY_ARM_HASH=$(sha256sum -b "$ARTIFACT_PREFIX-arm64.wsl") || exit 1
BINARY_ARM_HASH=${BINARY_ARM_HASH%% *}
BINARY_X86_HASH=$(sha256sum -b "$ARTIFACT_PREFIX-x86_64.wsl") || exit 1
BINARY_X86_HASH=${BINARY_X86_HASH%% *}
release_tag
FRIENDLY_NAME="AmazonLinux ${BUILD_DISTRO#AL}"
if [ "$BUILD_STATUS" = preview ]; then
  FRIENDLY_NAME="$FRIENDLY_NAME Preview"
fi

echo "Creating DistributionInfo.json for $ARTIFACT_PREFIX ($BUILD_VERSION)"
cat << EOM > DistributionInfo.json
{
    "ModernDistributions": {
        "AmazonLinux": [
            {
                "Name": "$ARTIFACT_PREFIX",
                "FriendlyName": "$FRIENDLY_NAME",
                "Default": true,
                "Amd64Url": {
                    "Url": "https://github.com/clarson/amazon-linux-wsl/releases/download/$RELEASE_TAG/$ARTIFACT_PREFIX-x86_64.wsl",
                    "Sha256": "$BINARY_X86_HASH"
                },
                "Arm64Url": {
                    "Url": "https://github.com/clarson/amazon-linux-wsl/releases/download/$RELEASE_TAG/$ARTIFACT_PREFIX-arm64.wsl",
                    "Sha256": "$BINARY_ARM_HASH"
                }
            }
        ]
    }
}
EOM
