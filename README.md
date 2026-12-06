# JARVIS

A native iPhone voice assistant (SwiftUI) whose first job is **autonomous file organization**: you say
"organize my downloads", and JARVIS scans the folders you authorized (recursively), reads what files are on-device,
renames files whose names are meaningless, creates folders and moves files — without asking where each one goes.

* **Never deletes or overwrites a file.** Name taken → a new name.
* **Every change is journaled first and undoable** ("undo" restores the whole batch).
* **Confidential:** no network code at all; understanding is on-device (Foundation Models, Vision, PDFKit, NaturalLanguage, on-device speech).
* **Only folders you grant** via the system picker, remembered with persistent security-scoped bookmarks.

What works, what is verified and what is not: **[docs/LIMITATIONS.md](docs/LIMITATIONS.md)** (read this first).
Design: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) · Privacy: [docs/PRIVACY.md](docs/PRIVACY.md) · Install on your iPhone: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)

## Repository layout

| Path | Purpose |
|---|---|
| `Packages/JarvisCore` | Platform-independent logic (Swift 6): path safety, scanner, planner, journal, executor, undo, command grammar |
| `App/`, `AppTests/` | SwiftUI iOS app and its simulator tests |
| `project.yml` | XcodeGen spec (the Xcode project is generated, not committed) |
| `.github/workflows` | `ci.yml` (Linux core + macOS build/test), `deploy.yml` (manual TestFlight) |
| `.claude/` | Reviewed skills and specialist agents for development sessions; `CLAUDE.md` holds the standards |

## Develop without a Mac

```bash
scripts/bootstrap-swift-linux.sh && export PATH=/opt/swift/usr/bin:$PATH   # cloud session (Linux)
swift test --package-path Packages/JarvisCore                              # core tests
```
The iOS layer compiles only on the macOS runner: push and read the CI run.
