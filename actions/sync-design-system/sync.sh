#!/usr/bin/env bash

set -euo pipefail

readonly BRANCH_PREFIX='design-system/'

readonly IOS_DESIGN_SYSTEM_REPOSITORY='Infomaniak/ios-design-system'
readonly IOS_PACKAGE_IDENTITY='ios-design-system'
readonly IOS_SYMBOLS_MODULE='ESDSSymbols'
readonly IOS_SYMBOLS_SWIFT_FILE='Sources/ESDSSymbols/ESDSSymbols.swift'
readonly IOS_SYMBOLSET_PATTERN='^Sources/ESDSSymbols/Symbols\.xcassets/([^/]+)\.symbolset/'
# Generated token files: their changes are compared token by token rather than as module changes.
readonly IOS_TOKEN_SOURCE_PATTERN='^Sources/(ESDSPrimitives/(PrimitiveToken[^/]*\.swift|Colors\.xcassets/.*)|ESDSFoundation/(ESDSTheme\.swift|Tokens/[^/]+\.swift|Helper/Dummy\+[^/]+\.swift)|Products/[^/]+/[^/]+\+[^/]+\.swift)$'
# Modules every product module depends on: they matter as soon as the app imports one of them.
readonly IOS_SHARED_MODULES='ESDSFoundation ESDSPrimitives'

readonly ANDROID_DESIGN_SYSTEM_REPOSITORY='Infomaniak/android-design-system'
readonly ANDROID_GROUP='com.infomaniak.designsystem'
readonly ANDROID_ICONS_MODULE='Icons'
readonly ANDROID_ICON_PATTERN='^Icons/src/commonMain/kotlin/com/infomaniak/designsystem/icons/(imagevector/[^/]+|symbols)/([A-Z][A-Za-z0-9]*)\.kt$'
# Generated token files: their changes are compared token by token rather than as module changes.
readonly ANDROID_TOKEN_SOURCE_PATTERN='^(PrimitiveTokens/src/.*\.kt|Foundation/src/.*/core/(tokens|defaultvalues)/.*\.kt|Theme[^/]*/src/.*(Tokens|ColorScheme|Theme|/internal/Intermediate[^/]*)\.kt)$'
# Modules every theme module depends on: they matter as soon as the app depends on one of them.
readonly ANDROID_SHARED_MODULES='Foundation PrimitiveTokens'

readonly MAX_LISTED_REASONS=50

usage() {
  cat <<'EOF'
Usage:
  sync.sh --platform ios|android --repository OWNER/REPO [options]

Opens a pull request updating the Infomaniak design system dependency of the app checked out in the
current directory, only when the latest design system version changes something the app uses: an
icon or a token it references, or the code of a module it imports (iOS) or depends on (Android).
A changed token is followed through the tokens referencing it, so a primitive change counts for
every token built on it.

Options:
  --version-file PATH  iOS: Package.swift declaring ios-design-system (default: Tuist/Package.swift),
                       its Package.resolved must sit next to it.
                       Android: version catalog (default: gradle/libs.versions.toml).
  --version-key KEY    Android only: version catalog entry of the design system (default: designsystem).
  --base-branch NAME   Branch the pull request targets (default: the repository's default branch).
  --dry-run            Print the decision and the update without pushing anything.

Required commands: git, gh, jq, awk, sort, base64, mktemp, comm and sha256sum or shasum
GH_TOKEN must grant contents: write and pull-requests: write access to the repository.
EOF
}

fail() {
  echo "sync-design-system: $*" >&2
  exit 1
}

log() {
  echo "sync-design-system: $*"
}

summary() {
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    echo "$*" >>"$GITHUB_STEP_SUMMARY"
  fi
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "required command not found: $1"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

latest_stable_tag() {
  local design_system_directory=$1

  git -C "$design_system_directory" tag --list \
    | { grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' || true; } \
    | sort -V \
    | tail -n 1
}

# Succeeds when a file of the app matching the pathspec and the first extended regex also matches the
# second one.
files_match() {
  local pathspec=$1
  local file_pattern=$2
  local pattern=$3
  local files=()
  local file

  while IFS= read -r file; do
    files+=("$file")
  done < <(git grep -lE "$file_pattern" -- "$pathspec" || true)

  ((${#files[@]} > 0)) || return 1
  git grep -qE "$pattern" -- "${files[@]}"
}

# Prints the names read on stdin that the app's files matching the pathspec and the extended regex
# reference as whole words.
names_in_files() {
  local pathspec=$1
  local file_pattern=$2
  local names_file files=() file

  names_file=$(mktemp)
  { grep . || true; } >"$names_file"
  while IFS= read -r file; do
    files+=("$file")
  done < <(git grep -lE "$file_pattern" -- "$pathspec" || true)

  if [[ -s "$names_file" ]] && ((${#files[@]} > 0)); then
    { git grep -ohwF -f "$names_file" -- "${files[@]}" || true; } | sort -u
  fi
  rm -f "$names_file"
}

# Fetches the missing blobs of a partial clone in one request rather than one at a time.
prefetch_blobs() {
  local directory=$1
  local ref=$2
  shift 2
  local missing

  missing=$(comm -23 \
    <(git -C "$directory" ls-tree -r "$ref" -- "$@" | awk '$2 == "blob" { print $3 }' | sort -u) \
    <(git -C "$directory" cat-file --batch-all-objects --batch-check='%(objectname)' 2>/dev/null | sort -u))
  [[ -z "$missing" ]] && return 0

  xargs git -C "$directory" -c fetch.negotiationAlgorithm=noop fetch --quiet --no-tags \
    --no-write-fetch-head --recurse-submodules=no --filter=blob:none origin <<<"$missing"
}

# Prints "token <Module> <name>" for every name declared on a changed line of the token sources
# (`name: value`, `name = value`, `let name = value`…, or a declaration referencing a changed
# colorset), then for every name declared on a line of the new version whose value references one of
# them, until no new name appears: a
# primitive change reaches every token built on it. Only names of shared modules are followed across
# modules, so that a token of a theme doesn't taint the token of the same name of another theme.
token_changes() {
  local platform=$1
  local design_system_directory=$2
  local from=$3
  local to=$4
  local sources=$5
  local shared_modules=$6
  local changed_files=() files=() file

  while IFS= read -r file; do
    changed_files+=("$file")
  done < <(git -C "$design_system_directory" diff --name-only "$from" "$to" | { grep -E "$sources" || true; })
  ((${#changed_files[@]} > 0)) || return 0

  while IFS= read -r file; do
    files+=("$file")
  done < <(git -C "$design_system_directory" ls-tree -r --name-only "$to" | { grep -E "$sources" || true; })

  prefetch_blobs "$design_system_directory" "$from" "${changed_files[@]}"
  prefetch_blobs "$design_system_directory" "$to" "${changed_files[@]}" "${files[@]}"

  awk -v platform="$platform" -v shared=" $shared_modules " -v prefix="$to:" '
    function module_of(path) {
      if (platform == "ios") {
        if (match(path, /^Sources\/Products\/[^\/]+/)) return substr(path, 18, RLENGTH - 17)
        if (match(path, /^Sources\/[^\/]+/)) return substr(path, 9, RLENGTH - 8)
        return ""
      }
      return substr(path, 1, index(path, "/") - 1)
    }

    # Sets NAME and VALUE from a `name: value` or `name = value` line, after declaration keywords.
    function declaration(line) {
      sub(/^[ \t]+/, "", line)
      while (match(line, /^(public|internal|private|fileprivate|static|const|override|let|var|val)[ \t]+/))
        line = substr(line, RLENGTH + 1)
      if (!match(line, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*[:=]/)) return 0
      NAME = substr(line, 1, RLENGTH - 1)
      sub(/[ \t]+$/, "", NAME)
      VALUE = substr(line, RLENGTH + 1)
      return VALUE !~ /^[:=]/
    }

    function add(module, name) {
      if ((module, name) in changed) return
      changed[module, name] = 1
      if (index(shared, " " module " ")) shared_changed[name] = 1
      added = 1
    }

    FNR == 1 { input++ }

    input == 1 && /^diff --git / { header = 1; next }
    input == 1 && /^@@/ { header = 0; next }
    input == 1 && header {
      if (/^(---|\+\+\+) [ab]\//) {
        path = substr($0, 7)
        if (match(path, /[^\/]+\.colorset\//)) {
          name = substr(path, RSTART, RLENGTH - 10)
          asset_changed[module_of(path), name] = 1
        }
      }
      next
    }
    input == 1 {
      if (/^[-+]/ && path !~ /\.colorset\// && declaration(substr($0, 2))) add(module_of(path), NAME)
      next
    }

    input == 2 {
      line = substr($0, length(prefix) + 1)
      separator = index(line, ":")
      if (declaration(substr(line, separator + 1))) {
        count++
        line_module[count] = module_of(substr(line, 1, separator - 1))
        line_name[count] = NAME
        line_value[count] = VALUE
        for (asset in asset_changed) {
          split(asset, parts, SUBSEP)
          if (line_module[count] == parts[1] && index(VALUE, "\"" parts[2] "\"")) {
            add(line_module[count], NAME)
            break
          }
        }
      }
    }

    END {
      do {
        added = 0
        for (i = 1; i <= count; i++) {
          if ((line_module[i], line_name[i]) in changed) continue
          words = split(line_value[i], word, /[^A-Za-z0-9_]+/)
          for (j = 1; j <= words; j++) {
            if (word[j] != "" && ((line_module[i], word[j]) in changed || word[j] in shared_changed)) {
              add(line_module[i], line_name[i])
              break
            }
          }
        }
      } while (added)

      for (key in changed) {
        split(key, parts, SUBSEP)
        print "token " parts[1] " " parts[2]
      }
    }
  ' <(git -C "$design_system_directory" diff -U0 --no-color --no-ext-diff "$from" "$to" -- "${changed_files[@]}") \
    <(if ((${#files[@]} > 0)); then git -C "$design_system_directory" grep -I --no-color -e '' "$to" -- "${files[@]}"; fi)
}

is_version_greater() {
  local candidate=$1
  local reference=$2

  [[ "$candidate" != "$reference" ]] \
    && [[ "$(printf '%s\n%s\n' "$candidate" "$reference" | sort -V | tail -n 1)" == "$candidate" ]]
}

# Only branches this action creates for an older version, never other branches sharing the prefix.
is_superseded_branch() {
  local branch=$1
  local latest_version=$2
  local version=${branch#"$BRANCH_PREFIX"}

  [[ "$branch" == "$BRANCH_PREFIX"* ]] \
    && [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && is_version_greater "$latest_version" "$version"
}

# Overwrites a file with the content of another one, keeping the destination's permissions.
replace_file_content() {
  local source=$1
  local destination=$2

  cat "$source" >"$destination"
  rm -f "$source"
}

# MARK: - iOS

ios_resolved_file() {
  local manifest=$1

  echo "$(dirname "$manifest")/Package.resolved"
}

ios_current_version() {
  local resolved=$1

  jq -r --arg identity "$IOS_PACKAGE_IDENTITY" \
    '[.pins[]? | select(.identity == $identity) | .state.version // empty] | first // empty' \
    "$resolved"
}

# Prints "<icon-name> <swiftIdentifier>" for every symbol declared in ESDSSymbols.swift at a ref.
ios_symbol_identifiers() {
  local design_system_directory=$1
  local ref=$2

  { git -C "$design_system_directory" show "$ref:$IOS_SYMBOLS_SWIFT_FILE" 2>/dev/null || true; } \
    | sed -nE 's/^[[:space:]]*public static let ([A-Za-z_][A-Za-z0-9_]*) = [A-Za-z_][A-Za-z0-9_.]*\(name: "([^"]+)"\).*/\2 \1/p'
}

# A changed declaration means a changed icon, any other change is a change of the module's API.
ios_symbols_swift_changes() {
  local design_system_directory=$1
  local from=$2
  local to=$3
  local line content

  while IFS= read -r line; do
    case "$line" in
      '+++'* | '---'*) continue ;;
      '+'* | '-'*) ;;
      *) continue ;;
    esac

    content=${line:1}
    if [[ "$content" =~ ^[[:space:]]*public\ static\ let\ ([A-Za-z_][A-Za-z0-9_]*)\ = ]]; then
      echo "icon ${BASH_REMATCH[1]}"
    elif [[ "$content" =~ ^[[:space:]]*$ || "$content" == *Copyright* ]]; then
      continue
    else
      echo "module $IOS_SYMBOLS_MODULE"
    fi
  done < <(git -C "$design_system_directory" diff -U0 "$from" "$to" -- "$IOS_SYMBOLS_SWIFT_FILE")
}

# Prints one "icon <identifier>", "token <Module> <name>", "module <Module>" or "package" line per
# change between two refs.
ios_changes() {
  local design_system_directory=$1
  local from=$2
  local to=$3
  local identifiers file identifier

  identifiers=$(
    ios_symbol_identifiers "$design_system_directory" "$to"
    ios_symbol_identifiers "$design_system_directory" "$from"
  )

  while IFS= read -r file; do
    if [[ "$file" =~ $IOS_SYMBOLSET_PATTERN ]]; then
      identifier=$(awk -v name="${BASH_REMATCH[1]}" '$1 == name { print $2; exit }' <<<"$identifiers")
      if [[ -n "$identifier" ]]; then
        echo "icon $identifier"
      else
        echo "module $IOS_SYMBOLS_MODULE"
      fi
    elif [[ "$file" == "$IOS_SYMBOLS_SWIFT_FILE" ]]; then
      ios_symbols_swift_changes "$design_system_directory" "$from" "$to"
    elif [[ "$file" =~ $IOS_TOKEN_SOURCE_PATTERN ]]; then
      continue
    elif [[ "$file" =~ ^Sources/Products/([^/]+)/ || "$file" =~ ^Sources/([^/]+)/ ]]; then
      echo "module ${BASH_REMATCH[1]}"
    elif [[ "$file" == 'Package.swift' ]]; then
      echo 'package'
    fi
  done < <(git -C "$design_system_directory" diff --name-only "$from" "$to")

  token_changes ios "$design_system_directory" "$from" "$to" "$IOS_TOKEN_SOURCE_PATTERN" "$IOS_SHARED_MODULES"
}

ios_used_modules() {
  { git grep -hoE '^[[:space:]]*(@testable[[:space:]]+)?import[[:space:]]+ESDS[A-Za-z0-9_]+' -- '*.swift' || true; } \
    | awk '{ print $NF }' \
    | sort -u
}

ios_is_icon_used() {
  local identifier=$1

  files_match '*.swift' "^[[:space:]]*import[[:space:]]+$IOS_SYMBOLS_MODULE([^A-Za-z0-9_]|$)" \
    "\\.$identifier([^A-Za-z0-9_]|$)"
}

# Prints the names, among the ones on stdin, that Swift files importing the design system reference.
ios_used_names() {
  names_in_files '*.swift' '^[[:space:]]*(@testable[[:space:]]+)?import[[:space:]]+ESDS'
}

ios_bump_manifest() {
  local manifest=$1
  local version=$2
  local count temporary_file

  count=$(grep -ciF "/$IOS_PACKAGE_IDENTITY" "$manifest" || true)
  [[ "$count" == 1 ]] \
    || fail "expected exactly one $IOS_PACKAGE_IDENTITY dependency in $manifest, found $count"

  temporary_file=$(mktemp)
  if ! awk -v version="$version" -v fragment="/$IOS_PACKAGE_IDENTITY" '
    index(tolower($0), fragment) && !sub(/"[0-9]+\.[0-9]+\.[0-9]+"/, "\"" version "\"") { exit 3 }
    { print }
  ' "$manifest" >"$temporary_file"; then
    rm -f "$temporary_file"
    fail "the $IOS_PACKAGE_IDENTITY dependency of $manifest must be pinned to a x.y.z version"
  fi

  replace_file_content "$temporary_file" "$manifest"
}

# Edits the pin in place, rather than rewriting the JSON, to keep Xcode's formatting.
ios_bump_resolved() {
  local resolved=$1
  local version=$2
  local revision=$3
  local origin_hash=$4
  local temporary_file

  temporary_file=$(mktemp)
  awk -v identity="$IOS_PACKAGE_IDENTITY" -v version="$version" -v revision="$revision" \
    -v origin_hash="$origin_hash" '
    function set_value(value,    suffix) {
      if (match($0, /"[^"]*",?[[:space:]]*$/)) {
        suffix = (substr($0, RSTART, RLENGTH) ~ /,[[:space:]]*$/) ? "," : ""
        $0 = substr($0, 1, RSTART - 1) "\"" value "\"" suffix
      }
    }
    $0 ~ "\"identity\"[[:space:]]*:[[:space:]]*\"" identity "\"" { in_pin = 1 }
    in_pin && /"revision"[[:space:]]*:/ { set_value(revision) }
    in_pin && /"version"[[:space:]]*:/ { set_value(version); in_pin = 0 }
    /^[[:space:]]*"originHash"[[:space:]]*:/ { set_value(origin_hash) }
    { print }
  ' "$resolved" >"$temporary_file"

  if ! jq -e \
    --arg identity "$IOS_PACKAGE_IDENTITY" \
    --arg version "$version" \
    --arg revision "$revision" \
    --arg origin_hash "$origin_hash" \
    '(.originHash == null or .originHash == $origin_hash)
      and ([.pins[] | select(.identity == $identity)
        | .state.version == $version and .state.revision == $revision] == [true])' \
    "$temporary_file" >/dev/null; then
    rm -f "$temporary_file"
    fail "could not update the $IOS_PACKAGE_IDENTITY pin of $resolved"
  fi

  replace_file_content "$temporary_file" "$resolved"
}

ios_bump() {
  local manifest=$1
  local design_system_directory=$2
  local version=$3
  local revision

  revision=$(git -C "$design_system_directory" rev-list -n 1 "refs/tags/$version")

  ios_bump_manifest "$manifest" "$version"
  # SwiftPM's originHash is the SHA-256 of the root manifest (computeResolvedFileOriginHash).
  ios_bump_resolved "$(ios_resolved_file "$manifest")" "$version" "$revision" "$(sha256_file "$manifest")"
}

# MARK: - Android

android_current_version() {
  local catalog=$1
  local key=$2

  awk -v key="$key" '
    $0 ~ "^[[:space:]]*" key "[[:space:]]*=" && match($0, /"[^"]*"/) {
      print substr($0, RSTART + 1, RLENGTH - 2)
      exit
    }
  ' "$catalog"
}

# Prints one "icon <Name>", "token <Module> <name>" or "module <Module>" line per change between two
# refs.
android_changes() {
  local design_system_directory=$1
  local from=$2
  local to=$3
  local file directory

  while IFS= read -r file; do
    if [[ "$file" =~ $ANDROID_ICON_PATTERN ]]; then
      echo "icon ${BASH_REMATCH[2]}"
    elif [[ "$file" =~ $ANDROID_TOKEN_SOURCE_PATTERN ]]; then
      continue
    elif [[ "$file" == */* ]]; then
      directory=${file%%/*}
      # Only Gradle modules ship code to the app, other top-level folders are tooling.
      if git -C "$design_system_directory" cat-file -e "$to:$directory/build.gradle.kts" 2>/dev/null \
        || git -C "$design_system_directory" cat-file -e "$from:$directory/build.gradle.kts" 2>/dev/null; then
        echo "module $directory"
      fi
    fi
  done < <(git -C "$design_system_directory" diff --name-only "$from" "$to")

  token_changes android "$design_system_directory" "$from" "$to" "$ANDROID_TOKEN_SOURCE_PATTERN" "$ANDROID_SHARED_MODULES"
}

android_used_modules() {
  { git grep -hoE "${ANDROID_GROUP//./\\.}:[A-Za-z0-9_-]+" -- '*.toml' '*.gradle.kts' '*.gradle' || true; } \
    | cut -d: -f2 \
    | sort -u
}

android_is_icon_used() {
  local name=$1

  files_match '*.kt' "${ANDROID_GROUP//./\\.}\\.icons" \
    "(EsdsIcons\\.([A-Za-z0-9_]+\\.)?|designsystem\\.icons(\\.[a-z0-9_]+)*\\.)$name([^A-Za-z0-9_]|$)"
}

# Prints the names, among the ones on stdin, that Kotlin files reference: theme tokens are read
# through `MaterialTheme` or `EsdsTheme` from any file.
android_used_names() {
  names_in_files '*.kt' '.'
}

android_bump() {
  local catalog=$1
  local key=$2
  local version=$3
  local temporary_file

  temporary_file=$(mktemp)
  if ! awk -v key="$key" -v version="$version" '
    !done && $0 ~ "^[[:space:]]*" key "[[:space:]]*=" && match($0, /"[^"]*"/) {
      $0 = substr($0, 1, RSTART - 1) "\"" version "\"" substr($0, RSTART + RLENGTH)
      done = 1
    }
    { print }
    END { if (!done) exit 3 }
  ' "$catalog" >"$temporary_file"; then
    rm -f "$temporary_file"
    fail "could not find the $key version in $catalog"
  fi

  replace_file_content "$temporary_file" "$catalog"
}

# MARK: - Relevance

is_module_relevant() {
  local module=$1
  local used_modules=$2
  local shared_modules=$3
  local icons_module=$4

  if grep -qxF "$module" <<<"$used_modules"; then
    return 0
  fi

  [[ " $shared_modules " == *" $module "* ]] \
    && grep -vxF "$icons_module" <<<"$used_modules" | grep -q .
}

# Reads changes on stdin and prints the ones the app in the current directory uses.
relevant_reasons() {
  local platform=$1
  local used_modules shared_modules icons_module changes used_names kind value name

  case "$platform" in
    ios)
      used_modules=$(ios_used_modules)
      shared_modules=$IOS_SHARED_MODULES
      icons_module=$IOS_SYMBOLS_MODULE
      ;;
    android)
      used_modules=$(android_used_modules)
      shared_modules=$ANDROID_SHARED_MODULES
      icons_module=$ANDROID_ICONS_MODULE
      ;;
  esac

  changes=$(sort -u)
  used_names=$(awk '$1 == "token" { print $3 }' <<<"$changes" | "${platform}_used_names")

  while read -r kind value name; do
    case "$kind" in
      icon)
        if "${platform}_is_icon_used" "$value"; then
          echo "Icon \`$value\`"
        fi
        ;;
      token)
        if is_module_relevant "$value" "$used_modules" "$shared_modules" "$icons_module" \
          && grep -qxF "$name" <<<"$used_names"; then
          echo "Token \`$name\`"
        fi
        ;;
      module)
        if is_module_relevant "$value" "$used_modules" "$shared_modules" "$icons_module"; then
          echo "Module \`$value\`"
        fi
        ;;
      package)
        if [[ -n "$used_modules" ]]; then
          echo "Package manifest (\`Package.swift\`)"
        fi
        ;;
    esac
  done <<<"$changes" | awk '!seen[$0]++'
}

# MARK: - GitHub

pull_request_body() {
  local design_system_repository=$1
  local current_version=$2
  local latest_version=$3
  local reasons=$4
  local count

  count=$(grep -c . <<<"$reasons")

  cat <<EOF
Updates [$design_system_repository](https://github.com/$design_system_repository) from \`$current_version\` to \`$latest_version\` ([release notes](https://github.com/$design_system_repository/releases/tag/$latest_version), [changes](https://github.com/$design_system_repository/compare/$current_version...$latest_version)).

This update changes what this app uses:

$(head -n "$MAX_LISTED_REASONS" <<<"$reasons" | sed 's/^/- /')
EOF

  if ((count > MAX_LISTED_REASONS)); then
    echo "- … and $((count - MAX_LISTED_REASONS)) more"
  fi

  cat <<'EOF'

---
Opened by [sync-design-system](https://github.com/Infomaniak/.github/blob/main/.github/workflows/sync-design-system.yml): design system updates that don't change anything this app uses are skipped.
EOF
}

upsert_branch() {
  local repository=$1
  local branch=$2
  local sha=$3

  if ! gh api --silent "repos/$repository/git/refs" -f ref="refs/heads/$branch" -f sha="$sha" 2>/dev/null; then
    gh api --silent -X PATCH "repos/$repository/git/refs/heads/$branch" -f sha="$sha" -F force=true
  fi
}

# Commits through the GraphQL API so that GitHub signs the commit.
commit_files() {
  local repository=$1
  local branch=$2
  local expected_head=$3
  local headline=$4
  local temporary_directory=$5
  shift 5
  local file index=0

  for file in "$@"; do
    base64 <"$file" | tr -d '\n' >"$temporary_directory/content-$index"
    jq -n --arg path "$file" --rawfile contents "$temporary_directory/content-$index" \
      '{ path: $path, contents: $contents }' >"$temporary_directory/addition-$index.json"
    index=$((index + 1))
  done

  jq -s \
    --arg repository "$repository" \
    --arg branch "$branch" \
    --arg expected_head "$expected_head" \
    --arg headline "$headline" \
    '{
      query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
      variables: {
        input: {
          branch: { repositoryNameWithOwner: $repository, branchName: $branch },
          expectedHeadOid: $expected_head,
          message: { headline: $headline },
          fileChanges: { additions: . }
        }
      }
    }' "$temporary_directory"/addition-*.json >"$temporary_directory/commit.json"

  gh api graphql --input "$temporary_directory/commit.json" --silent
}

close_superseded_pull_requests() {
  local repository=$1
  local latest_version=$2
  local pull_request_url=$3
  local number head

  gh pr list --repo "$repository" --state open --limit 100 --json number,headRefName \
    --jq ".[] | select(.headRefName | startswith(\"$BRANCH_PREFIX\")) | \"\(.number) \(.headRefName)\"" \
    | while read -r number head; do
      if [[ -z "$number" ]] || ! is_superseded_branch "$head" "$latest_version"; then
        continue
      fi
      log "closing superseded pull request #$number"
      gh pr close "$number" --repo "$repository" --delete-branch \
        --comment "Superseded by $pull_request_url." || true
    done
}

# MARK: - Main

main() {
  local platform='' repository='' version_file='' version_key='designsystem' base_branch='' dry_run=false
  local design_system_repository command file index current_version latest_version branch reasons reason
  local temporary_directory cleanup_command title body base_sha pull_request_url
  local files=()

  while (($# > 0)); do
    case "$1" in
      --platform) platform=${2:-}; shift 2 ;;
      --repository) repository=${2:-}; shift 2 ;;
      --version-file) version_file=${2:-}; shift 2 ;;
      --version-key) version_key=${2:-}; shift 2 ;;
      --base-branch) base_branch=${2:-}; shift 2 ;;
      --dry-run) dry_run=true; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; fail "unknown argument: $1" ;;
    esac
  done

  case "$platform" in
    ios)
      design_system_repository=$IOS_DESIGN_SYSTEM_REPOSITORY
      version_file=${version_file:-Tuist/Package.swift}
      files=("$version_file" "$(ios_resolved_file "$version_file")")
      ;;
    android)
      design_system_repository=$ANDROID_DESIGN_SYSTEM_REPOSITORY
      version_file=${version_file:-gradle/libs.versions.toml}
      files=("$version_file")
      ;;
    *) usage >&2; fail '--platform must be ios or android' ;;
  esac
  [[ -n "$repository" ]] || fail '--repository is required'

  for command in git jq awk sort base64 mktemp comm; do
    require_command "$command"
  done

  if [[ "$dry_run" != true ]]; then
    require_command gh
    base_branch=${base_branch:-$(gh repo view "$repository" --json defaultBranchRef --jq .defaultBranchRef.name)}
    # Always start from the latest base branch, whatever ref triggered the run.
    git fetch --quiet --depth=1 origin "$base_branch"
    git checkout --quiet --detach FETCH_HEAD
  fi

  for file in "${files[@]}"; do
    [[ -f "$file" ]] || fail "file not found: $file"
  done

  case "$platform" in
    ios) current_version=$(ios_current_version "${files[1]}") ;;
    android) current_version=$(android_current_version "$version_file" "$version_key") ;;
  esac
  [[ -n "$current_version" ]] || fail "could not read the design system version from ${files[*]}"

  temporary_directory=$(mktemp -d)
  printf -v cleanup_command 'rm -rf -- %q' "$temporary_directory"
  # shellcheck disable=SC2064 # Capture the temporary path before local variables leave scope.
  trap "$cleanup_command" EXIT

  local design_system_directory="$temporary_directory/design-system"
  GIT_TERMINAL_PROMPT=0 git clone --quiet --filter=blob:none --no-checkout \
    "https://github.com/$design_system_repository.git" "$design_system_directory"

  git -C "$design_system_directory" rev-parse --quiet --verify "refs/tags/$current_version" >/dev/null \
    || fail "$current_version is not a tag of $design_system_repository"
  latest_version=$(latest_stable_tag "$design_system_directory")

  if [[ -z "$latest_version" ]] || ! is_version_greater "$latest_version" "$current_version"; then
    log "$design_system_repository $current_version is up to date."
    summary "✅ \`$design_system_repository\` \`$current_version\` is up to date."
    return 0
  fi

  branch="$BRANCH_PREFIX$latest_version"
  if [[ "$dry_run" != true ]] \
    && [[ "$(gh pr list --repo "$repository" --head "$branch" --state all --json number --jq length)" != 0 ]]; then
    log "a pull request already exists for $branch, nothing to do."
    summary "ℹ️ A pull request already exists for \`$branch\`."
    return 0
  fi

  reasons=$("${platform}_changes" "$design_system_directory" "$current_version" "$latest_version" \
    | relevant_reasons "$platform")

  if [[ -z "$reasons" ]]; then
    log "$current_version → $latest_version doesn't change anything this app uses, skipping."
    summary "⏭️ \`$design_system_repository\` \`$current_version\` → \`$latest_version\` doesn't change anything this app uses."
    return 0
  fi

  log "$current_version → $latest_version changes what this app uses:"
  while IFS= read -r reason; do
    echo "  - $reason"
  done <<<"$reasons"

  mkdir -p "$temporary_directory/backup"
  index=0
  for file in "${files[@]}"; do
    cp "$file" "$temporary_directory/backup/$index"
    index=$((index + 1))
  done

  case "$platform" in
    ios) ios_bump "$version_file" "$design_system_directory" "$latest_version" ;;
    android) android_bump "$version_file" "$version_key" "$latest_version" ;;
  esac

  title="chore: Update design system to $latest_version"
  body=$(pull_request_body "$design_system_repository" "$current_version" "$latest_version" "$reasons")

  if [[ "$dry_run" == true ]]; then
    git --no-pager diff -- "${files[@]}" || true
    index=0
    for file in "${files[@]}"; do
      cp "$temporary_directory/backup/$index" "$file"
      index=$((index + 1))
    done
    log "dry run, would open \"$title\":"
    echo "$body"
    return 0
  fi

  base_sha=$(git rev-parse HEAD)
  upsert_branch "$repository" "$branch" "$base_sha"
  commit_files "$repository" "$branch" "$base_sha" "$title" "$temporary_directory" "${files[@]}"
  pull_request_url=$(gh pr create --repo "$repository" --base "$base_branch" --head "$branch" \
    --title "$title" --body "$body")

  log "opened $pull_request_url"
  summary "🚀 Opened $pull_request_url"
  close_superseded_pull_requests "$repository" "$latest_version" "$pull_request_url"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
