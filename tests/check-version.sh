#!/bin/bash

set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d -t amazon-linux-version-test.XXXXXX)
trap 'rm -rf "$TEST_DIR"' EXIT
export TEST_DIR
mkdir -p "$TEST_DIR/bin" "$TEST_DIR/repo/.git"
cp "$REPO/check-version.sh" "$REPO/build-common.sh" "$TEST_DIR/repo/"

cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/bin/bash
url=${!#}
printf '%s\n' "$url" >> "$TEST_DIR/urls.log"
if [[ "$url" = https://api.github.com/* ]]; then
  if [ "${2:-}" = --config ] && [ "${3:-}" = - ]; then
    IFS= read -r config
    [ "$config" = "header = \"Authorization: Bearer ${EXPECTED_TOKEN:-}\"" ] || {
      echo "Incorrect GitHub authorization configuration" >&2
      exit 1
    }
    printf 'authenticated\n' >> "$TEST_DIR/auth.log"
  else
    printf 'anonymous\n' >> "$TEST_DIR/auth.log"
  fi
elif [[ " $* " = *" --config "* ]]; then
  echo "Authorization configuration sent to a non-GitHub URL" >&2
  exit 1
fi
if [[ "$url" = https://api.github.com/* ]] && [ "${API_FAIL:-false}" = true ]; then
  exit 1
fi
case "$url" in
  */os-images/latest/)
    if [ "${CDN_FAIL:-false}" = true ]; then
      exit 1
    fi
    printf 'https://example.test/os-images/%s/' "$MOCK_VERSION"
    ;;
  https://api.github.com/repos/clarson/amazon-linux-wsl)
    printf '%s' "${REPO_STATUS:-200}"
    ;;
  */releases/tags/*-Preview)
    printf '%s' "${PREVIEW_STATUS:-404}"
    ;;
  */releases/tags/*)
    printf '%s' "${STABLE_STATUS:-404}"
    ;;
  *) echo "Unexpected URL: $url" >&2; exit 1 ;;
esac
EOF
cat > "$TEST_DIR/bin/git" <<'EOF'
#!/bin/bash
case "$*" in
  "rev-parse --git-path check-version.lock")
    printf '%s\n' "$TEST_DIR/repo/.git/check-version.lock"
    ;;
  "pull --ff-only")
    printf 'git pull --ff-only\n' >> "$TEST_DIR/actions.log"
    if [ "${PULL_FAIL:-false}" = true ]; then
      echo "simulated pull failure" >&2
      exit 1
    fi
    ;;
  *) echo "Unexpected git arguments: $*" >&2; exit 1 ;;
esac
EOF
cat > "$TEST_DIR/bin/sudo" <<'EOF'
#!/bin/bash
[ "$1" = -n ] || exit 1
shift
exec "$@"
EOF
for script in build.sh build-all.sh publish.sh; do
  cat > "$TEST_DIR/repo/$script" <<'EOF'
#!/bin/bash
printf '%s' "${0##*/}" >> "$TEST_DIR/actions.log"
printf ' %s' "$@" >> "$TEST_DIR/actions.log"
printf '\n' >> "$TEST_DIR/actions.log"
if [ "${FAIL_STEP:-}" = "${0##*/}" ]; then
  echo "simulated $FAIL_STEP failure" >&2
  exit 1
fi
EOF
done
chmod +x "$TEST_DIR/bin/"* "$TEST_DIR/repo/"*.sh
export PATH="$TEST_DIR/bin:$PATH"

reset_mocks() {
  : > "$TEST_DIR/actions.log"
  : > "$TEST_DIR/urls.log"
  : > "$TEST_DIR/auth.log"
  unset API_FAIL CDN_FAIL REPO_STATUS PREVIEW_STATUS STABLE_STATUS PULL_FAIL FAIL_STEP GH_TOKEN EXPECTED_TOKEN
}

expect_failure() {
  local expected=$1
  shift
  if "$@" > "$TEST_DIR/output.log" 2>&1; then
    echo "Expected failure: $*" >&2
    exit 1
  fi
  if ! grep -Fq "$expected" "$TEST_DIR/output.log"; then
    cat "$TEST_DIR/output.log" >&2
    echo "Expected error containing: $expected" >&2
    exit 1
  fi
}

CHECK="$TEST_DIR/repo/check-version.sh"
reset_mocks
export MOCK_VERSION=2023.12.20261219.0 STABLE_STATUS=200
bash "$CHECK"
test ! -s "$TEST_DIR/actions.log"
grep -Fq '/releases/tags/AL2023.12.20261219.0' "$TEST_DIR/urls.log"
test "$(cat "$TEST_DIR/auth.log")" = "$(printf 'anonymous\nanonymous')"

reset_mocks
export MOCK_VERSION=2027.0.20261218.3 PREVIEW_STATUS=200
export GH_TOKEN=test_token EXPECTED_TOKEN=test_token
bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"
test "$(cat "$TEST_DIR/auth.log")" = "$(printf 'authenticated\nauthenticated\nauthenticated')"

reset_mocks
export MOCK_VERSION=2027.0.20261218.3 PREVIEW_STATUS=200
bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"
grep -Fq '/releases/tags/AL2027.0.20261218.3-Preview' "$TEST_DIR/urls.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 STABLE_STATUS=200
bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"
if grep -Fq -- '-Preview' "$TEST_DIR/urls.log"; then
  echo "A stable release should stop the check before looking for a preview" >&2
  exit 1
fi

reset_mocks
export MOCK_VERSION=2027.0.20261219.3
bash "$CHECK" --distro AL2027
cat > "$TEST_DIR/expected.log" <<'EOF'
git pull --ff-only
build.sh clean --distro AL2027
build-all.sh 2027.0.20261219.3 --distro AL2027
publish.sh 2027.0.20261219.3 --distro AL2027
EOF
cmp "$TEST_DIR/expected.log" "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2023.12.20261220.0
bash "$CHECK" AL2023
cat > "$TEST_DIR/expected.log" <<'EOF'
git pull --ff-only
build.sh clean --distro AL2023
build-all.sh 2023.12.20261220.0 --distro AL2023
publish.sh 2023.12.20261220.0 --distro AL2023
EOF
cmp "$TEST_DIR/expected.log" "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 STABLE_STATUS=403
expect_failure "Cannot check release" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 REPO_STATUS=404
expect_failure "Cannot access GitHub repository" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 REPO_STATUS=403
export GH_TOKEN=test_token EXPECTED_TOKEN=test_token
expect_failure "Cannot access GitHub repository (HTTP 403)" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"
test "$(cat "$TEST_DIR/auth.log")" = authenticated

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 GH_TOKEN=$'invalid\ntoken'
expect_failure "GH_TOKEN must not contain newline characters" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"
test ! -s "$TEST_DIR/auth.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 API_FAIL=true
expect_failure "Cannot query GitHub" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 CDN_FAIL=true
expect_failure "Cannot determine the latest AL2027 image version" bash "$CHECK" AL2027
test ! -s "$TEST_DIR/actions.log"

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 PULL_FAIL=true
expect_failure "simulated pull failure" bash "$CHECK" AL2027
test "$(cat "$TEST_DIR/actions.log")" = 'git pull --ff-only'

reset_mocks
export MOCK_VERSION=2027.0.20261219.3 FAIL_STEP=build-all.sh
expect_failure "simulated build-all.sh failure" bash "$CHECK" AL2027
if grep -Fq 'publish.sh' "$TEST_DIR/actions.log"; then
  echo "A failed build must not publish a release" >&2
  exit 1
fi

reset_mocks
export MOCK_VERSION=2027.0.20261219.3
expect_failure "Invalid distro" bash "$CHECK" AL2029
test ! -s "$TEST_DIR/actions.log"

exec 8>"$TEST_DIR/repo/.git/check-version.lock"
flock -n 8
expect_failure "Another version check is already running" bash "$CHECK" AL2027
flock -u 8
exec 8>&-

echo "Version check tests passed"
