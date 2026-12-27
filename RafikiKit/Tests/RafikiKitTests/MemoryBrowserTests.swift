import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

@Suite @MainActor struct MemoryBrowserTests {
    private nonisolated static func node(_ path: String, _ count: Int32, memory: Bool) -> Rafiki_V1_MemoryPath
    {
        .with {
            $0.path = path
            $0.memories = count
            $0.memory = memory
        }
    }

    private nonisolated static func row(_ body: String, version: Int64) -> Rafiki_V1_MemoryRow {
        .with {
            $0.id = "id"
            $0.path = "user.style"
            $0.body = body
            $0.version = version
            $0.metaJson = "{\"kind\":\"rule\"}"
            $0.validUntil.seconds = 99
        }
    }

    private func client(_ server: StubServer) throws -> RafikiClient {
        try RafikiClient(baseURL: server.url, token: nil)
    }

    @Test func theTreeIsReadLevelByLevel() async throws {
        let server = try await StubServer { request in
            let ask = try request.message(Rafiki_V1_MemoryPathsRequest.self)
            return try .unary(
                Rafiki_V1_MemoryPathsResponse.with {
                    switch (ask.prefix, ask.pageToken) {
                    case ("", ""):
                        $0.paths = [Self.node("projects", 1, memory: false)]
                        $0.nextPageToken = "next"
                    // Only tasks are below the second one.
                    case ("", _):
                        $0.paths = [Self.node("user", 3, memory: false), Self.node("work", 0, memory: false)]
                    case ("user", _):
                        $0.paths = [
                            Self.node("user.style", 1, memory: true),
                            Self.node("user.tools", 2, memory: true),
                        ]
                    default: $0.paths = [Self.node("user.tools.git", 1, memory: true)]
                    }
                })
        }
        let browser = try MemoryBrowser(client: client(server))
        await browser.reload()
        #expect(browser.nodes.map(\.path) == ["projects", "user"])
        await browser.toggle("user")
        #expect(browser.nodes.map(\.path) == ["projects", "user", "user.style", "user.tools"])
        #expect(browser.nodes[3].below == 1 && browser.nodes[3].depth == 1 && browser.nodes[3].isMemory)
        await browser.toggle("user")
        #expect(browser.nodes.map(\.path) == ["projects", "user"])
        await browser.reveal("user.tools.git")
        #expect(browser.nodes.last?.path == "user.tools.git" && browser.nodes.last?.label == "git")
    }

    @Test func savingSendsBackEverythingThatWasRead() async throws {
        let server = try await StubServer { request in
            request.method == "GetMemory"
                ? try .unary(Rafiki_V1_GetMemoryResponse.with { $0.memory = Self.row("old", version: 4) })
                : try .unary(Rafiki_V1_PutMemoryResponse.with { $0.memory = Self.row("new", version: 5) })
        }
        let browser = try MemoryBrowser(client: client(server))
        let editor = browser.editor(for: "user.style")
        await editor.load()
        editor.edit()
        #expect(editor.body == "old" && !editor.hasChanges && !editor.canSave)
        editor.body = "new"
        #expect(browser.isUnsaved("user.style") && browser.editor(for: "user.style") === editor)
        #expect(await editor.save())
        #expect(!editor.isEditing && editor.row?.version == 5)
        #expect(server.requests.last?.method == "PutMemoryGuarded")
        let put = try #require(try server.requests.last?.message(Rafiki_V1_PutMemoryRequest.self))
        #expect(put.expectVersion == 4 && put.expectMemoryID == "id" && put.body == "new")
        #expect(put.metaJson == "{\"kind\":\"rule\"}" && put.validUntil.seconds == 99)
    }

    @Test func aChangeSomewhereElseIsNotOverwritten() async throws {
        let server = try await StubServer { request in
            guard request.method == "GetMemory" else { return try .error(400, code: "failed_precondition") }
            return try .unary(Rafiki_V1_GetMemoryResponse.with { $0.memory = Self.row("theirs", version: 9) })
        }
        let editor = try MemoryEditor(client: client(server), path: "user.style")
        await editor.load()
        editor.edit()
        editor.body = "mine"
        // The first read already has version 9, so this refusal is for another reason.
        #expect(await !editor.save())
        #expect(!editor.hasConflict && editor.body == "mine" && editor.isEditing && editor.error != nil)
    }

    @Test func aConflictKeepsTheTypedText() async throws {
        let reads = Counter()
        let server = try await StubServer { request in
            guard request.method == "GetMemory" else { return try .error(400, code: "failed_precondition") }
            let version = Int64(reads.next())
            return try .unary(
                Rafiki_V1_GetMemoryResponse.with { $0.memory = Self.row("v\(version)", version: version) })
        }
        let editor = try MemoryEditor(client: client(server), path: "user.style")
        await editor.load()
        editor.edit()
        editor.body = "mine"
        #expect(await !editor.save())
        #expect(editor.hasConflict && editor.body == "mine" && !editor.canSave)
        await editor.cancel()
        #expect(editor.row?.body == "v3" && !editor.hasConflict)
    }

    @Test func aNewMemoryMustNotExist() async throws {
        let server = try await StubServer { _ in try .error(409, code: "already_exists") }
        let editor = try MemoryEditor(client: client(server), below: "user")
        editor.body = "text"
        #expect(editor.path == "user." && !editor.canSave)
        editor.path = "user.style"
        #expect(await !editor.save())
        let put = try server.requests[0].message(Rafiki_V1_PutMemoryRequest.self)
        #expect(put.hasExpectVersion && put.expectVersion == 0 && !put.hasExpectMemoryID)
        #expect(editor.error == "There is already a memory with this name.")
    }

    @Test func names() {
        #expect(MemoryEditor.isKey("user.tools-2.git_x"))
        for bad in ["", "user", "user.", ".a", "a..b", "user.caf\u{E9}", "user.a b"] {
            #expect(!MemoryEditor.isKey(bad), "\(bad)")
        }
    }

    @Test func theTrashRestoresOneOrABatchAndSaysWhatIsInTheWay() async throws {
        let server = try await StubServer { request in
            if request.method == "RestoreMemory" {
                let ask = try request.message(Rafiki_V1_RestoreMemoryRequest.self)
                return try .unary(
                    Rafiki_V1_RestoreMemoryResponse.with {
                        if ask.batchID.isEmpty {
                            $0.conflicts = [
                                .with {
                                    $0.kind = .occupied
                                    $0.path = "user.a"
                                }
                            ]
                        }
                    })
            }
            return try .unary(
                Rafiki_V1_ListMemoryTrashResponse.with {
                    $0.entries = ["a", "b", "moved"].map { name in
                        .with {
                            $0.id = name
                            $0.path = "user.\(name)"
                            $0.batchID = "x"
                            $0.moveTombstone = name == "moved"
                        }
                    }
                })
        }
        let trash = try MemoryTrash(client: client(server))
        await trash.load()
        #expect(trash.entries.map(\.id) == ["a", "b"])
        #expect(trash.together(with: trash.entries[0]) == 2)
        #expect(await !trash.restore(trash.entries[0]))
        #expect(trash.error == "Nothing was restored: there is a memory named user.a again.")
        #expect(await trash.restore(trash.entries[0], withBatch: true) && trash.error == nil)
    }
}

private final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int {
        value.withLock {
            $0 += 1
            return $0
        }
    }
}
