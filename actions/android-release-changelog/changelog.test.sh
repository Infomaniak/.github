#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$SCRIPT_DIR/changelog.sh"

fail_test() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_equal() {
  [[ "$2" == "$1" ]] || fail_test "$3 (expected '$1', got '$2')"
}

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
metadata="$tmp_dir/fastlane/metadata/android"
mkdir -p "$metadata/en-US/changelogs" "$metadata/fr/changelogs" "$metadata/de/changelogs"

# Handbook naming (underscores) in en-US, digits-only in fr
printf -- '- Fixed a crash\n\n* New widget  \n•Faster sync\nPlain line' > "$metadata/en-US/changelogs/1_34_005_01.txt"
echo "- Correction d'un crash" > "$metadata/fr/changelogs/13400501.txt"
echo "- Old" > "$metadata/en-US/changelogs/1_34_004_01.txt"

output=$("$SCRIPT" check --metadata-dir "$metadata" --version-code 1_34_005_01)
assert_equal "en-US=$metadata/en-US/changelogs/1_34_005_01.txt
fr=$metadata/fr/changelogs/13400501.txt" "$output" "both naming formats are accepted"

output=$("$SCRIPT" check --metadata-dir "$metadata" --version-code 13400501 --locales en-US)
assert_equal "en-US=$metadata/en-US/changelogs/1_34_005_01.txt" "$output" "digits versionCode matches the underscore file"

if errors=$("$SCRIPT" check --metadata-dir "$metadata" --version-code 1_34_005_01 --locales "en-US fr de" 2>&1 >/dev/null); then
  fail_test "missing locale must fail"
fi
[[ "$errors" == *"missing de changelog for versionCode 1_34_005_01: expected '$metadata/de/changelogs/1_34_005_01.txt' (or '13400501.txt')"* ]] \
  || fail_test "error must give the expected path (got '$errors')"

if "$SCRIPT" check --metadata-dir "$metadata" --version-code 1_34_006_01 >/dev/null 2>&1; then
  fail_test "missing changelog must fail"
fi

set +e
"$SCRIPT" check --metadata-dir "$tmp_dir/nope" --version-code 1_34_005_01 >/dev/null 2>&1
status=$?
set -e
assert_equal 2 "$status" "missing metadata dir exit code"

output=$("$SCRIPT" announcement --app-name "Infomaniak Mail" --emoji :ikmail: --version 1.18.1 \
  --release-url https://github.com/Infomaniak/android-kMail/releases/tag/1.18.1 \
  --changelog-file "$metadata/en-US/changelogs/1_34_005_01.txt")
assert_equal "#### :android: :ikmail: Infomaniak Mail
##### :hammer_and_wrench: Version 1.18.1 available on Internal testing
:github: [See changelog](https://github.com/Infomaniak/android-kMail/releases/tag/1.18.1)

- Fixed a crash
- New widget
- Faster sync
- Plain line" "$output" "internal announcement"

output=$("$SCRIPT" announcement --app-name kDrive --version 5.22.2 \
  --release-url https://github.com/Infomaniak/android-kDrive/releases/tag/5.22.2)
assert_equal "#### :android: kDrive
##### :hammer_and_wrench: Version 5.22.2 available on Internal testing
:github: [See changelog](https://github.com/Infomaniak/android-kDrive/releases/tag/5.22.2)" "$output" "announcement without emoji nor changelog"

if "$SCRIPT" announcement --app-name kDrive --version 1.0.0 >/dev/null 2>&1; then
  fail_test "announcement without --release-url must fail"
fi

echo "All changelog tests passed"
