#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/sync.sh"

fail_test() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_true() {
  local description=$1
  shift
  "$@" || fail_test "$description"
}

assert_false() {
  local description=$1
  shift
  if "$@"; then
    fail_test "$description"
  fi
}

assert_equal() {
  local expected=$1
  local actual=$2
  local description=$3
  [[ "$actual" == "$expected" ]] \
    || fail_test "$description (expected '$expected', got '$actual')"
}

TEST_DIRECTORY=$(mktemp -d)
trap 'rm -rf -- "$TEST_DIRECTORY"' EXIT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

write_file() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" >"$1"
}

commit_all() {
  git add -A
  git commit --quiet -m "$1"
}

# MARK: - Versions

repository="$TEST_DIRECTORY/versions"
git init --quiet "$repository"
git -C "$repository" commit --quiet --allow-empty -m initial
for tag in 0.9.0 0.10.0 0.11.0-rc.1 v1.0.0 latest; do
  git -C "$repository" tag "$tag"
done
assert_equal "0.10.0" "$(latest_stable_tag "$repository")" "latest stable tag sorts versions and ignores other tags"

assert_true "a higher minor is greater" is_version_greater 0.10.0 0.9.0
assert_false "a lower version is not greater" is_version_greater 0.9.0 0.10.0
assert_false "the same version is not greater" is_version_greater 0.9.0 0.9.0

assert_true "an older version branch is superseded" is_superseded_branch design-system/0.9.0 0.10.0
assert_false "the latest version branch is not superseded" is_superseded_branch design-system/0.10.0 0.10.0
assert_false "a newer version branch is not superseded" is_superseded_branch design-system/0.11.0 0.10.0
assert_false "a feature branch sharing the prefix is not superseded" is_superseded_branch design-system/new-buttons 0.10.0

# MARK: - iOS changes

ios_design_system="$TEST_DIRECTORY/ios-design-system"
git init --quiet "$ios_design_system"
(
  cd "$ios_design_system"
  write_file Package.swift '// swift-tools-version: 6.0'
  write_file Sources/ESDSSymbols/ESDSSymbols.swift '// Copyright 2025
public struct ESDSSymbols {
    public static let doorOpen = ESDSSymbols(name: "door-open")
    public static let house = ESDSSymbols(name: "house")
}'
  write_file Sources/ESDSSymbols/Symbols.xcassets/door-open.symbolset/door-open.svg 'v1'
  write_file Sources/ESDSSymbols/Symbols.xcassets/house.symbolset/house.svg 'v1'
  write_file Sources/ESDSFoundation/Foundation.swift 'v1'
  write_file Sources/Products/ESDSMail/Mail.swift 'v1'
  write_file Sources/Products/ESDSCalendar/Calendar.swift 'v1'
  write_file scripts/generate.sh 'v1'
  commit_all v1
  git tag 1.0.0

  write_file Sources/ESDSSymbols/Symbols.xcassets/door-open.symbolset/door-open.svg 'v2'
  write_file Sources/Products/ESDSMail/Mail.swift 'v2'
  write_file scripts/generate.sh 'v2'
  commit_all v2
  git tag 1.1.0

  write_file Sources/ESDSSymbols/ESDSSymbols.swift '// Copyright 2026
public struct ESDSSymbols {
    public static let doorOpen = ESDSSymbols(name: "door-open")
    public static let home = ESDSSymbols(name: "house")
}'
  commit_all v3
  git tag 1.2.0

  write_file Sources/ESDSSymbols/ESDSSymbols.swift '// Copyright 2026
public struct ESDSSymbols: Sendable {
    public static let doorOpen = ESDSSymbols(name: "door-open")
    public static let home = ESDSSymbols(name: "house")
}'
  write_file Sources/ESDSFoundation/Foundation.swift 'v2'
  write_file Package.swift '// swift-tools-version: 6.1'
  commit_all v4
  git tag 1.3.0
)

assert_equal "icon doorOpen
module ESDSMail" "$(ios_changes "$ios_design_system" 1.0.0 1.1.0)" \
  "iOS symbolset and product changes are detected, tooling is ignored"
assert_equal "icon home
icon house" "$(ios_changes "$ios_design_system" 1.1.0 1.2.0 | sort)" \
  "iOS renamed declarations are icon changes, the copyright year is ignored"
assert_equal "module ESDSFoundation
module ESDSSymbols
package" "$(ios_changes "$ios_design_system" 1.2.0 1.3.0 | sort -u)" \
  "iOS symbols API, shared module and manifest changes are detected"

ios_app="$TEST_DIRECTORY/ios-app"
git init --quiet "$ios_app"
(
  cd "$ios_app"
  write_file Sources/Door.swift 'import ESDSSymbols
import SwiftUI
let image = ESDSSymbols.doorOpen.image'
  write_file Sources/Unrelated.swift 'let houseCount = 1
let other = Foo.house'
  write_file Sources/Theme.swift 'import ESDSCalendar'
  commit_all app

  assert_equal "ESDSCalendar
ESDSSymbols" "$(ios_used_modules)" "iOS used modules come from imports"
  assert_true "iOS referenced icon is used" ios_is_icon_used doorOpen
  assert_false "iOS icon referenced only in files not importing ESDSSymbols is unused" ios_is_icon_used house
  assert_false "iOS icon prefix is not a match" ios_is_icon_used door

  assert_equal "" "$(ios_changes "$ios_design_system" 1.1.0 1.2.0 | relevant_reasons ios)" \
    "iOS changes to unused icons are skipped"
  assert_equal "Icon \`doorOpen\`" "$(ios_changes "$ios_design_system" 1.0.0 1.1.0 | relevant_reasons ios)" \
    "iOS changes to unused products are skipped, used icons are kept"
  assert_equal "Module \`ESDSFoundation\`
Module \`ESDSSymbols\`
Package manifest (\`Package.swift\`)" "$(ios_changes "$ios_design_system" 1.2.0 1.3.0 | relevant_reasons ios)" \
    "iOS shared modules are relevant when a product module is imported"
)

ios_icons_only_app="$TEST_DIRECTORY/ios-icons-only-app"
git init --quiet "$ios_icons_only_app"
(
  cd "$ios_icons_only_app"
  write_file Sources/Door.swift 'import ESDSSymbols'
  commit_all app
  assert_equal "Module \`ESDSSymbols\`
Package manifest (\`Package.swift\`)" "$(ios_changes "$ios_design_system" 1.2.0 1.3.0 | relevant_reasons ios)" \
    "iOS shared modules are skipped when only ESDSSymbols is imported"
)

# MARK: - iOS tokens

ios_tokens_design_system="$TEST_DIRECTORY/ios-tokens-design-system"
git init --quiet "$ios_tokens_design_system"
(
  cd "$ios_tokens_design_system"
  write_ios_spacing_primitives() {
    write_file Sources/ESDSPrimitives/PrimitiveToken+Spacing.swift "import Foundation

public extension PrimitiveToken {
    enum Spacing: Sendable {
        public static let eight: CGFloat = $1
        public static let twelve: CGFloat = 12
        public static let otherTwelve: CGFloat = 12
    }
}"
  }
  write_ios_spacing_primitives 8
  write_file Sources/ESDSPrimitives/PrimitiveToken+Color.swift 'import SwiftUI

public extension PrimitiveToken {
    enum Color: Sendable {
        public static let pink600 = SwiftUI.Color("pink600", bundle: .module)
        public static let gray506 = SwiftUI.Color("gray50-6", bundle: .module)
    }
}'
  write_file Sources/ESDSPrimitives/Colors.xcassets/pink/pink600.colorset/Contents.json '{ "red": 1 }'
  write_file Sources/ESDSPrimitives/Colors.xcassets/gray/gray50-6.colorset/Contents.json '{ "red": 0 }'
  write_file Sources/ESDSPrimitives/Color+LightDark.swift 'v1'
  for product in Mail Calendar; do
    instance=$(tr '[:upper:]' '[:lower:]' <<<"$product")
    write_file "Sources/Products/ESDS$product/$product+ESDSTheme.swift" "import ESDSFoundation

public extension ESDSTheme {
    static let $instance = ESDSTheme(
        color: .$instance,
        spacing: .$instance
    )
}"
    write_file "Sources/Products/ESDS$product/$product+Spacing.swift" "extension ESDSTheme.Spacing {
    static let $instance = ESDSTheme.Spacing(
        lg: PrimitiveToken.Spacing.twelve,
        md: PrimitiveToken.Spacing.eight
    )
}"
    write_file "Sources/Products/ESDS$product/$product+Color.swift" "extension ESDSTheme.Color {
    static let $instance = ESDSTheme.Color(
        backgroundBrand: SwiftUI.Color(light: PrimitiveToken.Color.pink600, dark: PrimitiveToken.Color.gray506),
        textPrimary: SwiftUI.Color(light: PrimitiveToken.Color.gray506, dark: PrimitiveToken.Color.gray506)
    )
}"
  done
  commit_all v1
  git tag 1.0.0

  write_ios_spacing_primitives 9
  write_file Sources/ESDSPrimitives/Colors.xcassets/pink/pink600.colorset/Contents.json '{ "red": 0.9 }'
  write_file Sources/ESDSPrimitives/Colors.xcassets/gray/gray50-6.colorset/Contents.json '{ "red": 0.1 }'
  write_file Sources/Products/ESDSMail/Mail+Spacing.swift 'extension ESDSTheme.Spacing {
    static let mail = ESDSTheme.Spacing(
        lg: PrimitiveToken.Spacing.otherTwelve,
        md: PrimitiveToken.Spacing.eight
    )
}'
  commit_all v2
  git tag 1.1.0

  write_file Sources/ESDSPrimitives/Color+LightDark.swift 'v2'
  commit_all v3
  git tag 1.2.0
)

assert_equal "token ESDSCalendar backgroundBrand
token ESDSCalendar md
token ESDSCalendar textPrimary
token ESDSMail backgroundBrand
token ESDSMail lg
token ESDSMail md
token ESDSMail textPrimary
token ESDSPrimitives eight
token ESDSPrimitives gray506
token ESDSPrimitives pink600" "$(ios_changes "$ios_tokens_design_system" 1.0.0 1.1.0 | LC_ALL=C sort)" \
  "iOS changed tokens are followed to the tokens of every product using them, not to other products"
assert_equal "module ESDSPrimitives" "$(ios_changes "$ios_tokens_design_system" 1.1.0 1.2.0)" \
  "iOS non-token sources of a token module are module changes"

ios_tokens_app="$TEST_DIRECTORY/ios-tokens-app"
git init --quiet "$ios_tokens_app"
(
  cd "$ios_tokens_app"
  write_file Sources/Banner.swift 'import ESDSFoundation
import ESDSMail
let view = Text("").padding(value: \.md)
let foreground = theme.color.textPrimary'
  write_file Sources/Unrelated.swift 'let color = theme.color.backgroundBrand'
  write_file Sources/Raw.swift 'import ESDSPrimitives
let color = PrimitiveToken.Color.pink600
let gray = PrimitiveToken.Color.gray506'
  commit_all app

  assert_equal "Token \`md\`
Token \`textPrimary\`
Token \`gray506\`
Token \`pink600\`" \
    "$(ios_changes "$ios_tokens_design_system" 1.0.0 1.1.0 | relevant_reasons ios)" \
    "iOS changed tokens are kept only when a module the app imports declares them and the app references them"
)

# MARK: - iOS bump

manifest="$TEST_DIRECTORY/Tuist/Package.swift"
write_file "$manifest" '    .package(url: "https://github.com/Infomaniak/ios-core.git", .upToNextMajor(from: "1.0.0")),
    .package(url: "https://github.com/Infomaniak/ios-design-system.git", .upToNextMinor(from: "0.5.0")),'
write_file "$TEST_DIRECTORY/Tuist/Package.resolved" '{
  "originHash" : "old",
  "pins" : [
    {
      "identity" : "ios-core",
      "kind" : "remoteSourceControl",
      "location" : "https://github.com/Infomaniak/ios-core",
      "state" : {
        "revision" : "aaa",
        "version" : "1.0.0"
      }
    },
    {
      "identity" : "ios-design-system",
      "kind" : "remoteSourceControl",
      "location" : "https://github.com/Infomaniak/ios-design-system.git",
      "state" : {
        "revision" : "bbb",
        "version" : "0.5.0"
      }
    }
  ],
  "version" : 3
}'
assert_equal "0.5.0" "$(ios_current_version "$(ios_resolved_file "$manifest")")" "iOS current version is read from the pin"

ios_bump "$manifest" "$ios_design_system" 1.3.0
assert_equal '    .package(url: "https://github.com/Infomaniak/ios-core.git", .upToNextMajor(from: "1.0.0")),
    .package(url: "https://github.com/Infomaniak/ios-design-system.git", .upToNextMinor(from: "1.3.0")),' \
  "$(cat "$manifest")" "iOS manifest bump only touches the design system"
assert_equal "{
  \"originHash\" : \"$(sha256_file "$manifest")\",
  \"pins\" : [
    {
      \"identity\" : \"ios-core\",
      \"kind\" : \"remoteSourceControl\",
      \"location\" : \"https://github.com/Infomaniak/ios-core\",
      \"state\" : {
        \"revision\" : \"aaa\",
        \"version\" : \"1.0.0\"
      }
    },
    {
      \"identity\" : \"ios-design-system\",
      \"kind\" : \"remoteSourceControl\",
      \"location\" : \"https://github.com/Infomaniak/ios-design-system.git\",
      \"state\" : {
        \"revision\" : \"$(git -C "$ios_design_system" rev-parse 1.3.0)\",
        \"version\" : \"1.3.0\"
      }
    }
  ],
  \"version\" : 3
}" "$(cat "$(ios_resolved_file "$manifest")")" "iOS resolved bump keeps the formatting and updates the origin hash"

# MARK: - Android changes

android_design_system="$TEST_DIRECTORY/android-design-system"
git init --quiet "$android_design_system"
icons_directory=Icons/src/commonMain/kotlin/com/infomaniak/designsystem/icons
(
  cd "$android_design_system"
  for module in Icons Foundation PrimitiveTokens ThemeMail ThemeCalendar; do
    write_file "$module/build.gradle.kts" 'plugins {}'
  done
  write_file "$icons_directory/EsdsIcons.kt" 'v1'
  write_file "$icons_directory/imagevector/medium/House.kt" 'v1'
  write_file "$icons_directory/symbols/ChevronRight.kt" 'v1'
  write_file ThemeMail/src/Typography.kt 'v1'
  write_file Foundation/src/Foundation.kt 'v1'
  write_file scripts/generate.sh 'v1'
  commit_all v1
  git tag 1.0.0

  write_file "$icons_directory/imagevector/medium/House.kt" 'v2'
  write_file "$icons_directory/symbols/ChevronRight.kt" 'v2'
  write_file ThemeMail/src/Typography.kt 'v2'
  write_file scripts/generate.sh 'v2'
  write_file README.md 'v2'
  commit_all v2
  git tag 1.1.0

  write_file "$icons_directory/EsdsIcons.kt" 'v2'
  write_file Foundation/src/Foundation.kt 'v2'
  commit_all v3
  git tag 1.2.0
)

assert_equal "icon House
icon ChevronRight
module ThemeMail" "$(android_changes "$android_design_system" 1.0.0 1.1.0)" \
  "Android icon and module changes are detected, tooling is ignored"
assert_equal "module Foundation
module Icons" "$(android_changes "$android_design_system" 1.1.0 1.2.0)" \
  "Android Icons API and shared module changes are detected"

android_app="$TEST_DIRECTORY/android-app"
git init --quiet "$android_app"
(
  cd "$android_app"
  write_file gradle/libs.versions.toml '[versions]
designsystem = "1.0.0"
designsystemTools = "9.9.9"

[libraries]
designsystem-icons = { module = "com.infomaniak.designsystem:Icons", version.ref = "designsystem" }
designsystem-theme = { module = "com.infomaniak.designsystem:ThemeCalendar", version.ref = "designsystem" }'
  write_file app/src/Screen.kt 'import com.infomaniak.designsystem.icons.EsdsIcons
import com.infomaniak.designsystem.icons.symbols.ChevronRight
val icon = EsdsIcons.ChevronRight.Small'
  write_file app/src/Other.kt 'val house = House'
  commit_all app

  assert_equal "Icons
ThemeCalendar" "$(android_used_modules)" "Android used modules come from Gradle coordinates"
  assert_true "Android referenced icon is used" android_is_icon_used ChevronRight
  assert_false "Android icon referenced only outside design system files is unused" android_is_icon_used House
  assert_false "Android icon prefix is not a match" android_is_icon_used Chevron

  assert_equal "Icon \`ChevronRight\`" "$(android_changes "$android_design_system" 1.0.0 1.1.0 | relevant_reasons android)" \
    "Android unused icons and themes are skipped, used icons are kept"
  assert_equal "Module \`Foundation\`
Module \`Icons\`" "$(android_changes "$android_design_system" 1.1.0 1.2.0 | relevant_reasons android)" \
    "Android shared modules are relevant when a theme module is used"

  assert_equal "1.0.0" "$(android_current_version gradle/libs.versions.toml designsystem)" \
    "Android current version is read from the exact catalog key"
  android_bump gradle/libs.versions.toml designsystem 1.2.0
  assert_equal '[versions]
designsystem = "1.2.0"
designsystemTools = "9.9.9"' "$(head -n 3 gradle/libs.versions.toml)" "Android bump only touches the catalog key"
)

# MARK: - Android tokens

android_tokens_design_system="$TEST_DIRECTORY/android-tokens-design-system"
git init --quiet "$android_tokens_design_system"
primitives_directory=PrimitiveTokens/src/commonMain/kotlin/com/infomaniak/designsystem/primitivetokens
defaults_directory=Foundation/src/commonMain/kotlin/com/infomaniak/designsystem/core/defaultvalues
mail_directory=ThemeMail/src/commonMain/kotlin/com/infomaniak/designsystem/mail
(
  cd "$android_tokens_design_system"
  for module in Foundation PrimitiveTokens ThemeMail; do
    write_file "$module/build.gradle.kts" 'plugins {}'
  done
  write_android_primitives() {
    write_file "$primitives_directory/SpacingPrimitiveTokens.kt" "/*
 * Do not edit directly, this file was auto-generated.
 */
package com.infomaniak.designsystem.primitivetokens

val Spacing8: Dp = $1.dp
val Spacing12: Dp = 12.dp"
    write_file "$primitives_directory/ColorPrimitives.kt" "object ColorPrimitives {
    val Pink40 = Color($2)
    val MailBrand40 = Pink40
    val Gray10 = Color(0xFF111111)
}"
  }
  write_android_primitives 8 0xFFAA0000
  write_file "$mail_directory/internal/IntermediateMailLight.kt" 'internal object IntermediateMailLight {
  /** Medium spacing. */
  val SpacingMd: Dp = Spacing8
  val SpacingLg: Dp = Spacing12
}'
  write_file "$mail_directory/MailLightSpacingTokens.kt" 'internal val MailLightSpacingTokens = SpacingTokens(
  md = IntermediateMailLight.SpacingMd,
  lg = IntermediateMailLight.SpacingLg,
)'
  write_file "$mail_directory/material/MailLightColorScheme.kt" 'internal val MailLightColorScheme = lightColorScheme(
    primary = ColorPrimitives.MailBrand40,
    onPrimary = ColorPrimitives.Gray10,
)'
  write_file ThemeCalendar/src/commonMain/kotlin/internal/IntermediateCalendarLight.kt 'internal object IntermediateCalendarLight {
  val SpacingMd: Dp = Spacing12
}'
  write_file ThemeCalendar/src/commonMain/kotlin/CalendarLightSpacingTokens.kt 'internal val CalendarLightSpacingTokens = SpacingTokens(
  md = IntermediateCalendarLight.SpacingMd,
)'
  write_file "$mail_directory/MailTheme.kt" 'val MailLightTheme = EsdsTheme.Values(
    materialColorScheme = MailLightColorScheme,
    spacing = MailLightSpacingTokens,
)'
  write_file "$defaults_directory/DefaultTheme.kt" 'val DefaultTheme: EsdsTheme.Values = EsdsTheme.Values(
    spacing = DefaultSpacingTokens,
)'
  write_file "$defaults_directory/DefaultSpacingTokens.kt" 'internal val DefaultSpacingTokens = SpacingTokens(
  md = Spacing8,
)'
  commit_all v1
  git tag 1.0.0

  write_android_primitives 9 0xFFBB0000
  commit_all v2
  git tag 1.1.0
)

assert_equal "token Foundation md
token PrimitiveTokens MailBrand40
token PrimitiveTokens Pink40
token PrimitiveTokens Spacing8
token ThemeMail SpacingMd
token ThemeMail md
token ThemeMail primary" "$(android_changes "$android_tokens_design_system" 1.0.0 1.1.0 | LC_ALL=C sort)" \
  "Android primitive changes are followed through aliases and intermediate tokens, not across themes"

android_tokens_app="$TEST_DIRECTORY/android-tokens-app"
git init --quiet "$android_tokens_app"
(
  cd "$android_tokens_app"
  write_file gradle/libs.versions.toml '[libraries]
designsystem-theme = { module = "com.infomaniak.designsystem:ThemeMail", version.ref = "designsystem" }
designsystem-foundation = { module = "com.infomaniak.designsystem:Foundation", version.ref = "designsystem" }'
  write_file app/src/Screen.kt 'val color = MaterialTheme.colorScheme.primary
val padding = EsdsTheme.spacing.md'
  commit_all app

  assert_equal "Token \`md\`
Token \`primary\`" \
    "$(android_changes "$android_tokens_design_system" 1.0.0 1.1.0 | relevant_reasons android)" \
    "Android changed tokens are kept only when the app references them, once per name"
)

# MARK: - Pull request body

reasons=$(for index in $(seq 1 52); do echo "Icon \`icon$index\`"; done)
body=$(pull_request_body Infomaniak/ios-design-system 1.0.0 1.1.0 "$reasons")
assert_true "pull request body links the changes" \
  grep -qF '[changes](https://github.com/Infomaniak/ios-design-system/compare/1.0.0...1.1.0)' <<<"$body"
assert_true "pull request body truncates long reason lists" grep -qxF -- '- … and 2 more' <<<"$body"
assert_false "pull request body doesn't list truncated reasons" grep -qF 'icon51' <<<"$body"

echo "All sync-design-system tests passed"
