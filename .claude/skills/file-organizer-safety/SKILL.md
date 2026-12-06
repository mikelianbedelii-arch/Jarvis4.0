---
name: file-organizer-safety
description: Non-negotiable safety rules and design for JARVIS's autonomous file organization — never delete or overwrite, write-ahead operation journal, batch undo, collision-free naming, root containment, name sanitization, crash recovery, and the test matrix. Use when writing or reviewing any code that renames, moves, creates folders, plans an organization, or implements history/undo.
---

# File organizer safety contract

JARVIS acts **without asking the user to confirm each destination**. That autonomy is only
acceptable because every action is non-destructive, contained, journaled and reversible.
These are invariants, not preferences. A change that weakens one is a bug.

## Invariants

1. **Never delete.** The only removal ever allowed is `removeEmptyDirectory` for a folder that
   *this batch created* and that is still empty, during undo. No `removeItem` on files — ever.
2. **Never overwrite.** Destination exists → choose a free name (`Report (2).pdf`, `(3)`…).
   `moveItem` failing on an existing destination is the last line of defence, not the plan.
3. **Containment.** Every source and destination, after standardization and symlink resolution,
   must be inside the authorized root that owns the batch. Reject `..`, absolute paths,
   empty/`.` components, NUL/control characters, and symlinks.
4. **Journal first.** Write `planned` → perform → write `applied`/`failed`. A crash leaves
   evidence that `reconcile()` can resolve (source gone + destination present ⇒ applied).
5. **Everything is undoable** as a batch (one voice command = one batch), newest first.
   Undo never overwrites: if the original name is now taken, restore to a free name and say so.
6. **Per-file errors never abort the batch** and never roll back successful moves silently.
7. **Untrusted inputs.** File names, file *contents*, OCR text and LLM output are untrusted.
   They may influence a *name* or *folder label* only after sanitization/validation; they
   never choose a path outside the root, never run code, never trigger another action.
8. **Preview and execution share one pure planner.** `OrganizerService.makePlan` (scan → propose → `PlanBuilder.build`) has no side effects; the preview screen shows exactly that plan and `OrganizerExecutor` applies it. The executor re-validates every operation against the disk at execution time (source still exists, containment, late name collisions), so a stale preview can never overwrite anything.
9. **No network.** File contents never leave the device. No analytics, no cloud LLM.

## Data model (see `Packages/JarvisCore`)

* `OperationRecord { id, batchID, rootID, kind: createFolder|move, source?, destination, status, date, note }`
  with **root-relative** paths (absolute container paths can change between launches).
* `JournalEvent`: `batchStarted`, `operationPlanned`, `operationApplied`, `operationFailed`,
  `batchFinished`, `batchUndone`, `undoOperation…`. Append-only JSON Lines, one `write` per line,
  `fsync` at batch boundaries. Corrupt trailing line is ignored, never fatal.
* Naming: `NameSanitizer` strips `/ : \ NUL` and control chars, trims dots/spaces, collapses
  whitespace, limits length (≤ 120 chars **including** extension, preserve extension), falls back
  to the original name when the result is empty. Folder labels: ≤ 3 levels, each sanitized.

## Planning rules

* Only rename when the current name is *generic* (`IMG_1234`, `Screenshot…`, `scan0003`,
  `Untitled`, `download (3)`) or the proposal is high-confidence. Keep good names.
* Keep the original extension; never change a file's type.
* Do not move a file that is already in its target folder with an acceptable name (idempotent:
  running the same command twice must produce **zero** operations the second time).
* Resolve collisions across the *whole plan* (two files proposing the same name) before executing.
* Skip: hidden files, packages, symlinks, iCloud placeholders, and files modified within
  `minimumAge` seconds (probably still downloading/being written).

## Test matrix (all must exist before shipping a change here)

| Case | Expectation |
|---|---|
| destination exists | unique suffix, original untouched |
| two plan items, same target name | distinct names |
| `../../etc/x`, `/abs`, `a/./b`, NUL, 10 000-char name | rejected/sanitized |
| symlink inside root pointing outside | skipped |
| execute then undo | tree identical to the start (names, content) |
| undo when original name now taken | restored under free name, reported |
| undo when file was since moved by user | skipped, reported, no error |
| crash between `planned` and `applied` | `reconcile()` yields the right status |
| run organize twice | second run = 0 operations |
| one file unreadable | others still moved; failure recorded |
| journal with truncated last line | loads; previous batches intact |
| property: no operation ever lands outside root | holds for random plans |

## Review checklist

- [ ] No `removeItem`/`trashItem`/`replaceItem*`/`copyItem` onto an existing path.
- [ ] Every path comes from `SafeRelativePath`, not string concatenation.
- [ ] Executor takes a `FileSystem`; tests use real temp dirs.
- [ ] Spoken/visible result states what *actually* happened, including failures and skips.
