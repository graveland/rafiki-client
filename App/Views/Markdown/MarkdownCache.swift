import Foundation
import RafikiKit

/// LRU cache of parsed markdown, keyed by the row that owns it.
///
/// `ChatDocument.init(markdown:)` parses eagerly, so caching keeps settled rows
/// from reparsing on every scroll pass and on unrelated view updates. An entry
/// is reparsed when its source string changes.
@MainActor
final class MarkdownCache {
    static let shared = MarkdownCache(capacity: 200)

    private struct Entry {
        let source: String
        let value: ChatDocument
        var sequence: UInt64
    }

    private let capacity: Int
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private var throttles: [String: PartialParseThrottle] = [:]

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Parsed markdown for a settled row, reparsed when the source changes.
    func content(forKey key: String, source: String) -> ChatDocument {
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        return store(key: key, source: source)
    }

    /// Parsed markdown for a streaming row, reparsed at most ten times a second.
    /// When the source changes faster than that, the previous parse is returned
    /// until the interval passes, then the latest source is parsed.
    func partial(forKey key: String, source: String) async -> ChatDocument {
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        var throttle = throttles[key] ?? PartialParseThrottle()
        if let wait = throttle.wait(from: ContinuousClock.now) {
            do {
                try await Task.sleep(for: wait)
            } catch {
                return entries[key]?.value ?? ChatDocument()
            }
        }
        if Task.isCancelled {
            return entries[key]?.value ?? ChatDocument()
        }
        if let entry = entries[key], entry.source == source {
            return touch(key: key)
        }
        throttle.parsed(at: ContinuousClock.now)
        throttles[key] = throttle
        return store(key: key, source: source)
    }

    private func store(key: String, source: String) -> ChatDocument {
        let parsed = ChatDocument(markdown: source)
        sequence += 1
        entries[key] = Entry(source: source, value: parsed, sequence: sequence)
        evictIfNeeded()
        return parsed
    }

    private func touch(key: String) -> ChatDocument {
        sequence += 1
        entries[key]?.sequence = sequence
        return entries[key]?.value ?? ChatDocument()
    }

    private func evictIfNeeded() {
        guard entries.count > capacity else { return }
        let toRemove = entries.count - capacity
        let oldest = entries.sorted { $0.value.sequence < $1.value.sequence }
            .prefix(toRemove)
            .map(\.key)
        for key in oldest {
            entries.removeValue(forKey: key)
            throttles.removeValue(forKey: key)
        }
    }
}
