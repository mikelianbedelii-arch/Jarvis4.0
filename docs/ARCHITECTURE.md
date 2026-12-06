# JARVIS architecture

JARVIS is a native SwiftUI iPhone app (iOS 17+, Foundation Models on iOS 26+). Logic that can be
platform-independent lives in `Packages/JarvisCore` (Swift 6, tested on Linux and macOS); the app
target is a thin adapter over Apple frameworks.

```
 voice / text / Siri / Shortcuts
            │
   SpeechRecognizer (on-device)        App Intents (OrganizeFiles, UndoLast, TellJarvis)
            │                                         │
            └──────────────►  CommandParser  ◄────────┘          JarvisCore (pure, tested)
                              (closed grammar: JarvisCommand)
                                      │
                               JarvisServices  (app: composition root, one-operation-at-a-time gate)
                    ┌─────────────────┼──────────────────────┐
              BookmarkStore      OrganizerService        UndoEngine / JournalReconciler
          (security-scoped        scan → propose → plan → execute
           bookmarks, actor)       │        │       │        │
                                   │   FileProposer │   OrganizerExecutor ──► OperationJournal (JSONL, write-ahead)
                         FileScanner   (app: OnDeviceProposer)  │
                                   │        │               FileSystem protocol
                                   │   ContentExtractor      (no delete / replace / copy)
                                   │   PDFKit · Vision OCR         │
                                   │   FoundationModels ─┐   CoordinatedFileSystem (NSFileCoordinator)
                                   │   NaturalLanguage ──┼─► RawProposal ─► ProposalValidator ─► FileProposal
                                   │   rules (metadata) ─┘            (models propose, validators dispose)
                                   └──────────────► PlanBuilder (pure) ─► OrganizationPlan ─► preview UI
```

## Safety contract (enforced in code, covered by tests)

| Rule | Where | How it is enforced |
|---|---|---|
| Never delete or overwrite | `FileSystem` protocol | There is no delete/replace/copy method to call. `moveItem` throws if the destination exists (lstat check, also catches dangling symlinks). Name collisions get a unique name (`NameSanitizer.uniqueFileName`). The only removal is `rmdir` of an *empty* folder that the same batch created (undo). |
| Journal before acting; undoable | `OperationJournal`, `OrganizerExecutor`, `UndoEngine` | `planned` record is written before each operation, `applied`/`failed` after. One command = one batch = one undo step. Crashes are resolved by `JournalReconciler` from what is actually on disk. |
| Only authorized folders | `BookmarkStore`, `SafeRelativePath`, `Containment` | Access exists only through persistent security-scoped bookmarks. Every path is a validated root-relative `SafeRelativePath`; symlinks are never followed; containment is re-checked on the canonical path before every operation. Folders that contain JARVIS's own data are refused. |
| Models only propose | `ProposalValidator`, `ProposalMerger`, `LabelCanonicalizer` | Model/OCR output is `RawProposal` (strings). It becomes a closed category, ≤3 sanitized folder levels, a sanitized ≤80-byte title, a plausible date and a clamped confidence. The file extension decides the category; a meaningful existing file name is never renamed by a model. |
| Confidential by default | whole app | No networking APIs anywhere (`scripts/ci/privacy-guards.sh` fails CI otherwise). Speech recognition refuses to run unless on-device recognition is available. |

## Capability ladder for understanding files

1. **Foundation Models** (iOS 26+, Apple Intelligence devices): `@Generable` `FilingSuggestion` from a ≤2,500-character excerpt.
2. **NaturalLanguage + heuristics**: first heading, frequent organization name, explicit dates (`TextInsights`).
3. **Rules**: extension → category, generic-name detection, timestamps from file metadata.

Text comes from plain files directly, from PDFs through PDFKit, and from scanned PDFs and images through
Vision OCR (always on-device). Each file is time-boxed, and only the first 150 analyzable files per run are
analyzed; the rest use rung 3.

## Threading

`BookmarkStore`, `OperationJournal`, `OperationGate` and `PreparationState` are actors. `JarvisEngine` is a
`@MainActor @Observable` state machine that only sequences calls and publishes state. File work runs off the
main actor and holds security-scoped access for the whole scan → plan → execute (or undo) operation.
The app target compiles in Swift 5 mode with complete strict-concurrency checking (warnings); JarvisCore is Swift 6.
