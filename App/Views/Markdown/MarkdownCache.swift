import Foundation
@preconcurrency import MarkdownUI

/// LRU cache of parsed markdown, keyed by the row that owns it.
///
/// `MarkdownContent.init(_:)` parses eagerly, so caching keeps settled rows
/// from reparsing on every scroll pass and on unrelated view updates. An entry
/// is reparsed when its source string changes.
@MainActor
final class MarkdownCache {
    static let shared = MarkdownCache(capacity: 200)

    /// A streaming row is reparsed no more often than this.
    private static let partialInterval: Duration = .milliseconds(100)

    private struct Entry {
        let source: String
        let value: MarkdownContent
        var sequence: UInt64
    }

    private let capacity: Int
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private var partialAt: [String: ContinuousClock.Instant] = [:]

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Parsed markdown for a settled row, reparsed when the source changes.
    func content(forKey key: String, source: String) -> MarkdownContent {
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        return store(key: key, source: source)
    }

    /// Parsed markdown for a streaming row, reparsed at most ten times a second.
    /// When the source changes faster than that, the previous parse is returned
    /// until the interval passes, then the latest source is parsed.
    func partial(forKey key: String, source: String) async -> MarkdownContent {
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        if let at = partialAt[key] {
            let elapsed = ContinuousClock.now - at
            if elapsed < Self.partialInterval {
                do {
                    try await Task.sleep(for: Self.partialInterval - elapsed)
                } catch {
                    return entries[key]?.value ?? MarkdownContent("")
                }
            }
        }
        if Task.isCancelled {
            return entries[key]?.value ?? MarkdownContent("")
        }
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        partialAt[key] = ContinuousClock.now
        return store(key: key, source: source)
    }

    private func store(key: String, source: String) -> MarkdownContent {
        let parsed = MarkdownSource.content(source)
        sequence += 1
        entries[key] = Entry(source: source, value: parsed, sequence: sequence)
        evictIfNeeded()
        return parsed
    }

    private func touch(key: String) -> MarkdownContent {
        sequence += 1
        entries[key]?.sequence = sequence
        return entries[key]?.value ?? MarkdownContent("")
    }

    private func evictIfNeeded() {
        guard entries.count > capacity else { return }
        let toRemove = entries.count - capacity
        let oldest = entries.sorted { $0.value.sequence < $1.value.sequence }
            .prefix(toRemove)
            .map(\.key)
        for key in oldest {
            entries.removeValue(forKey: key)
            partialAt.removeValue(forKey: key)
        }
    }
}
