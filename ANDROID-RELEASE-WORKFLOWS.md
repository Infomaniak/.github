# Shared release workflows for Android apps

This repo hosts the **reusable GitHub Actions workflows** (`workflow_call`) used to release the Infomaniak Android apps to Google Play (`android-kMail`, `android-kDrive`, `android-SwissTransfer`, `android-euria`, `android-authenticator`, and any future app). Each app only keeps two thin **wrapper workflows** declaring the triggers and the app-specific inputs.

## Available reusable workflows

| Workflow | Purpose |
|---|---|
| `.github/workflows/android-prepare-release.yml` | Manually triggered: bumps `versionName`/`versionCode` in `app/build.gradle.kts`, checks the Play changelogs (en-US + fr) exist, pushes a `release/<tag>` branch and opens the `chore(Version): <tag>` PR. Uses no signing/Play secret. |
| `.github/workflows/android-publish-release.yml` | On merge of a `release/<tag>` PR: creates the `<tag>` tag and dispatches the publication **on the tag**. On `workflow_dispatch` on a tag: from the `production` environment, builds, signs and uploads the bundle to the Google Play **internal** track only; then creates the Sentry release and the GitHub release, and announces the internal release on KChat ~mobile. |
| `actions/android-bump-version` | Composite action (and `bump-version.sh` script, tested by `bump-version.test.sh`) reading/bumping the version. |
| `actions/android-release-changelog` | Composite action (and `changelog.sh` script, tested by `changelog.test.sh`) checking the changelogs and posting the KChat announcement. |

## Release flow

```mermaid
flowchart LR
  A[Prepare release<br>workflow_dispatch] --> B[release/&lt;tag&gt; PR]
  B -->|review + merge| C[Publish release<br>pull_request closed]
  C -->|create tag + dispatch| D[Publish release<br>workflow_dispatch on tag]
  D -->|production approval| E[Play internal]
  D --> F[Sentry release]
  D --> G[GitHub release]
  G --> H[KChat: available on Internal testing]
  E -.->|manually, Play Console| J[open beta / production]
```

1. Write the Play changelogs on the default branch, in English and French, named after the `versionCode` literal as in the handbook: `fastlane/metadata/android/en-US/changelogs/1_34_005_01.txt` and `fastlane/metadata/android/fr/changelogs/1_34_005_01.txt` (the digits-only name `13400501.txt` is accepted too).
2. Actions > **Prepare release** > Run workflow, choose `bump` (or an explicit `version`).
3. Review and merge the `chore(Version): <tag>` PR.
4. The **Publish release** run of the merge creates the tag and dispatches **Publish release** on that tag. It waits for an approval on the `production` environment, then uploads to the internal track (sent for review automatically), creates the Sentry release and the GitHub release (`--generate-notes`), and announces the internal release on KChat.
5. To re-publish an existing tag (e.g. after a failure), Actions > **Publish release** > Run workflow > *Use workflow from* > **Tags** > `<tag>`.
6. Promoting the release to the open beta, then to production, is done **manually in the Play Console** (Test and release > Internal testing > *Promote release*). The CI never releases outside of the internal track: the track is hardcoded and can't be changed by the wrappers.

Publication runs from a `workflow_dispatch` on the tag (and never from the `pull_request` run) because environment deployment rules are evaluated against `GITHUB_REF`, which is `refs/pull/<n>/merge` for `pull_request` events: this lets the `production` environment only accept tags.

### KChat announcement

Each successful publication is announced in the ~mobile channel, following the handbook format, followed by the en-US changelog as a list:

```
#### :android: :ikmail: Infomaniak Mail
##### :hammer_and_wrench: Version 1.18.1 available on Internal testing
:github: [See changelog](https://github.com/Infomaniak/android-kMail/releases/tag/1.18.1)

- Fixed ...
```

Failures are not announced (see the failed run on GitHub). The open beta and production announcements (`available on Beta` / `available on Play Store`) stay manual, as the promotions.

### Version rules

`versionCode` must be a Kotlin literal of 4 underscore-separated groups `<major>_<minor>_<patch>_<build>` matching `versionName`. Group widths are kept as-is (only the first one may grow), so each app keeps its own format:

| App | Current | `patch` | `minor` | `major` | `hotfix` |
|---|---|---|---|---|---|
| kMail | `1_34_004_01` (1.34.4) | `1_34_005_01` | `1_35_000_01` | `2_00_000_01` | `1_34_004_02`, tag `1.34.4-2` |
| kDrive | `5_022_001_01` (5.22.1) | `5_022_002_01` | `5_023_000_01` | `6_000_000_01` | `5_022_001_02`, tag `5.22.1-2` |
| SwissTransfer | `2_01_000_02` (2.1.0) | `2_01_001_01` | `2_02_000_01` | `3_00_000_01` | `2_01_000_03`, tag `2.1.0-3` |
| Euria | `1_004_005_01` (1.4.5) | `1_004_006_01` | `1_005_000_01` | `2_000_000_01` | `1_004_005_02`, tag `1.4.5-2` |
| Authenticator | `2_00_005_01` (2.0.5) | `2_00_006_01` | `2_01_000_01` | `3_00_000_01` | `2_00_005_02`, tag `2.0.5-2` |

- `patch`/`minor`/`major` (or an explicit `version`, which must be greater than the current one) reset the build number to `01`; the tag is the `versionName`.
- `hotfix` keeps the `versionName` and increments the build number; the tag is `<versionName>-<build>`.
- With `tag-prefix` (see [Repository shared with iOS](#repository-shared-with-ios)), tags and branches are prefixed: `android-2.0.6`, `android-2.0.5-2`, `release/android-2.0.6`.
- A value overflowing its group width (e.g. minor `100` in a 2-digit group) fails instead of producing a wrong `versionCode`.

Run the tests with `actions/android-bump-version/bump-version.test.sh`.

## Inputs and secrets

### `android-prepare-release.yml`

| Input | Default | Description |
|---|---|---|
| `bump` | (required) | `patch`, `minor`, `major` or `hotfix` |
| `version` | `''` | Explicit `x.y.z` instead of bumping (not with `hotfix`) |
| `gradle-file` | `app/build.gradle.kts` | File declaring `versionName`/`versionCode` |
| `require-changelog` | `true` | Require `<metadata-dir>/<locale>/changelogs/<versionCode>.txt` (underscores or digits only) for every locale. Set `false` for apps without fastlane metadata (SwissTransfer) |
| `metadata-dir` | `fastlane/metadata/android` | fastlane metadata directory |
| `changelog-locales` | `en-US fr` | Locales that must have a changelog |
| `tag-prefix` | `''` | Prefix of the release tags and `release/<tag>` branches, e.g. `android-` |
| `base-branch` | repository default branch | Branch the release is cut from and the PR targets |

| Secret (all optional) | Description |
|---|---|
| `RELEASE_PR_TOKEN` | Bot/GitHub App token used to push the branch and open the PR. Without it, `GITHUB_TOKEN` is used and **the PR checks are not triggered** (GitHub doesn't run workflows for events created by `GITHUB_TOKEN`): if the default branch requires status checks, provide this token (or close/reopen the PR to trigger them). |
| `BOT_MOBILE_GPG_PRIVATE_KEY`, `BOT_MOBILE_GPG_PASSPHRASE` | Signs the release commit (needed if signed commits are required) |

Outputs: `tag`, `pr-url`.

### `android-publish-release.yml`

| Input | Default | Description |
|---|---|---|
| `app-name` | (required) | Name shown in the summary and KChat message |
| `tag-prefix` | `''` | Same value as in prepare. Only merged `release/<tag-prefix><digit>…` PRs are tagged; other `release/*` branches skip the job |
| `dispatch-workflow` | `publish-release.yml` | File name of the wrapper, dispatched on the tag after the PR merge |
| `gradle-file` | `app/build.gradle.kts` | File declaring `versionName`/`versionCode` (checked against the tag) |
| `app-module` | `app` | Gradle application module |
| `variant` | `StandardRelease` | Runs `:<app-module>:publish<variant>Bundle --track internal --release-status completed` (Gradle Play Publisher). The track is not configurable |
| `runs-on` | `["self-hosted", "Android"]` | JSON `runs-on` of the publish job, e.g. `{"group": "android-release", "labels": ["Android"]}` |
| `environment` | `production` | Environment holding the signing/Play secrets |
| `submodules` | `recursive` | `actions/checkout` submodules |
| `java-version` | `''` | Temurin JDK to install, empty to use the runner's |
| `prepare-env-script` | `''` | Shell script run before the build (e.g. writes `env.properties`) |
| `prepare-env-secrets` | `''` | Space-separated secret names exported as env vars **to that script only** |
| `sensitive-files` | `env.properties` | Newline-separated workspace paths deleted at the end of the job (`if: always()`) |
| `metadata-dir` | `fastlane/metadata/android` | The en-US changelog of the release is included in the KChat announcement (omitted if not found) |
| `sentry-project` | `''` | Sentry project slug, empty to skip the Sentry release |
| `kchat-app-emoji` | `''` | App emoji of the announcement, e.g. `:ikmail:` |
| `kchat-webhook-secret-name` | `KCHAT_MOBILE_WEBHOOK_URL` | Name of the secret holding the KChat ~mobile webhook (announcement not sent if empty) |

Secrets are read through `secrets: inherit` and the environment, they are not declared under `workflow_call.secrets` (environment secrets can't be passed by the caller):

| Secret | Level | Description |
|---|---|---|
| `KEYSTORE_BASE64` | `production` environment | `base64 -i upload.keystore` |
| `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD` | `production` environment | Upload key credentials |
| `PLAY_SERVICE_ACCOUNT_JSON` | `production` environment | Play service account JSON key (raw JSON) |
| `SENTRY_AUTH_TOKEN`, `SENTRY_ORG`, `SENTRY_URL` | repo/org | Sentry release (same as the former `sentry-release.yml`) |
| `KCHAT_MOBILE_WEBHOOK_URL` (or `kchat-webhook-secret-name`) | repo/org | KChat ~mobile incoming webhook |
| Anything listed in `prepare-env-secrets` | repo/org/environment | e.g. `GENIUS_SCAN_KEY` |

Contract with the Gradle release convention plugin (android-core), only available to the publish step:

| Env var | Content |
|---|---|
| `INFOMANIAK_KEYSTORE_FILE` | Path to the decoded keystore (`$RUNNER_TEMP`, mode 600) |
| `INFOMANIAK_KEYSTORE_PASSWORD` | `KEYSTORE_PASSWORD` |
| `INFOMANIAK_KEY_ALIAS` | `KEY_ALIAS` |
| `INFOMANIAK_KEY_PASSWORD` | `KEY_PASSWORD` |
| `PLAY_SERVICE_ACCOUNT_JSON_FILE` | Path to the decoded service account JSON (`$RUNNER_TEMP`, mode 600) |

The GitHub release is created with `gh release create <tag> --generate-notes` (not draft, marked latest) by a separate job with `contents: write`, after a successful publication.

The internal release is sent for review automatically (Gradle Play Publisher default, `changesNotSentForReview` not set).

The ProGuard/R8 mapping is uploaded to Sentry by the Sentry Gradle plugin during the build (`env.properties` with `sentryAuthToken`).

### Repository shared with iOS

Some repos (e.g. android-authenticator) also hold an iOS library released by `post-release-ios-lib.yml` from merged `release/ios-<version>` PRs, creating `<version>` releases. Set the same `tag-prefix: android-` in the two wrappers so the Android releases don't collide:

- prepare opens `release/android-2.0.6` and the publish workflow tags `android-2.0.6` (hotfix `android-2.0.5-2`);
- merged `release/ios-*` PRs (or any `release/*` branch not followed by `<tag-prefix><digit>`) skip the `tag` job instead of failing;
- the GitHub release, its link in the KChat announcement and use the prefixed tag, and the Android GitHub release doesn't take the repository *Latest* badge;
- the KChat announcement and the Sentry release show the version without prefix (`2.0.6`);
- restrict the `production` environment deployment tag rule to `android-*`.

## Onboarding an app

1. Apply the release convention plugin (android-core) reading the env vars above.
2. Add the two wrappers below in `.github/workflows/` (also available as organization workflow templates: *Android: prepare release* / *Android: publish release*). The publish wrapper **must** be named `publish-release.yml` (or set `dispatch-workflow`).
3. Delete the app's former `sentry-release.yml` / `tag-release.yml` (the tag and Sentry release are now created by the publish workflow; keeping them would create duplicates).
4. Configure the repository as described in [Security setup](#security-setup).

### `prepare-release.yml` (identical in every app, SwissTransfer adds `require-changelog: false`)

```yaml
name: Prepare release

on:
  workflow_dispatch:
    inputs:
      bump:
        description: 'Version part to bump (hotfix = same versionName, new build number)'
        required: true
        type: choice
        options: [ patch, minor, major, hotfix ]
        default: patch
      version:
        description: 'Explicit versionName (x.y.z) instead of bumping. Leave empty to bump'
        required: false
        type: string

permissions:
  contents: read

jobs:
  prepare:
    uses: Infomaniak/.github/.github/workflows/android-prepare-release.yml@v2
    permissions:
      contents: write
      pull-requests: write
    with:
      bump: ${{ inputs.bump }}
      version: ${{ inputs.version }}
    secrets: inherit
```

### `publish-release.yml`

Common part, only the `with:` block differs per app:

```yaml
name: Publish release

on:
  pull_request:
    types: [ closed ]
    branches: [ main ]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  publish:
    uses: Infomaniak/.github/.github/workflows/android-publish-release.yml@v2
    permissions:
      contents: write # create the tag
      actions: write # dispatch the publication on the tag
    with:
      # ... see below
    secrets: inherit
```

| App | `with:` |
|---|---|
| kMail | `app-name: 'Infomaniak Mail'`, `kchat-app-emoji: ':ikmail:'`, `sentry-project: mail-android` |
| kDrive | `app-name: 'kDrive'`, `kchat-app-emoji: ':drive:'`, `sentry-project: kdrive-android`, extra Genius Scan key (below) |
| SwissTransfer | `app-name: 'SwissTransfer'`, `kchat-app-emoji: ':swisstransfer:'`, `sentry-project: swisstransfer-android`, `variant: ProdRelease` (no `standard` flavor, to be confirmed with the convention plugin) |
| Euria | `app-name: 'Euria'`, `kchat-app-emoji: ':euria:'` (to be confirmed), `sentry-project: euria-android` |
| Authenticator | `app-name: 'Infomaniak Authenticator'`, `kchat-app-emoji: ':authenticator:'` (to be confirmed), `sentry-project: authenticator-android` |

Plus, for every app:

```yaml
      prepare-env-secrets: SENTRY_AUTH_TOKEN
      prepare-env-script: |
        echo "sentryAuthToken=$SENTRY_AUTH_TOKEN" > env.properties
```

kDrive:

```yaml
      prepare-env-secrets: SENTRY_AUTH_TOKEN GENIUS_SCAN_KEY
      prepare-env-script: |
        echo "sentryAuthToken=$SENTRY_AUTH_TOKEN" > env.properties
        echo "package com.infomaniak.drive object GeniusScanEnv { const val GENIUS_SCAN_KEY = \"$GENIUS_SCAN_KEY\" }" > app/src/standard/java/com/infomaniak/drive/GeniusScanEnv.kt
      sensitive-files: |
        env.properties
        app/src/standard/java/com/infomaniak/drive/GeniusScanEnv.kt
```

## Security setup

The workflows already enforce: no signing/Play secret in the `pull_request` run (the publish job only runs on a `workflow_dispatch` on a tag whose `versionName`/`versionCode` match), secrets passed as env vars (never as command arguments), decoded files in `$RUNNER_TEMP` with mode 600 and deleted in an `if: always()` step, `--no-daemon` Gradle build, third-party actions pinned by SHA, minimal per-job permissions, one publication at a time per app.

The repository/organization configuration below is what actually protects the keys:

### `production` environment (each app repo)

Settings > Environments > New environment `production`:

- **Required reviewers**: the release managers (at least 2 people), with **Prevent self-review** enabled.
- **Deployment branches and tags**: *Selected branches and tags* > add a **tag** rule `*` (or `[0-9]*`, or `android-*` with a `tag-prefix`). No branch rule: nothing but a tag can reach the secrets.
- Disable *Allow administrators to bypass configured protection rules*.
- Environment secrets: `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`, `PLAY_SERVICE_ACCOUNT_JSON`. Never store them at repo or org level.
- Optionally, a tag ruleset restricting tag creation/update/deletion to release managers + GitHub Actions, so nobody can move a tag after approval.

### Organization runner group `android-release`

Organization Settings > Actions > Runner groups > New runner group `android-release`:

- **Repository access**: *Selected repositories* > the 5 Android app repos.
- **Workflow access**: *Selected workflows* > `Infomaniak/.github/.github/workflows/android-publish-release.yml@refs/tags/v2` (and the pinned SHA/tag actually used by the wrappers), so only this reusable workflow can run on these runners.
- Add dedicated, non-shared runners (ephemeral if possible) to this group, and pass `runs-on: '{"group": "android-release"}'` from the wrappers.

### Repository settings

- Settings > Actions > General > *Workflow permissions*: enable **Allow GitHub Actions to create and approve pull requests** (needed to open the release PR with `GITHUB_TOKEN`), or provide `RELEASE_PR_TOKEN`.
- Keep the default branch protected (required review). The release PR is a normal PR: nothing bypasses the protection.

### Keystore backup

`InfomaniakDrive.jks` is the upload keystore shared by kDrive, Mail and the recent apps. It is still stored **per repository** in each `production` environment (not as an org secret), so that each app keeps its own required reviewers and deployment rules protecting it.

- Play App Signing must be enabled: the keystore in GitHub is the **upload key**, resettable through the Play Console if lost or leaked.
- Keep an offline backup of the keystore and its passwords (e.g. in the team password manager + an encrypted offline copy), never only in GitHub secrets (they can't be read back).
- Encode it with `base64 -i upload.keystore | pbcopy` and paste it in `KEYSTORE_BASE64`.

### Play service account

1. Google Cloud Console (project linked to the Play developer account): IAM & Admin > Service accounts > create e.g. `github-release-<app>`; no project role needed.
2. Keys > Add key > JSON, store it in `PLAY_SERVICE_ACCOUNT_JSON` then delete the local file.
3. Play Console > Users and permissions > Invite new user > the service account email, with app-level access limited to the app(s) and only *Release apps to testing tracks* (no *Release to production*, no admin, no financial data): the CI only publishes to internal testing.
4. One service account per app (or per team) makes rotation and revocation easier.

## Releasing the shared workflows

The reusable workflows call `Infomaniak/.github/actions/android-bump-version@v2`: after merging changes to this repo, publish a new `v2.x.y` tag **and move the `v2` tag**, as done for the KMP workflows.
