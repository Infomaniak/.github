#!/usr/bin/env bash
#
# Play Store changelog helpers for the Android release workflows.
#
# Changelogs live in fastlane metadata, one file per locale:
#   <metadata-dir>/<locale>/changelogs/<versionCode>.txt
# Following the release handbook, the file is named after the versionCode
# literal of build.gradle.kts (e.g. `1_34_005_01.txt`), but its digits-only form
# (`13400501.txt`) is accepted too: a file matches when its name, underscores
# removed, equals the versionCode digits.
#
# Usage:
#   changelog.sh check --metadata-dir DIR --version-code CODE [--locales "en-US fr"]
#     Prints `<locale>=<path>` for every locale. Fails (exit 1) listing the
#     expected paths if a locale has no changelog, exit 2 if DIR doesn't exist.
#
#   changelog.sh announcement --app-name NAME --version VERSION --release-url URL
#                             [--emoji EMOJI] [--changelog-file FILE]
#     Prints the KChat internal testing release announcement, followed by the
#     changelog content as a markdown list when a changelog file is given.

set -euo pipefail

die() {
  echo "error: $*" >&2
  exit 1
}

# find_changelog <changelogs dir> <versionCode (with or without underscores)>
find_changelog() {
  local dir=$1 digits=${2//_/} file name
  for file in "$dir"/*.txt; do
    [ -f "$file" ] || continue
    name=$(basename "$file" .txt)
    if [ "${name//_/}" = "$digits" ]; then
      echo "$file"
      return 0
    fi
  done
  return 1
}

check_changelogs() {
  local metadata_dir=$1 version_code=$2 locales=$3 locale file missing=0
  if [ ! -d "$metadata_dir" ]; then
    echo "error: metadata directory '$metadata_dir' doesn't exist" >&2
    return 2
  fi
  for locale in $locales; do
    if file=$(find_changelog "$metadata_dir/$locale/changelogs" "$version_code"); then
      echo "$locale=$file"
    else
      echo "error: missing $locale changelog for versionCode $version_code: expected '$metadata_dir/$locale/changelogs/$version_code.txt' (or '${version_code//_/}.txt')" >&2
      missing=1
    fi
  done
  return "$missing"
}

# Prints the non-empty lines of a changelog as a markdown list.
changelog_list() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line=$(printf '%s' "$line" | sed -E 's/^[[:space:]]*([-*•][[:space:]]*)?//; s/[[:space:]]+$//')
    if [ -n "$line" ]; then
      printf -- '- %s\n' "$line"
    fi
  done < "$1"
}

announcement() {
  local app_name=$1 emoji=$2 version=$3 release_url=$4 changelog_file=$5
  printf '#### :android: %s%s\n' "${emoji:+$emoji }" "$app_name"
  printf '##### :hammer_and_wrench: Version %s available on Internal testing\n' "$version"
  printf ':github: [See changelog](%s)\n' "$release_url"
  if [ -n "$changelog_file" ] && [ -f "$changelog_file" ]; then
    printf '\n'
    changelog_list "$changelog_file"
  fi
}

main() {
  local command=${1:-} metadata_dir="" version_code="" locales="en-US fr"
  local app_name="" emoji="" version="" release_url="" changelog_file=""
  if [ $# -gt 0 ]; then
    shift
  fi
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "missing value for $1"
    case "$1" in
      --metadata-dir) metadata_dir=$2 ;;
      --version-code) version_code=$2 ;;
      --locales) locales=$2 ;;
      --app-name) app_name=$2 ;;
      --emoji) emoji=$2 ;;
      --version) version=$2 ;;
      --release-url) release_url=$2 ;;
      --changelog-file) changelog_file=$2 ;;
      *) die "unknown argument $1" ;;
    esac
    shift 2
  done
  case "$command" in
    check)
      [ -n "$metadata_dir" ] && [ -n "$version_code" ] || die "check requires --metadata-dir and --version-code"
      check_changelogs "$metadata_dir" "$version_code" "$locales"
      ;;
    announcement)
      [ -n "$app_name" ] && [ -n "$version" ] && [ -n "$release_url" ] \
        || die "announcement requires --app-name, --version and --release-url"
      announcement "$app_name" "$emoji" "$version" "$release_url" "$changelog_file"
      ;;
    *) die "usage: changelog.sh check|announcement [options]" ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
