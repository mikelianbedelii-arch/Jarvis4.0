import Foundation

public enum SkipReason: String, Codable, Sendable, CaseIterable {
    case hidden, symlink, package, cloudPlaceholder, tooRecent, unreadable, tooDeep
    case limitReached, invalidName, notRegularFile
}

public struct SkippedItem: Sendable, Equatable, Codable {
    public let path: String
    public let reason: SkipReason
}

public struct ScanOptions: Sendable {
    public var maxDepth: Int
    public var maxEntries: Int
    /// Files modified more recently than this many seconds are skipped (probably still being written).
    public var minimumAge: TimeInterval
    public var now: Date?
    public var maxRecordedSkips: Int

    public init(maxDepth: Int = 12, maxEntries: Int = 20_000, minimumAge: TimeInterval = 120,
                now: Date? = nil, maxRecordedSkips: Int = 200) {
        self.maxDepth = maxDepth
        self.maxEntries = maxEntries
        self.minimumAge = minimumAge
        self.now = now
        self.maxRecordedSkips = maxRecordedSkips
    }
}

public struct ScanResult: Sendable {
    public var entries: [FileEntry] = []
    public var directories: [SafeRelativePath] = []
    public var skipped: [SkippedItem] = []
    public var skipCounts: [SkipReason: Int] = [:]
    public var truncated = false

    public var totalSkipped: Int { skipCounts.values.reduce(0, +) }
}

/// Recursive, cancellable, bounded discovery of regular files under an authorized root.
/// Never follows symlinks, never descends into packages, never reads file contents.
public struct FileScanner: Sendable {
    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "xcodeproj", "xcworkspace", "playground",
        "photoslibrary", "pages", "numbers", "key", "rtfd", "band", "logicx", "sparsebundle",
        "appex", "xctest", "kext", "component", "vst",
    ]

    private let fileSystem: any FileSystem

    public init(fileSystem: any FileSystem = LocalFileSystem()) {
        self.fileSystem = fileSystem
    }

    public func scan(root: URL, options: ScanOptions = ScanOptions()) async throws -> ScanResult {
        var result = ScanResult()
        let now = options.now ?? Date()
        var stack: [(url: URL, components: [String], depth: Int)] = [(root, [], 0)]

        func skip(_ display: String, _ reason: SkipReason) {
            result.skipCounts[reason, default: 0] += 1
            if result.skipped.count < options.maxRecordedSkips {
                result.skipped.append(SkippedItem(path: display, reason: reason))
            }
        }

        while let current = stack.popLast() {
            try Task.checkCancellation()
            let children: [URL]
            do {
                children = try fileSystem.contents(of: current.url).sorted { $0.lastPathComponent < $1.lastPathComponent }
            } catch {
                skip(current.components.joined(separator: "/"), .unreadable)
                continue
            }

            var subdirectories: [(URL, [String])] = []
            for child in children {
                let name = child.lastPathComponent
                let display = (current.components + [name]).joined(separator: "/")

                if name.hasPrefix(".") {
                    skip(display, name.hasSuffix(".icloud") && name.count > 8 ? .cloudPlaceholder : .hidden)
                    continue
                }
                let components = current.components + [name]
                guard let relative = try? SafeRelativePath(components: components) else {
                    skip(display, .invalidName)
                    continue
                }

                switch fileSystem.kind(of: child) {
                case .symlink:
                    skip(display, .symlink)
                case .directory:
                    if Self.packageExtensions.contains(NameParts.split(name).ext.lowercased()) {
                        skip(display, .package)
                    } else if current.depth + 1 > options.maxDepth {
                        skip(display, .tooDeep)
                    } else {
                        result.directories.append(relative)
                        subdirectories.append((child, components))
                    }
                case .file:
                    guard let attrs = try? fileSystem.attributes(of: child) else {
                        skip(display, .unreadable)
                        continue
                    }
                    if let modified = attrs.modified, now.timeIntervalSince(modified) < options.minimumAge {
                        skip(display, .tooRecent)
                        continue
                    }
                    if result.entries.count >= options.maxEntries {
                        result.truncated = true
                        skip(display, .limitReached)
                        continue
                    }
                    result.entries.append(FileEntry(path: relative, size: attrs.size,
                                                    modified: attrs.modified, created: attrs.created))
                case .other:
                    skip(display, .notRegularFile)
                case .missing:
                    skip(display, .unreadable)
                }
            }
            // Reverse so the stack pops directories in alphabetical order (deterministic output).
            for sub in subdirectories.reversed() {
                stack.append((sub.0, sub.1, current.depth + 1))
            }
        }
        result.entries.sort { $0.path.string < $1.path.string }
        result.directories.sort { $0.string < $1.string }
        return result
    }
}
