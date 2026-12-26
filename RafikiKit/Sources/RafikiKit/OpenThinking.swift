/// Which thinking boxes of one transcript are open.
///
/// The block being streamed changes its id when it settles, so a box opened
/// while the agent is still thinking is found again by the block before it.
public struct OpenThinking: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var id: String
        public var isAssistant: Bool
        public var isPartial: Bool

        public init(id: String, isAssistant: Bool, isPartial: Bool) {
            self.id = id
            self.isAssistant = isAssistant
            self.isPartial = isPartial
        }
    }

    private struct Streaming: Equatable, Sendable {
        var id: String
        var previousID: String?
    }

    private var ids: Set<String> = []
    private var streaming: Streaming?

    public init() {}

    public func contains(_ id: String) -> Bool {
        ids.contains(id) || streaming?.id == id
    }

    /// Opens the box of the row `id`, or closes it.
    public mutating func toggle(_ id: String, in rows: [Row]) {
        if streaming?.id == id {
            streaming = nil
        } else if ids.remove(id) != nil {
            return
        } else if let index = rows.firstIndex(where: { $0.id == id }), rows[index].isPartial {
            streaming = Streaming(id: id, previousID: index > 0 ? rows[index - 1].id : nil)
        } else {
            ids.insert(id)
        }
    }

    /// Moves an open streamed box to the id its block settled under.
    public mutating func rowsChanged(_ rows: [Row]) {
        guard let streaming else { return }
        var following = rows[...]
        if let previousID = streaming.previousID {
            guard let index = rows.lastIndex(where: { $0.id == previousID }) else {
                self.streaming = nil
                return
            }
            following = rows[(index + 1)...]
        }
        guard let settled = following.first(where: \.isAssistant), !settled.isPartial else { return }
        ids.insert(settled.id)
        self.streaming = nil
    }
}
