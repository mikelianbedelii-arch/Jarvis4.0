# What works, what is verified, and what is not

Last updated for commit `242a4d9`. Rule: nothing below is described as working unless the verification column says how it was checked.

## Verified

| Claim | How it was verified |
|---|---|
| JarvisCore: path safety, scanner, planner, journal, executor, undo, crash reconciliation, command grammar, label/proposal policy | 117 Swift Testing tests, passing on Linux (Swift 6.2.4) and on macOS, in [CI run 47708071685](https://github.com/mikelianbedelii-arch/Jarvis4.0/actions/runs/47708071685). Safety tests were also mutation-checked locally (breaking a safeguard makes a test fail). |
| The iOS app compiles | Same run: Xcode 26.6, iOS 26.5 simulator SDK, Swift 5 mode with complete strict concurrency; no warnings in `App/` or `AppTests/`. |
| 34 app tests on the iOS simulator | Same run. Bookmark create/persist/relaunch/dedupe/unavailable-folder round trip on real temp folders; refusal of folders containing JARVIS's own data; coordinated moves that refuse to overwrite; end-to-end spoken-style command → organize → undo through the same entry point Siri uses; crash recovery from an interrupted batch; PDF text extraction; Vision OCR of a rendered image; NaturalLanguage heuristics; the "models never rename a meaningful name" policy. |
| No networking code, no remote packages, no secrets | `scripts/ci/privacy-guards.sh` in the same run (the guard itself was checked by injecting `URLSession`). |

The simulator tests found one real bug before this version (folder list lost on every relaunch because of a date-format mismatch); it is fixed and covered.

## Not verified — never run on a real iPhone

These compile, but no human or device has exercised them. Treat them as untested:

* The folder picker UI and permission flow, and bookmarks for **real iCloud Drive / File Provider folders** (CI only used simulator temp folders). `NSFileCoordinator` moves against iCloud/Dropbox/etc.
* **Microphone capture and on-device speech recognition**, the silence auto-stop, `AVSpeechSynthesizer` replies, audio-session behaviour when interrupted.
* **Foundation Models.** The simulator has no model assets, so the model path never ran; only its availability check and fallback did. The `@Generable` schema compiles but prompt quality, guardrail behaviour and latency are unknown. Without Apple Intelligence, JARVIS uses the NaturalLanguage/rules rungs (that path is tested).
* **Siri / App Intents / Shortcuts phrases**: they compile, but whether Siri recognises the phrases was not tried on a device.
* UI layout, VoiceOver, Dynamic Type, dark mode, small screens. Accessibility labels are present but were not tested with VoiceOver.
* **TestFlight delivery** (`deploy.yml`, `fastlane beta`): needs your Apple credentials; never run.
* Quality of the on-device suggestions on real documents (folder topics, titles, dates) has not been measured.

## Product limits (by design or iOS)

* **Only folders you add.** iOS has no full-disk access; "all my files" means everything under the folders you authorized. The Photos library is not a folder and is out of scope.
* **No custom wake word, no always-on listening.** iOS does not allow either. Use push-to-talk in the app, or Siri: "Hey Siri, organize my files with JARVIS" (the app opens to do the work).
* **Foreground only.** Organizing runs while the app is open; there is no background processing. Very large folders take time (scan capped at 20,000 items, depth 12).
* **Content understanding covers**: plain text, PDFs (embedded text; first page OCR if scanned) and images with text (Vision OCR). Word/Pages/Excel/Keynote files, audio, video and photos without text are classified by **name, extension and file dates only**. Only the first 150 analyzable files per run are read; the rest use the rules rung.
* **Renaming is conservative.** Only files with unhelpful names (IMG_1234, scan0012, "Untitled", pure numbers/timestamps) are renamed; a meaningful name is never changed by a model. The file extension, not a model, decides the category.
* **Skipped on purpose**: hidden files, symlinks, app/bundle packages, iCloud files that are not downloaded, and files modified in the last two minutes (probably still being written). They are counted and reported, never touched.
* **Undo**: reverses the most recent batch. Files you moved or changed since are left where they are and reported; if the original name is now taken the file is restored under a new name; only empty folders created by that batch are removed. "Organize everything" across several folders creates one undoable batch per folder, so "undo" reverses the latest folder first.
* **Command grammar is English only** and deterministic (organize / undo / history / folders / help; any delete-type request is refused). Unrecognised phrases are not sent anywhere; JARVIS asks you to rephrase.
* The operation journal is append-only and is never compacted.
* The app target is built in Swift 5 language mode with complete concurrency checking (currently warning-free); JarvisCore is Swift 6.

## Process gaps

* The `jarvis-security` reviewer agent has **not yet been run** on this branch; `CLAUDE.md` requires it before merge.
* No `.claude/settings.json` is committed (the environment blocked writing it); project policy lives in `CLAUDE.md`.
* The vendored `foundation-models` skill documents `@Guide(.options([...]))`, which does not exist in the real SDK (`.anyOf` does). See `docs/SKILLS_REVIEW.md`.
