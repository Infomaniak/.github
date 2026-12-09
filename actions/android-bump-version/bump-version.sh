#!/usr/bin/env bash
#
# Reads (and optionally bumps) the `versionName` / `versionCode` declared in an
# Android `build.gradle.kts`.
#
# The versionCode is expected to be a Kotlin integer literal made of exactly 4
# underscore-separated groups: <major>_<minor>_<patch>_<build>, e.g.
# `1_34_004_01` (1.34.4, build 1) or `5_022_001_01` (5.22.1, build 1). Each app
# uses its own group widths: they are preserved when bumping (only the first,
# most significant, group may grow).
#
# Bump rules:
#   patch/minor/major: bump the matching versionName part, reset the build to 1
#   hotfix:            keep the versionName, increment the build
#   none:              read-only, only print the current values
# An explicit `--version x.y.z` replaces patch/minor/major bumping.
#
# The release tag is `<prefix><versionName>` for build 1, `<prefix><versionName>-<build>`
# otherwise (e.g. `2.0.4-2`, or `android-2.0.4-2` with `--tag-prefix android-`
# in a repository shared with iOS).
#
# Usage:
#   bump-version.sh --gradle-file app/build.gradle.kts --bump patch [--version 1.2.3] [--tag-prefix android-] [--write]
#
# Prints `key=value` lines (GITHUB_OUTPUT compatible) on stdout:
#   current-version-name, current-version-code, current-version-code-digits, current-tag,
#   version-name, version-code, version-code-digits, tag

set -euo pipefail

die() {
  echo "Error: $*" >&2
  exit 1
}

# Strips leading zeros so bash arithmetic doesn't read the value as octal.
to_int() {
  echo "$((10#$1))"
}

# Pads `value` with zeros to `width` digits. Fails if it doesn't fit, unless
# `allow_growth` is "true" (most significant group).
format_group() {
  local value=$1 width=$2 allow_growth=${3:-false}
  local formatted
  formatted=$(printf '%0*d' "$width" "$value")
  if [[ ${#formatted} -gt $width && "$allow_growth" != "true" ]]; then
    die "value $value does not fit in a $width-digit versionCode group"
  fi
  echo "$formatted"
}

validate_version_name() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version '$1' must be in x.y.z format"
}

validate_version_code() {
  [[ "$1" =~ ^[0-9]+_[0-9]+_[0-9]+_[0-9]+$ ]] \
    || die "versionCode '$1' must have 4 underscore-separated groups (<major>_<minor>_<patch>_<build>)"
}

# Fails if the versionCode doesn't encode the same major.minor.patch as the versionName.
check_consistency() {
  local name=$1 code=$2
  local -a parts groups
  IFS=. read -r -a parts <<< "$name"
  IFS=_ read -r -a groups <<< "$code"
  local i
  for i in 0 1 2; do
    if [[ $(to_int "${parts[$i]}") -ne $(to_int "${groups[$i]}") ]]; then
      die "versionName '$name' and versionCode '$code' are inconsistent"
    fi
  done
}

# Returns 0 if version a (x.y.z) is strictly greater than version b.
version_greater_than() {
  local -a a b
  IFS=. read -r -a a <<< "$1"
  IFS=. read -r -a b <<< "$2"
  local i
  for i in 0 1 2; do
    if [[ $(to_int "${a[$i]}") -gt $(to_int "${b[$i]}") ]]; then return 0; fi
    if [[ $(to_int "${a[$i]}") -lt $(to_int "${b[$i]}") ]]; then return 1; fi
  done
  return 1
}

# Builds a versionCode for `name` and `build` reusing the group widths of `template_code`.
build_version_code() {
  local name=$1 build=$2 template_code=$3
  local -a parts groups
  IFS=. read -r -a parts <<< "$name"
  IFS=_ read -r -a groups <<< "$template_code"
  local g0 g1 g2 g3
  g0=$(format_group "$(to_int "${parts[0]}")" "${#groups[0]}" true) || exit 1
  g1=$(format_group "$(to_int "${parts[1]}")" "${#groups[1]}") || exit 1
  g2=$(format_group "$(to_int "${parts[2]}")" "${#groups[2]}") || exit 1
  g3=$(format_group "$build" "${#groups[3]}") || exit 1
  echo "${g0}_${g1}_${g2}_${g3}"
}

# Prints "<new name> <new code>".
compute_next_version() {
  local name=$1 code=$2 bump=$3 explicit=${4:-}
  validate_version_name "$name"
  validate_version_code "$code"
  check_consistency "$name" "$code"

  local -a parts groups
  IFS=. read -r -a parts <<< "$name"
  IFS=_ read -r -a groups <<< "$code"
  local major minor patch build
  major=$(to_int "${parts[0]}") || exit 1
  minor=$(to_int "${parts[1]}") || exit 1
  patch=$(to_int "${parts[2]}") || exit 1
  build=$(to_int "${groups[3]}") || exit 1

  local new_name new_build=1
  if [[ -n "$explicit" ]]; then
    case "$bump" in
      hotfix) die "an explicit version cannot be combined with a hotfix bump" ;;
      none) die "an explicit version cannot be combined with bump=none" ;;
    esac
    validate_version_name "$explicit"
    version_greater_than "$explicit" "$name" \
      || die "explicit version $explicit must be greater than the current version $name"
    new_name=$explicit
  else
    case "$bump" in
      major) new_name="$((major + 1)).0.0" ;;
      minor) new_name="$major.$((minor + 1)).0" ;;
      patch) new_name="$major.$minor.$((patch + 1))" ;;
      hotfix)
        new_name=$name
        new_build=$((build + 1))
        ;;
      none)
        new_name=$name
        new_build=$build
        ;;
      *) die "unknown bump type '$bump' (expected patch, minor, major, hotfix or none)" ;;
    esac
  fi

  local new_code
  new_code=$(build_version_code "$new_name" "$new_build" "$code") || exit 1
  echo "$new_name $new_code"
}

validate_tag_prefix() {
  [[ "$1" =~ ^([A-Za-z][A-Za-z0-9._-]*)?$ ]] \
    || die "tag prefix '$1' must start with a letter and only contain letters, digits, '.', '_' or '-'"
}

release_tag() {
  local name=$1 code=$2 prefix=${3:-}
  local build
  build=$(to_int "${code##*_}") || exit 1
  if [[ $build -le 1 ]]; then
    echo "$prefix$name"
  else
    echo "$prefix$name-$build"
  fi
}

# Extracts the single `<key> = <value>` assignment (e.g. versionCode) from a Gradle file.
read_gradle_value() {
  local file=$1 key=$2 pattern=$3
  local matches
  matches=$(sed -nE "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*${pattern}[[:space:]]*(\/\/.*)?$/\1/p" "$file")
  [[ -n "$matches" ]] || die "could not find '$key' in $file"
  [[ $(wc -l <<< "$matches") -eq 1 ]] || die "found several '$key' assignments in $file"
  echo "$matches"
}

read_version_name() {
  read_gradle_value "$1" versionName '"([0-9]+\.[0-9]+\.[0-9]+)"'
}

read_version_code() {
  read_gradle_value "$1" versionCode '([0-9_]+)'
}

write_gradle_versions() {
  local file=$1 old_name=$2 old_code=$3 new_name=$4 new_code=$5
  local tmp
  tmp=$(mktemp)
  sed -E \
    -e "s/^([[:space:]]*versionCode[[:space:]]*=[[:space:]]*)$old_code([[:space:]]*(\/\/.*)?)$/\1$new_code\2/" \
    -e "s/^([[:space:]]*versionName[[:space:]]*=[[:space:]]*)\"${old_name//./\\.}\"([[:space:]]*(\/\/.*)?)$/\1\"$new_name\"\2/" \
    "$file" > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
  [[ "$(read_version_name "$file")" == "$new_name" ]] || die "failed to update versionName in $file"
  [[ "$(read_version_code "$file")" == "$new_code" ]] || die "failed to update versionCode in $file"
}

main() {
  local gradle_file="" bump="" explicit="" prefix="" write=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --gradle-file) gradle_file=${2:-}; shift 2 ;;
      --bump) bump=${2:-}; shift 2 ;;
      --version) explicit=${2:-}; shift 2 ;;
      --tag-prefix) prefix=${2:-}; shift 2 ;;
      --write) write=true; shift ;;
      *) die "unknown argument '$1'" ;;
    esac
  done
  [[ -n "$gradle_file" ]] || die "--gradle-file is required"
  [[ -f "$gradle_file" ]] || die "gradle file '$gradle_file' not found"
  [[ -n "$bump" ]] || die "--bump is required"
  validate_tag_prefix "$prefix"

  local name code next new_name new_code
  name=$(read_version_name "$gradle_file") || exit 1
  code=$(read_version_code "$gradle_file") || exit 1
  next=$(compute_next_version "$name" "$code" "$bump" "$explicit") || exit 1
  new_name=${next% *}
  new_code=${next#* }

  if [[ "$write" == "true" && "$bump" != "none" ]]; then
    write_gradle_versions "$gradle_file" "$name" "$code" "$new_name" "$new_code"
  fi

  echo "current-version-name=$name"
  echo "current-version-code=$code"
  echo "current-version-code-digits=${code//_/}"
  echo "current-tag=$(release_tag "$name" "$code" "$prefix")"
  echo "version-name=$new_name"
  echo "version-code=$new_code"
  echo "version-code-digits=${new_code//_/}"
  echo "tag=$(release_tag "$new_name" "$new_code" "$prefix")"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
