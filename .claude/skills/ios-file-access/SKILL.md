---
name: ios-file-access
description: Persistent access to user-chosen folders on iOS — security-scoped bookmarks, SwiftUI fileImporter for folders, resolving stale bookmarks, balanced start/stopAccessingSecurityScopedResource, recursive enumeration, NSFileCoordinator moves, iCloud placeholders and File Provider limits. Use whenever JARVIS code reads, lists, renames or moves files outside the app sandbox, or stores/restores folder permissions.
---

# iOS file access for JARVIS

iOS has **no full-disk access**. An app can touch only (a) its own sandbox and (b) locations the
user explicitly granted through the document picker. A *folder* granted once can be remembered
forever with a **security-scoped bookmark**. "Recursively discover all authorized files" therefore
means: everything under the folders the user has granted — nothing else. Never claim more.

## 1. Granting a folder

```swift
.fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
    guard case .success(let url) = result else { return }
    Task { try await folderStore.add(url) }
}
```

The returned URL is already security-scoped. Access is **not** granted until
`url.startAccessingSecurityScopedResource()` returns (it may return `false` for URLs inside
your own container — that is not an error; still call `stop…` only if it returned `true`).

## 2. Persisting (iOS differs from macOS)

* iOS bookmark creation uses **no** `.withSecurityScope` option (macOS only). Use
  `try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)`
  **while access is started**, and resolve with
  `URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)`.
* If `stale == true`: start access, create fresh bookmark data from the resolved URL, overwrite
  the stored copy. Never drop the entry on staleness.
* If resolution *throws* (volume unmounted, folder deleted/renamed away, iCloud signed out): keep
  the entry, mark it `unavailable`, tell the user which folder and why. Never silently delete it.
* Store `[AuthorizedFolder]` (`id`, `displayName`, `bookmarkData`, `addedAt`) as JSON in
  Application Support with `FileProtectionType.completeUntilFirstUserAuthentication` (background
  intents must still work when the phone is locked after first unlock). Exclude from backup:
  bookmarks are device-specific.
* De-duplicate on add: resolve existing bookmarks and compare standardized paths /
  `URLResourceKey.fileResourceIdentifierKey`.

## 3. Using a folder (balanced access)

```swift
let started = root.startAccessingSecurityScopedResource()
defer { if started { root.stopAccessingSecurityScopedResource() } }
// scan + move everything inside this scope; children inherit the root's access
```

* Hold access for the **whole** operation (scan → plan → execute → undo), not per file.
* Child URLs derived from the root (`appendingPathComponent`, enumerator results) inherit access.
  Separately resolved bookmarks do not.
* Do the work off the main actor; access is per-process, not per-thread.

## 4. Enumeration

```swift
let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    .contentModificationDateKey, .creationDateKey, .typeIdentifierKey, .isPackageKey,
    .ubiquitousItemDownloadingStatusKey]
let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, err in /* record, continue */ true })
```

* **Never follow symlinks** (record and skip) — a link could point outside the granted root.
* Cap depth/count/time and make the loop cancellable (`Task.checkCancellation()`).
* iCloud Drive items not yet downloaded: check `ubiquitousItemDownloadingStatusKey`; skip and
  report them (`startDownloadingUbiquitousItem(at:)` is opt-in and slow). Do not read them blindly.
* Third-party File Providers (Dropbox, Drive…) may be slow or reject bulk moves: handle per-file
  errors, never abort the whole batch.
* Photos library is **not** a folder. It needs PhotoKit and is out of scope for file moves.

## 5. Coordinated moves

Wrap each move in `NSFileCoordinator` so iCloud/providers see a proper rename, not delete+create:

```swift
var coordError: NSError?
coordinator.coordinate(writingItemAt: src, options: .forMoving,
                       writingItemAt: dst, options: .forReplacing, error: &coordError) { s, d in
    try? FileManager.default.moveItem(at: s, to: d)   // capture the real error instead of try?
}
```

* Block-based and synchronous: call it from a detached/background task, never the main thread.
* `moveItem` **fails if the destination exists**. That is the behaviour we want (see
  `file-organizer-safety`). Never replace to "make it work".
* Restrict every destination to the same granted root → same volume/provider → atomic rename.

## 6. Testing without a device

* Put all FileManager calls behind the `FileSystem` protocol in `JarvisCore`; test with real
  temp directories on Linux and macOS (`swift test`).
* The picker and bookmark round trip need a simulator/device. In CI, round-trip a bookmark for a
  temp directory (works in the simulator); the picker UI itself stays *unverified until manual
  device testing* — say so in `docs/LIMITATIONS.md`.

## Pitfalls checklist

- [ ] `stop…` only when `start…` returned true; always in `defer`.
- [ ] Bookmark made while access was active; refreshed when stale.
- [ ] No path built from untrusted strings without `SafeRelativePath` validation.
- [ ] Destination re-validated to be inside the root *after* standardizing (`..`, symlinks).
- [ ] Errors are per file; partial progress is journaled before it can be lost.
