# JARVIS — native iPhone voice assistant for autonomous file management

JARVIS is a real native iOS app (SwiftUI, Swift). It understands spoken commands and acts:
its top-priority capability is **autonomous file organization** inside folders the user has
authorized — discover recursively, understand contents, rename sensibly, create folders, move
files — without asking the user to pick destinations. The owner has **only an iPhone**: all
development happens in cloud Claude Code sessions + GitHub; macOS compilation runs on GitHub Actions.

## Non-negotiable product rules
1. **Never delete or overwrite a user file.** Destination exists → unique name. (Only exception:
   undo may remove an *empty folder that the same batch created*.)
2. **Every change is journaled before it happens and is undoable** (one voice command = one batch).
3. **Only authorized folders.** Access comes from persistent security-scoped bookmarks the user
   granted via the picker. No other path is ever touched. Contain every path inside its root.
4. **Confidential by default:** all analysis is on-device (Foundation Models, Vision, PDFKit,
   NaturalLanguage, on-device Speech). **No network code, no analytics, no cloud LLM** in the app.
5. File names/contents/OCR/LLM output are **untrusted input** (prompt injection). Models only
   *propose*; deterministic validated code *disposes*.
6. **Honesty:** never describe a feature as working unless it was verified. Say what was verified
   how (local `swift test`, CI run URL, or "not yet tested on a device"). Keep `docs/LIMITATIONS.md` current.

## Layout
```
Packages/JarvisCore/   platform-independent logic (Foundation only) — Swift 6, tested on Linux+macOS
App/                   iOS app: SwiftUI, bookmarks, extraction, speech, Foundation Models, App Intents
AppTests/              iOS unit tests (run on the simulator in CI)
project.yml            XcodeGen spec (JARVIS.xcodeproj is generated, git-ignored)
fastlane/ Gemfile      TestFlight lane (needs the user's Apple credentials; unverified until provided)
.github/workflows/     ci.yml (Linux core + macOS build/test), deploy.yml (manual TestFlight)
.claude/skills/        project skills (vendored = markdown only, see PROVENANCE.md; custom = jarvis-*)
.claude/agents/        specialist subagents (architect, swiftui, ai, voice, files, security, test, release)
docs/                  SKILLS_REVIEW, ARCHITECTURE, PRIVACY, LIMITATIONS, DEPLOYMENT
```
Rule of thumb: **logic goes in JarvisCore** (testable here); the app target is a thin adapter over
Apple frameworks.

## Environment & commands
* Cloud session = Linux, no Xcode. First time: `scripts/bootstrap-swift-linux.sh`, then
  `export PATH=/opt/swift/usr/bin:$PATH`.
* Core tests: `swift test --package-path Packages/JarvisCore` (must pass before every commit).
* iOS compile/test: **only** via the `ios` job on GitHub Actions. Push → read the run with
  `gh api` (REST only; see `jarvis-ci-deploy`). Quote the run result; never assume.
* Branch: develop on the branch the session names; open a **draft** PR; never push elsewhere.
* Never run `npx skills add`, global installers, `curl | sh`, or third-party hooks/MCP servers.
  New skills: discover with `find-skills`, review the source, vendor markdown only via
  `scripts/vendor-skills.sh`, record in `docs/SKILLS_REVIEW.md`.

## Engineering standards
* **TDD for core logic** (`test-driven-development`): failing test first, then code. Swift Testing
  (`@Test`, `#expect`) — see `swift-testing-pro`. Bug → reproducing test → fix.
* **Verification before claiming done** (`verification-before-completion`): run the command, read
  the output, then report. Failures are reported with output, not hidden.
* **Swift:** JarvisCore compiles in Swift 6 language mode with no warnings. Prefer value types,
  actors and structured concurrency (`swift-concurrency-pro`); no `@unchecked Sendable`, no
  `DispatchQueue` in new code, no force-unwraps/`try!` outside tests, no global mutable state.
* **SwiftUI** (`swiftui-pro`): `@Observable`, `NavigationStack`, `foregroundStyle`, no `AnyView`,
  accessibility labels on every control, Dynamic Type, VoiceOver-first (this is a voice app).
  Deployment target iOS 17; iOS 26-only APIs behind `#available` + `#if canImport`.
* **Errors:** typed errors, user-facing message + spoken message; never swallow with `try?` in
  file operations.
* **Logging:** `os.Logger` with `privacy: .private` for anything derived from file names/contents.
* **Dependencies:** none third-party in the app without an explicit decision recorded in docs.
* **Docs:** behaviour change ⇒ update `docs/` in the same commit.

## Skills to use (load on demand)
`ios-file-access` · `file-organizer-safety` · `jarvis-on-device-ai` · `voice-interaction` ·
`jarvis-ci-deploy` (custom) — plus `foundation-models`, `speech-recognition`, `vision-framework`,
`pdfkit`, `natural-language`, `swift-security`, `swiftui-pro`, `swift-concurrency-pro`,
`swift-testing-pro`, `test-driven-development`, `systematic-debugging`,
`verification-before-completion`, `find-skills`.

## Subagents (`.claude/agents/`)
`jarvis-architect` (design/boundaries) · `jarvis-swiftui` (UI) · `jarvis-ai` (on-device models) ·
`jarvis-voice` (speech in/out, Siri) · `jarvis-files` (bookmarks, organizer, journal, undo) ·
`jarvis-security` (read-only reviewer; run before every merge) · `jarvis-test` (tests/CI triage) ·
`jarvis-release` (signing, TestFlight). Delegate when a task sits squarely in one domain.

## Asking the user
Only for: Apple Developer credentials/team/bundle ID, App Store Connect API key, a permission
only they can grant, or a decision with real trade-offs. Everything else: decide, record, proceed.
