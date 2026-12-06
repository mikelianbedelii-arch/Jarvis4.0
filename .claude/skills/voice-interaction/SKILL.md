---
name: voice-interaction
description: Voice input and spoken output for the JARVIS iPhone app — microphone/speech permissions, on-device SFSpeechRecognizer (and SpeechAnalyzer on iOS 26+), AVAudioEngine capture, AVSpeechSynthesizer replies, AVAudioSession routing and interruptions, push-to-talk state machine, and the real limits of wake words/background listening (Siri via App Intents). Use when writing or reviewing capture, transcription, speech output, or Siri/Shortcuts entry points.
---

# Voice interaction for JARVIS

Load `speech-recognition` for Speech framework API detail. This skill fixes the **product
shape and the constraints** so we never promise something iOS cannot do.

## What iOS allows (be honest in UI and docs)

* **No always-on custom wake word** for third-party apps, and no continuous background
  microphone. JARVIS listens only while the app is in the foreground *and* the user started it.
* Native hands-free entry points that **do** work: **"Hey Siri, … JARVIS"** via `AppShortcutsProvider`
  phrases (App Intents), the **Action Button**, Lock Screen/Control Center controls, Shortcuts
  automations. Intents that need the microphone or file access use `openAppWhenRun = true`.
* So the model is: *tap (or Siri phrase) → listen → act → speak result*. Say this in the README.

## Permissions (Info.plist, fail gracefully)

`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription` — plain-language purpose,
mention on-device processing. Request lazily on first mic tap, never at launch. Denied/restricted →
explain and offer typed commands; the app must be fully usable by text.

## Recognition

* `SFSpeechRecognizer(locale:)`; require `supportsOnDeviceRecognition` and set
  `request.requiresOnDeviceRecognition = true`. If unsupported for the locale: **disable voice**
  with an explanation (never silently use server recognition — it would send audio to Apple servers).
* `shouldReportPartialResults = true` for live text; add `contextualStrings` with authorized
  folder names for better recall of "Downloads", "Taxes 2025".
* iOS 26+: prefer `SpeechAnalyzer` + `SpeechTranscriber` (on-device, better long-form) behind
  `#available`, keep `SFSpeechRecognizer` as the fallback. Same `Transcriber` protocol for both.
* End of utterance = `isFinal`, or ~1.2 s silence after a non-empty partial, or user taps stop.
  Hard cap 30 s.
* Audio engine rules: install the tap once per start, `removeTap` + `stop()` on every exit path
  (error, cancel, interruption), `inputNode.outputFormat(forBus: 0)` for the tap format,
  `AVAudioSession` category `.playAndRecord`, mode `.measurement`, options `[.duckOthers]`
  while listening; deactivate with `.notifyOthersOnDeactivation` after.

## Speech output

* `AVSpeechSynthesizer` (on-device). Voice: `AVSpeechSynthesisVoice(language:)`, prefer
  `.enhanced`/`.premium` quality if installed. Keep the synthesizer instance alive (a local
  variable is deallocated mid-sentence).
* **Never talk over the user:** stop speaking (`stopSpeaking(at: .immediate)`) before listening.
* Short, factual, spoken-friendly: "Organized 42 files in Downloads. 3 were skipped. Say 'undo'
  to reverse it." No file names read aloud by default (privacy in public); show them on screen.
* Handle `AVAudioSession.interruptionNotification` (call, Siri): cancel listening cleanly.

## State machine

`idle → requestingPermission → listening → thinking(parse) → acting(progress) → speaking → idle`
with `failed(reason)` reachable from any state. One owner (`@MainActor` engine); UI only renders
state. Every transition is testable without audio by injecting a fake `Transcriber` /
`Speaker`.

## Command pipeline

transcript → `CommandParser` (deterministic) → [`.unknown` → on-device LLM mapping, see
`jarvis-on-device-ai`] → `JarvisCommand` → engine action → spoken + visual summary.
Destructive-sounding utterances ("delete", "remove", "erase") are **refused out loud** with the
explanation that JARVIS never deletes, and an offer to move to a folder instead.

## Testing

* Pure logic (parser, folder-name matching, summary phrasing, state machine) → `swift test` on Linux.
* Audio/speech hardware paths → compile-checked in CI, verified manually on a phone; list each
  unverified path in `docs/LIMITATIONS.md`.
