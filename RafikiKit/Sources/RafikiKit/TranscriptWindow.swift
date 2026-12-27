/// The part of a transcript that is laid out: the newest rows, and older ones a
/// page at a time as the reader scrolls up.
///
/// Every row in it has its real height, so the end of the list is where the
/// scroll view thinks it is. A list that lays rows out on demand guesses, and
/// after a wrong guess it shows an empty screen.
public struct TranscriptWindow: Equatable, Sendable {
    public static let page = 80

    private var firstID: String?

    public init() {}

    /// The index of the first row to lay out.
    public func start(in ids: [String]) -> Int {
        firstID.flatMap { ids.firstIndex(of: $0) } ?? max(0, ids.count - Self.page)
    }

    /// Keeps the first row in place while the reader is further up. At the bottom it
    /// drops the rows that piled up above.
    public mutating func rowsChanged(_ ids: [String], following: Bool) {
        let start = start(in: ids)
        let shown = ids.count - start
        if following, shown > 3 * Self.page || (shown < Self.page && start > 0) {
            firstID = ids[max(0, ids.count - Self.page)]
        } else {
            firstID = ids.isEmpty ? nil : ids[start]
        }
    }

    /// Lays out rows from `id` on, for a jump to it. False when the transcript does not hold it.
    public mutating func reveal(_ id: String, in ids: [String]) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        if index < start(in: ids) { firstID = ids[max(0, index - 5)] }
        return true
    }

    /// Adds a page above. False when every row is laid out already.
    public mutating func showOlder(_ ids: [String]) -> Bool {
        let start = start(in: ids)
        guard start > 0 else { return false }
        firstID = ids[max(0, start - Self.page)]
        return true
    }
}
