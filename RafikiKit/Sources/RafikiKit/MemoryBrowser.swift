import Foundation
import Observation
import RafikiSDK

/// One node of the memory tree. A node can be a memory, have memories below it, or both.
public struct MemoryNode: Identifiable, Equatable, Hashable, Sendable {
    public let path: String
    public let isMemory: Bool
    /// The memories below this node, without itself.
    public let below: Int
    public let depth: Int

    public var id: String { path }
    public var label: String { path.split(separator: ".").last.map(String.init) ?? path }

    init(_ row: Rafiki_V1_MemoryPath, depth: Int) {
        path = row.path
        isMemory = row.memory
        below = Int(row.memories) - (row.memory ? 1 : 0)
        self.depth = depth
    }
}

/// The memories of a server: a tree that is read level by level, and a search through all of it.
@MainActor @Observable
public final class MemoryBrowser {
    public struct Hit: Identifiable, Equatable, Sendable {
        public let path: String
        public let text: String
        public var id: String { path }
    }

    public var query = ""
    public private(set) var nodes: [MemoryNode] = []
    public private(set) var expanded: Set<String> = []
    public private(set) var hits: [Hit] = []
    /// The query that `hits` answer, or empty while the tree is shown.
    public private(set) var searched = ""
    public private(set) var isLoading = false
    public private(set) var isLoaded = false
    public private(set) var error: String?

    /// Tells an answer to the last question from one that comes late.
    private var generation = 0
    private let client: RafikiClient
    /// Every memory that was opened, so that typed text is still there on the way back to it.
    @ObservationIgnored private var editors: [String: MemoryEditor] = [:]

    public init(client: RafikiClient) { self.client = client }

    public func editor(for path: String) -> MemoryEditor {
        if let editor = editors[path] { return editor }
        let editor = MemoryEditor(client: client, path: path)
        editors[path] = editor
        return editor
    }

    public func newMemory(below path: String) -> MemoryEditor {
        MemoryEditor(client: client, below: path)
    }

    /// Whether text was typed for this memory and not saved.
    public func isUnsaved(_ path: String) -> Bool { editors[path]?.hasChanges == true }

    /// Follows a memory that was made, moved or deleted: `path` is where it is now, or nil.
    public func changed(_ old: String?, to path: String?) async {
        if let old { editors[old] = nil }
        if let path {
            query = ""
            await reveal(path)
        } else {
            await reload()
        }
    }

    /// Reads the search or, without one, the tree with everything that is open in it.
    public func reload() async {
        generation += 1
        let mine = generation
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            if query.isEmpty {
                let tree = try await level("", depth: 0, open: expanded)
                guard mine == generation else { return }
                nodes = tree
                expanded.formIntersection(tree.map(\.path))
                hits = []
            } else {
                let found = try await MemoryCalls.search(client, query)
                guard mine == generation else { return }
                hits = found.map { Hit(path: $0.path, text: SearchText.readable($0.snippet)) }
            }
            searched = query
            isLoaded = true
            error = nil
        } catch {
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            self.error = ConversationSearch.message(error)
        }
    }

    public func toggle(_ path: String) async {
        if expanded.remove(path) == nil {
            expanded.insert(path)
            await reload()
        } else {
            nodes.removeAll { $0.path.hasPrefix(path + ".") }
        }
    }

    /// Opens every level above a memory, so that its row is in the tree.
    public func reveal(_ path: String) async {
        var parent = path[...]
        while let dot = parent.lastIndex(of: ".") {
            parent = parent[..<dot]
            expanded.insert(String(parent))
        }
        await reload()
    }

    private func level(_ prefix: String, depth: Int, open: Set<String>) async throws -> [MemoryNode] {
        var rows: [MemoryNode] = []
        for row in try await MemoryCalls.children(client, of: prefix) where row.memories > 0 {
            let node = MemoryNode(row, depth: depth)
            rows.append(node)
            if node.below > 0, open.contains(node.path) {
                rows += try await level(node.path, depth: depth + 1, open: open)
            }
        }
        return rows
    }
}

/// One memory, read and edited, or a new one.
@MainActor @Observable
public final class MemoryEditor {
    /// The largest text the daemon stores.
    public static let limit = 16 * 1024

    public private(set) var row: Rafiki_V1_MemoryRow?
    public private(set) var isEditing = false
    public private(set) var isBusy = false
    public private(set) var error: String?
    /// Another change was saved while this one was typed. The typed text stays.
    public private(set) var hasConflict = false
    public var body = ""
    public var path: String

    public let isNew: Bool
    private let client: RafikiClient

    public init(client: RafikiClient, path: String) {
        self.client = client
        self.path = path
        isNew = false
    }

    /// A new memory. `below` is where the operator was when they asked for it.
    public init(client: RafikiClient, below: String) {
        self.client = client
        path = below.isEmpty ? "" : below + "."
        isNew = true
        isEditing = true
    }

    public var size: Int { body.utf8.count }
    public var hasChanges: Bool {
        isEditing && (isNew ? !body.isEmpty : !body.utf8.elementsEqual((row?.body ?? "").utf8))
    }
    public var canSave: Bool {
        !isBusy && hasChanges && size <= Self.limit && !hasConflict
            && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!isNew || Self.isKey(path))
    }

    /// Labels of letters, digits, `_` and `-` with dots between them, at least two of them.
    static func isKey(_ path: String) -> Bool {
        let labels = path.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count > 1
            && labels.allSatisfy { label in
                !label.isEmpty
                    && label.unicodeScalars.allSatisfy {
                        $0.isASCII
                            && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "_"
                                || $0 == "-")
                    }
            }
    }

    public func load() async {
        guard !isNew, !isEditing else { return }
        _ = await run { [client, path] in try await MemoryCalls.get(client, path) }
    }

    public func edit() {
        guard let row else { return }
        body = row.body
        isEditing = true
        error = nil
    }

    /// Gives up what was typed and shows what is stored now.
    public func cancel() async {
        isEditing = false
        hasConflict = false
        error = nil
        await load()
    }

    /// Stores the text, unless the memory changed since it was read.
    public func save() async -> Bool {
        guard canSave else { return false }
        // A put replaces the whole row, so everything that was read goes back with it.
        let request = Rafiki_V1_PutMemoryRequest.with {
            $0.path = path
            $0.body = body
            $0.expectVersion = row?.version ?? 0
            if let row {
                $0.expectMemoryID = row.id
                $0.metaJson = row.metaJson
                if row.hasValidUntil { $0.validUntil = row.validUntil }
            }
        }
        let saved = await run { [client] in try await MemoryCalls.put(client, request) }
        if saved {
            isEditing = false
        } else if !isNew {
            await checkForConflict()
        }
        return saved
    }

    public func move(to new: String) async -> Bool {
        guard let row, Self.isKey(new) else {
            error = "A name is at least two words with a dot between them, such as user.tools."
            return false
        }
        let (from, id) = (path, row.id)
        let moved = await run { [client] in try await MemoryCalls.move(client, from: from, to: new, id: id) }
        if moved { path = new }
        return moved
    }

    public func delete() async -> Bool {
        let (path, before) = (path, row)
        return await run { [client] in
            try await MemoryCalls.delete(client, path)
            return before
        }
    }

    private func checkForConflict() async {
        let now = try? await MemoryCalls.get(client, path)
        if let now, now.version != row?.version {
            hasConflict = true
            error = "This memory was changed somewhere else. Copy your text, then cancel to see the new one."
        }
    }

    /// Runs one call that answers with the memory as it is afterwards.
    private func run(_ call: @Sendable () async throws -> Rafiki_V1_MemoryRow?) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            row = try await call()
            error = nil
            return true
        } catch {
            if !(error is CancellationError) { self.error = Self.text(error) }
            return false
        }
    }

    static func text(_ error: any Error) -> String {
        guard let error = error as? RafikiError else { return error.localizedDescription }
        if error.reason == "memory_pending_locked" {
            return "An agent has proposed a change to this memory. Approve or reject that first."
        }
        switch error.kind {
        case .other(.alreadyExists): return "There is already a memory with this name."
        case .other(.notFound): return "This memory was deleted."
        default: return error.message
        }
    }
}

/// The memories that were deleted, and bringing them back.
@MainActor @Observable
public final class MemoryTrash {
    /// Without what a move leaves behind: that memory still exists under its new name.
    public private(set) var entries: [Rafiki_V1_MemoryTrashEntry] = []
    public private(set) var hasMore = false
    public private(set) var isLoading = false
    public private(set) var isLoaded = false
    public private(set) var error: String?
    public private(set) var isRestoring = false

    private var cursor = ""
    private var generation = 0
    private let client: RafikiClient

    public init(client: RafikiClient) { self.client = client }

    public func load() async { await read(more: false) }

    public func loadMore() async {
        guard hasMore, !isLoading else { return }
        await read(more: true)
    }

    /// How many of the listed memories were deleted together with this one.
    public func together(with entry: Rafiki_V1_MemoryTrashEntry) -> Int {
        entry.batchID.isEmpty ? 1 : entries.count { $0.batchID == entry.batchID }
    }

    /// Restores one memory, or all that were deleted with it. Either everything comes back or
    /// nothing does.
    public func restore(_ entry: Rafiki_V1_MemoryTrashEntry, withBatch: Bool = false) async -> Bool {
        guard !isRestoring else { return false }
        isRestoring = true
        defer { isRestoring = false }
        var problem: String?
        do {
            let conflicts = try await MemoryCalls.restore(client, entry, withBatch: withBatch)
            if !conflicts.isEmpty { problem = Self.text(conflicts) }
        } catch {
            problem = MemoryEditor.text(error)
        }
        await load()
        if let problem { error = problem }
        return problem == nil
    }

    static func text(_ conflicts: [Rafiki_V1_MemoryConflict]) -> String {
        let reasons = conflicts.prefix(5).map { conflict in
            let name = conflict.path.isEmpty ? conflict.id : conflict.path
            return switch conflict.kind {
            case .occupied: "there is a memory named \(name) again"
            case .pending: "\(name) has a proposal that waits for approval"
            case .diverged: "\(name) has changed since"
            case .cap: "it is too many memories at once"
            default: "\(name) cannot be restored"
            }
        }
        return "Nothing was restored: " + reasons.joined(separator: ", ") + "."
    }

    private func read(more: Bool) async {
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let page = try await MemoryCalls.trash(client, after: more ? cursor : "")
            guard mine == generation else { return }
            let deleted = page.entries.filter { !$0.moveTombstone }
            entries = more ? entries + deleted : deleted
            cursor = page.nextPageToken
            hasMore = !cursor.isEmpty
            isLoaded = true
            error = nil
        } catch {
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            self.error = ConversationSearch.message(error)
        }
    }
}

extension MemoryCalls {
    /// The nodes directly below `prefix`, all pages of them.
    static func children(
        _ client: RafikiClient, of prefix: String
    ) async throws -> [Rafiki_V1_MemoryPath] {
        var rows: [Rafiki_V1_MemoryPath] = []
        var token = ""
        repeat {
            let page: Rafiki_V1_MemoryPathsResponse = try await client.call { [token] in
                await $0.memoryPaths(
                    request: .with {
                        $0.prefix = prefix
                        $0.children = true
                        $0.pageToken = token
                    })
            }
            rows += page.paths
            token = page.nextPageToken
        } while !token.isEmpty
        return rows
    }

    static func search(_ client: RafikiClient, _ query: String) async throws -> [Rafiki_V1_RecallHit] {
        let response: Rafiki_V1_RecallResponse = try await client.call {
            await $0.recall(
                request: .with {
                    $0.query = query
                    $0.sources = ["memory"]
                    $0.limit = 50
                })
        }
        return response.hits
    }

    static func get(_ client: RafikiClient, _ path: String) async throws -> Rafiki_V1_MemoryRow {
        let response: Rafiki_V1_GetMemoryResponse = try await client.call {
            await $0.getMemory(request: .with { $0.path = path })
        }
        return response.memory
    }

    static func put(
        _ client: RafikiClient, _ request: Rafiki_V1_PutMemoryRequest
    ) async throws -> Rafiki_V1_MemoryRow {
        let response: Rafiki_V1_PutMemoryResponse = try await client.call {
            await $0.putMemoryGuarded(request: request)
        }
        return response.memory
    }

    static func move(
        _ client: RafikiClient, from: String, to: String, id: String
    ) async throws -> Rafiki_V1_MemoryRow {
        let response: Rafiki_V1_MoveMemoryResponse = try await client.call {
            await $0.moveMemory(
                request: .with {
                    $0.fromPath = from
                    $0.toPath = to
                    $0.expectSourceID = id
                })
        }
        return response.memory
    }

    static func delete(_ client: RafikiClient, _ path: String) async throws {
        let _: Rafiki_V1_DeleteMemoryResponse = try await client.call {
            await $0.deleteMemory(request: .with { $0.path = path })
        }
    }

    static func trash(
        _ client: RafikiClient, after token: String
    ) async throws -> Rafiki_V1_ListMemoryTrashResponse {
        try await client.call { await $0.listMemoryTrash(request: .with { $0.pageToken = token }) }
    }

    static func restore(
        _ client: RafikiClient, _ entry: Rafiki_V1_MemoryTrashEntry, withBatch: Bool
    ) async throws -> [Rafiki_V1_MemoryConflict] {
        let response: Rafiki_V1_RestoreMemoryResponse = try await client.call {
            await $0.restoreMemory(
                request: .with {
                    if withBatch { $0.batchID = entry.batchID } else { $0.id = entry.id }
                })
        }
        return response.conflicts
    }
}
