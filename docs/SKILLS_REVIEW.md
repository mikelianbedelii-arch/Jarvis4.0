# Skills, agents & tooling review

Date: 2026-12-06. Scope: the 16 repositories requested for the JARVIS iOS setup.
All were shallow-cloned read-only into isolated directories outside this repo and
**nothing from them was executed**. Third-party content is treated as untrusted data.

## Method

1. Listed structure, licenses, install scripts, hooks, MCP configs, `package.json` scripts.
2. Read every installer/hook/MCP config that would run code on this machine.
3. Ran a heuristic pattern scan over all skill/agent markdown for prompt-injection
   phrases, pipe-to-shell, secret paths, destructive commands, exfiltration wording.
   All hits were benign context (PyTorch `model.eval()`, `rm -rf ~/Library/.../Caches`,
   CI `base64 --decode`, and security skills that *quote* injection strings as examples).
4. Checked overlap between repos (several are aggregators of the same upstream skills).
5. Decided what to vendor, with pinned commits, markdown only (`scripts/vendor-skills.sh`).

**What this is not:** a line-by-line audit of ~700 upstream markdown files. The
mitigation is structural: only `*.md` is vendored, `allowed-tools` / `hooks`
frontmatter keys are stripped (so a skill can never pre-grant tools or register hooks),
nothing is installed globally, and no third-party hook, MCP server or installer is enabled.

## Per-repository verdicts

| Repository | License | What it is | Findings | Decision |
|---|---|---|---|---|
| dpearson2699/swift-ios-skills | PolyForm Perimeter 1.0.0 | 86 iOS 26+ framework skills | `.mcp.json` launches a local `tessl` MCP (not used). No hooks/installers. License bars only *competing* products; JARVIS is not one. Copies must carry the license text. | **Vendor 5**: `speech-recognition`, `vision-framework`, `pdfkit`, `natural-language`, `swift-security` (license text in `LICENSES/`). Remaining 81 available on demand. |
| twostraws/SwiftUI-Agent-Skill | MIT | `swiftui-pro` SwiftUI review skill | Clean (markdown + icons + `openai.yaml`). | **Vendor** `swiftui-pro`. |
| twostraws/Swift-Agent-Skills | MIT | Curated *index* of links, no skills | Itself warns to read skills before installing. | **Used for discovery** → led to the next two. |
| twostraws/Swift-Concurrency-Agent-Skill, Swift-Testing-Agent-Skill | MIT | `swift-concurrency-pro`, `swift-testing-pro` (not in the original list; found via the index above) | Clean. | **Vendor both**. |
| rshankras/claude-code-apple-skills | MIT | 184 skills incl. app generators | Frontmatter of `foundation-models` grants `allowed-tools: Bash, Write, Edit…` → **stripped**. Generators would scaffold app code that conflicts with our architecture. | **Vendor** `foundation-models` only. |
| JordanCoin/ios-skills-collection | MIT | **Aggregator**: 206 skills re-packaged from other repos (76 from dpearson2699 alone) | `install.sh` rewrites global `~/.claude/settings.json` to add `SessionStart` + `PreToolUse` hooks that run Node on **every** Read/Edit/Write/Bash. | **Not installed, not vendored** (duplicates upstream; invasive installer). |
| troyjthomas/ios-agent-skills | MIT | 22 workflow skills + 3 agents | README promotes `curl … | bash`; installer `rm -rf`s and re-clones. Overlaps swiftui-pro. (Only frontmatter/openings read.) | **Not installed.** |
| tarunyadav1/ios-app-lifecycle | MIT | 16 lifecycle skills (mostly re-packaged) | `.mcp.json` runs `npx -y xcodebuildmcp@latest` (unpinned) and points at two third-party remote MCP endpoints (RevenueCat, Mobbin). | **Not installed.** |
| mintuz/skills | MIT | 148 skills, mostly web/TS; `app/` set targets iOS 27 | `.claude/settings.local.json` committed upstream. Mostly irrelevant. | **Not vendored.** Candidates later: `siri-app-integration`, `local-ai-models`, `xcuitest`. |
| CharlesWiltgen/Axiom | MIT | 125 skills, 150 MB | Python hooks on PostToolUse/UserPromptSubmit/SessionStart; `npx -y axiom-mcp` (unpinned). Pattern hits are its own prompt-injection-defence docs. | **Not installed** (hooks + footprint + overlap). Content in `axiom-ai`, `axiom-data` (storage/NSFileCoordinator), `axiom-vision` is a good reference to vendor file-by-file if needed. |
| obra/superpowers | MIT | Process skills | SessionStart hook injects a bootstrap skill (not used). | **Vendor 3**: `test-driven-development`, `systematic-debugging`, `verification-before-completion` (`superpowers:` prefixes removed). |
| anthropics/skills | none at root (per-skill) | Document skills, `skill-creator`, `claude-api` | Nothing iOS-specific needed. `skill-creator` already exists in this environment. `claude-api` is irrelevant: JARVIS intentionally makes no cloud AI calls. | **Not vendored.** |
| vercel-labs/skills | MIT | `skills` CLI + `find-skills` skill | CLI would install global, unreviewed code (`-g -y`). | **Vendor** `find-skills` with a project-policy override. CLI not run; search API (`GET skills.sh/api/search`) queried directly. |
| trailofbits/skills | CC BY-SA 4.0 | 99 general security skills (C/Rust/Python/etc.) | No Swift/iOS plugin. Share-alike would apply to copies/adaptations in this repo. Hooks in `gh-cli`. | **Not vendored.** |
| getsentry/MobileBuildMCP | MIT | MCP server/CLI wrapping `xcodebuild` (needs macOS + Xcode) | Unpinned `npx … @latest` in docs; requires a Mac. This session is Linux. | **Not installed**; CI calls `xcodebuild` directly. |
| yonaskolb/XcodeGen | MIT | Generates `.xcodeproj` from `project.yml` | A tool, not a skill. | **Used** via Homebrew in CI; `project.yml` committed (no `.xcodeproj` in git). |
| fastlane/fastlane | MIT | Release automation (Ruby) | Its only `SKILL.md` is for reviewing fastlane's own PRs (irrelevant). | **Used** via pinned `Gemfile`; lanes in `fastlane/`. |

## Find Skills results (gap discovery)

Queried the skills.sh search API (the endpoint the `skills` CLI uses) for:
iOS file organizer, security-scoped bookmark, speech synthesis/voice assistant,
document picker/file management, xcodegen, fastlane/TestFlight, GitHub Actions iOS.

* **No mature skill exists** for iOS security-scoped bookmarks, autonomous file
  organisation, or on-device voice assistants (top hits unrelated or 1–14 installs).
* xcodegen/fastlane/TestFlight skills exist but have 1–67 installs, below the
  ≥100-install bar in the find-skills guidance → not adopted.

→ Custom skills written for these gaps (`.claude/skills/jarvis-*`, `ios-file-access`).

## Final project skill set

Vendored (13, markdown only, pinned commits — see `.claude/skills/PROVENANCE.md`):
`swiftui-pro`, `swift-concurrency-pro`, `swift-testing-pro`, `foundation-models`,
`speech-recognition`, `vision-framework`, `pdfkit`, `natural-language`, `swift-security`,
`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `find-skills`.

Custom (JARVIS-specific): `ios-file-access`, `file-organizer-safety`,
`jarvis-on-device-ai`, `voice-interaction`, `jarvis-ci-deploy`.

## Environment facts verified

* Container: Ubuntu 24.04, no Xcode/macOS. Swift 6.2.4 for Linux installed from
  swift.org with PGP signature verified (`scripts/bootstrap-swift-linux.sh`) so the
  platform-independent core (`Packages/JarvisCore`) is compiled and tested locally.
* GitHub `macos-26` runner image (20261130): Xcode 26.6 default, iOS 26.x simulators,
  fastlane 2.242.0, Homebrew. CI targets it.

## Errata found while building (vendored skills are reference, not truth)

* `foundation-models` documents `@Guide(description:, .options([...]))` for string choices. The iOS 26.5 SDK rejects it
  ("reference to member 'options' cannot be resolved"); the working constraint is `.anyOf([...])`. Found by a CI compile
  failure, fixed in commit `ff8bf6c`. Vendored files are left byte-identical to their pinned source (see `PROVENANCE.md`); this note is the correction.
