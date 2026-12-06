---
name: jarvis-ci-deploy
description: Build, test and ship JARVIS with no Mac — XcodeGen project generation, macOS GitHub Actions (xcodebuild on a simulator), local Linux `swift test` for the core, reading CI logs through `gh api` from a cloud session, and fastlane/TestFlight deployment with an App Store Connect API key. Use when editing project.yml, workflows, fastlane lanes, build settings, signing, or when a CI run fails.
---

# CI & deployment without a Mac

There are two compilers available to this project:

| Where | Can build | Cannot build |
|---|---|---|
| Cloud session (Linux, Swift 6.2.4 via `scripts/bootstrap-swift-linux.sh`) | `Packages/JarvisCore` + its tests (`swift test`) | anything importing UIKit/SwiftUI/Speech/Vision/PDFKit/FoundationModels/AppIntents |
| GitHub `macos-26` runner (Xcode 26.6, iOS 26.x simulators) | everything | — |

Therefore: **put all logic in JarvisCore** (fast local TDD), keep the iOS layer thin, and treat
the macOS workflow as the compiler of record. Never say the iOS app "builds" or "works" until
a CI run on the pushed commit says so; quote the run URL/conclusion.

## Project generation

* `project.yml` is the single source of truth; `JARVIS.xcodeproj` is generated and git-ignored.
  `brew install xcodegen && xcodegen generate` on the runner.
* Local package: `packages: { JarvisCore: { path: Packages/JarvisCore } }`, target dependency
  `- package: JarvisCore`.
* Generated Info.plist via the target's `info:` block; privacy manifest `PrivacyInfo.xcprivacy`
  as a resource (File timestamp API reason `3B52.1`, UserDefaults `CA92.1` if used).
* App target uses Swift language mode 5 with `SWIFT_STRICT_CONCURRENCY=complete` (warnings);
  JarvisCore uses Swift 6 mode (errors). Raise the app to 6 only after a clean warning-free CI.

## Workflow design (`.github/workflows/ci.yml`)

1. `core-linux` — `swift:6.2` container: `swift test --package-path Packages/JarvisCore` (fast gate).
2. `ios` — `macos-26`: select newest installed iPhone simulator (script, don't hard-code a name),
   `xcodegen generate`, `xcodebuild test -scheme JARVIS -destination "id=<UDID>" CODE_SIGNING_ALLOWED=NO`,
   upload the `.xcresult` and the raw log as artifacts on failure.
3. `privacy-guards` — fails if the app target contains `URLSession`, `NWConnection`, `http://`,
   `https://` (except a documented allow-list) or `allowed-tools` appears in `.claude/skills`.
4. Pin third-party actions to commit SHAs; use `permissions: contents: read`.

## Reading CI from a cloud session (phone-only loop)

```bash
gh api repos/OWNER/REPO/actions/runs?branch=BRANCH\&per_page=5 --jq '.workflow_runs[]|[.id,.status,.conclusion,.head_sha[0:7]]|@tsv'
gh api repos/OWNER/REPO/actions/runs/RUN_ID/jobs --jq '.jobs[]|[.name,.conclusion]|@tsv'
gh api repos/OWNER/REPO/actions/jobs/JOB_ID/logs   # follow redirect; grep for "error:" 
```
Only `gh api` (REST) works here. Fix → commit → push → poll. Don't re-trigger by empty commits.

## Deployment (TestFlight) — requires the user's Apple credentials

Installing on an iPhone with no computer requires TestFlight, which needs a **paid Apple
Developer Program** account. `.github/workflows/deploy.yml` is `workflow_dispatch`-only and
refuses to run unless these exist (never commit them):

| Secret / variable | Purpose |
|---|---|
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (base64) | App Store Connect API key (Admin/App Manager) |
| `APPLE_TEAM_ID` (variable) | signing team |
| `JARVIS_BUNDLE_ID` (variable) | unique bundle identifier registered in the account |

Signing uses Xcode automatic signing with the API key (`-allowProvisioningUpdates
-authenticationKeyPath/ID/IssuerID`), so no certificate repo or `match` is needed. fastlane lane
`beta`: increment build number from the run number → `build_app(export_method: "app-store")` →
`upload_to_testflight(skip_waiting_for_build_processing: true)`. Until the user supplies the
credentials this path is **unverified** — say so.

## When CI fails

Follow `systematic-debugging`: read the first `error:` (not the last), reproduce the smallest
piece in JarvisCore if possible, fix the cause, push, and re-read the new run. Do not disable
tests, loosen warnings-as-errors for the core, or add `@unchecked Sendable` to turn it green.
