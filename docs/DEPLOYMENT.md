# Building, testing and installing without a Mac

Everything runs from a phone through Claude Code Cloud, GitHub and GitHub Actions.

## Automated checks (no credentials needed)

`.github/workflows/ci.yml` runs on every push and pull request:

1. `core-linux`: `swift test` for JarvisCore in a `swift:6.2` container.
2. `privacy-guards`: `scripts/ci/privacy-guards.sh` (no networking, no remote packages, no tool-granting skills, no committed secrets).
3. `ios` (macOS 26 runner): JarvisCore tests on macOS, `xcodegen generate`, then `xcodebuild test` of the `JARVIS` scheme on the
   newest installed iPhone simulator with code signing disabled. Logs and the `.xcresult` are uploaded when it fails.

Read a run from a cloud session with `gh api` (see `.claude/skills/jarvis-ci-deploy`).

## Installing on your iPhone (needs your Apple account)

An app can only be installed on an iPhone without a Mac through **TestFlight**, which requires a paid
**Apple Developer Program** membership. `deploy.yml` is manual (`workflow_dispatch`) and refuses to run until you provide:

| Where | Name | What |
|---|---|---|
| Repository secret | `ASC_KEY_ID` | App Store Connect API key ID |
| Repository secret | `ASC_ISSUER_ID` | Issuer ID (App Store Connect → Users and Access → Integrations) |
| Repository secret | `ASC_KEY_P8_BASE64` | The `.p8` key file, base64-encoded (`base64 -i AuthKey_XXXX.p8`). Key role: App Manager or Admin. |
| Repository variable | `APPLE_TEAM_ID` | 10-character team ID |
| Repository variable | `JARVIS_BUNDLE_ID` | A unique bundle identifier you register, e.g. `com.yourname.jarvis` |

Also create the app record once in App Store Connect with that bundle ID. Signing uses Xcode automatic signing authenticated by
the API key (`-allowProvisioningUpdates`), so no certificates repository is needed. The lane (`fastlane beta`) archives with
`export_method: app-store` and uploads to TestFlight with the GitHub run number as the build number.

**Status: unverified.** The deployment path has not been run because it needs credentials only the owner can provide.
Never commit these values; `.gitignore` excludes `*.p8`, `*.p12`, `*.mobileprovision` and `.env*`.
