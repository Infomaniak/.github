#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bump-version.sh"

fail_test() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_equal() {
  local expected=$1
  local actual=$2
  local description=$3
  [[ "$actual" == "$expected" ]] \
    || fail_test "$description (expected '$expected', got '$actual')"
}

assert_fails() {
  local description=$1
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    fail_test "$description"
  fi
}

# assert_next <name> <code> <bump> <explicit> <expected name> <expected code> <expected tag>
assert_next() {
  local name=$1 code=$2 bump=$3 explicit=$4 expected_name=$5 expected_code=$6 expected_tag=$7
  local label="$name ($code) bump=$bump${explicit:+ version=$explicit}"
  local next
  next=$(compute_next_version "$name" "$code" "$bump" "$explicit")
  assert_equal "$expected_name $expected_code" "$next" "$label"
  assert_equal "$expected_tag" "$(release_tag "${next% *}" "${next#* }")" "$label tag"
}

# kMail: 1_34_004_01
assert_next 1.34.4 1_34_004_01 patch "" 1.34.5 1_34_005_01 1.34.5
assert_next 1.34.4 1_34_004_01 minor "" 1.35.0 1_35_000_01 1.35.0
assert_next 1.34.4 1_34_004_01 major "" 2.0.0 2_00_000_01 2.0.0
assert_next 1.34.4 1_34_004_01 hotfix "" 1.34.4 1_34_004_02 1.34.4-2
assert_next 1.34.4 1_34_004_01 patch 1.40.0 1.40.0 1_40_000_01 1.40.0

# kDrive: 5_022_001_01
assert_next 5.22.1 5_022_001_01 patch "" 5.22.2 5_022_002_01 5.22.2
assert_next 5.22.1 5_022_001_01 minor "" 5.23.0 5_023_000_01 5.23.0
assert_next 5.22.1 5_022_001_01 major "" 6.0.0 6_000_000_01 6.0.0
assert_next 5.22.1 5_022_001_01 hotfix "" 5.22.1 5_022_001_02 5.22.1-2

# SwissTransfer: 2_01_000_02 (build already at 2)
assert_next 2.1.0 2_01_000_02 patch "" 2.1.1 2_01_001_01 2.1.1
assert_next 2.1.0 2_01_000_02 minor "" 2.2.0 2_02_000_01 2.2.0
assert_next 2.1.0 2_01_000_02 hotfix "" 2.1.0 2_01_000_03 2.1.0-3
assert_next 2.1.0 2_01_000_02 none "" 2.1.0 2_01_000_02 2.1.0-2

# Euria: 1_004_005_01
assert_next 1.4.5 1_004_005_01 patch "" 1.4.6 1_004_006_01 1.4.6
assert_next 1.4.5 1_004_005_01 minor "" 1.5.0 1_005_000_01 1.5.0
assert_next 1.4.5 1_004_005_01 hotfix "" 1.4.5 1_004_005_02 1.4.5-2

# Authenticator: 2_00_005_01
assert_next 2.0.5 2_00_005_01 patch "" 2.0.6 2_00_006_01 2.0.6
assert_next 2.0.5 2_00_005_01 major "" 3.0.0 3_00_000_01 3.0.0
assert_next 2.0.5 2_00_005_01 hotfix "" 2.0.5 2_00_005_02 2.0.5-2
assert_next 2.0.5 2_00_005_01 none "" 2.0.5 2_00_005_01 2.0.5

# Tag prefix (repository shared with iOS)
assert_equal android-2.0.6 "$(release_tag 2.0.6 2_00_006_01 android-)" "prefixed tag"
assert_equal android-2.0.5-2 "$(release_tag 2.0.5 2_00_005_02 android-)" "prefixed hotfix tag"
assert_fails "tag prefix starting with a digit" validate_tag_prefix 1-
assert_fails "tag prefix with a slash" validate_tag_prefix android/

# Edge cases
assert_next 9.99.999 9_99_999_01 major "" 10.0.0 10_00_000_01 10.0.0
assert_fails "minor overflowing its group width" compute_next_version 1.99.0 1_99_000_01 minor
assert_fails "patch overflowing its group width" compute_next_version 2.0.99 2_00_99_01 patch
assert_fails "build overflowing its group width" compute_next_version 2.0.5 2_00_005_99 hotfix
assert_fails "inconsistent versionName/versionCode" compute_next_version 1.34.4 1_34_005_01 patch
assert_fails "versionCode without 4 groups" compute_next_version 1.34.4 1_34_004 patch
assert_fails "explicit version not greater than current" compute_next_version 1.34.4 1_34_004_01 patch 1.34.4
assert_fails "explicit version combined with hotfix" compute_next_version 1.34.4 1_34_004_01 hotfix 1.35.0
assert_fails "invalid explicit version" compute_next_version 1.34.4 1_34_004_01 patch 1.35
assert_fails "unknown bump" compute_next_version 1.34.4 1_34_004_01 build

# End-to-end on a build.gradle.kts-like file (SwissTransfer-like layout with a non-defaultConfig versionCode)
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
gradle_file="$tmp_dir/build.gradle.kts"
cat > "$gradle_file" <<'EOF'
android {
    defaultConfig {
        applicationId = "com.infomaniak.mail"
        versionCode = 1_34_004_01
        versionName = "1.34.4" // Comment kept
    }
    androidComponents.onVariants { variant ->
        variant.outputs.forEach { output -> output.versionCode = 1 }
    }
}
EOF

output=$("$SCRIPT_DIR/bump-version.sh" --gradle-file "$gradle_file" --bump hotfix)
assert_equal "current-version-name=1.34.4
current-version-code=1_34_004_01
current-version-code-digits=13400401
current-tag=1.34.4
version-name=1.34.4
version-code=1_34_004_02
version-code-digits=13400402
tag=1.34.4-2" "$output" "CLI output"
grep -q 'versionCode = 1_34_004_01' "$gradle_file" || fail_test "file must be untouched without --write"

"$SCRIPT_DIR/bump-version.sh" --gradle-file "$gradle_file" --bump minor --write >/dev/null
grep -q '^        versionCode = 1_35_000_01$' "$gradle_file" || fail_test "versionCode must be updated with --write"
grep -q '^        versionName = "1.35.0" // Comment kept$' "$gradle_file" || fail_test "versionName must be updated with --write"
grep -q 'output.versionCode = 1 }' "$gradle_file" || fail_test "unrelated versionCode must be untouched"

output=$("$SCRIPT_DIR/bump-version.sh" --gradle-file "$gradle_file" --bump hotfix --tag-prefix android-)
assert_equal "current-tag=android-1.35.0 tag=android-1.35.0-2" \
  "$(grep -E '^(current-)?tag=' <<< "$output" | tr '\n' ' ' | sed 's/ $//')" "CLI output with tag prefix"
assert_fails "invalid tag prefix" "$SCRIPT_DIR/bump-version.sh" --gradle-file "$gradle_file" --bump patch --tag-prefix 'a b'

printf 'versionCode = 1_00_000_01\nversionCode = 1_00_000_02\nversionName = "1.0.0"\n' > "$gradle_file"
assert_fails "several versionCode assignments" "$SCRIPT_DIR/bump-version.sh" --gradle-file "$gradle_file" --bump patch

echo "All bump-version tests passed"
