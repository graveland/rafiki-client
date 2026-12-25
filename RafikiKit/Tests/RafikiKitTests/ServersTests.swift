import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

@MainActor
@Suite struct ServersTests {
    private struct TestDefaults {
        let suite: String
        let defaults: UserDefaults

        init() {
            suite = "ServersTests.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                fatalError("cannot open a defaults suite")
            }
            self.defaults = defaults
        }

        func remove() {
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private final class RefusingTokenStore: TokenStore {
        enum Failure: Error {
            case write
            case delete
        }

        private let state: Mutex<(token: String?, refuseWrite: Bool, refuseDelete: Bool)>

        init(refuseWrite: Bool = false, refuseDelete: Bool = false) {
            state = Mutex((token: nil, refuseWrite: refuseWrite, refuseDelete: refuseDelete))
        }

        func token(for server: UUID) throws -> String? {
            state.withLock { $0.token }
        }

        func setToken(_ token: String, for server: UUID) throws {
            let refused = state.withLock { state -> Bool in
                if state.refuseWrite { return true }
                state.token = token
                return false
            }
            if refused { throw Failure.write }
        }

        func deleteToken(for server: UUID) throws {
            let refused = state.withLock { state -> Bool in
                if state.refuseDelete { return true }
                state.token = nil
                return false
            }
            if refused { throw Failure.delete }
        }
    }

    private func url(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            fatalError("bad test URL: \(string)")
        }
        return url
    }

    private func refusal(_ text: String, allowsLoopbackHTTP: Bool = true) -> RafikiError? {
        do {
            _ = try ServerAddress.parse(text, allowsLoopbackHTTP: allowsLoopbackHTTP)
            return nil
        } catch let error as RafikiError {
            return error
        } catch {
            return nil
        }
    }

    @Test func parseAcceptsAndRefuses() {
        let accepted: [(text: String, expected: String, allowsLoopbackHTTP: Bool)] = [
            ("rafiki.example.com", "https://rafiki.example.com", true),
            ("https://h:8036/", "https://h:8036", true),
            ("https://h/prefix/", "https://h/prefix", true),
            ("http://127.0.0.1:8035", "http://127.0.0.1:8035", true),
        ]
        for row in accepted {
            do {
                let parsed = try ServerAddress.parse(
                    row.text, allowsLoopbackHTTP: row.allowsLoopbackHTTP)
                #expect(parsed == url(row.expected), "\(row.text)")
            } catch {
                Issue.record("\(row.text) was refused: \(error)")
            }
        }
        let refused: [(text: String, allowsLoopbackHTTP: Bool)] = [
            ("http://127.0.0.1:8035", false),
            ("http://example.com", true),
            ("https://u:p@h", true),
            ("https://h?x=1", true),
            ("https://h#f", true),
            ("", true),
        ]
        for row in refused {
            #expect(
                refusal(row.text, allowsLoopbackHTTP: row.allowsLoopbackHTTP)?.kind == .invalidURL,
                "\(row.text)")
        }
    }

    @Test func aServerAndItsActivationSurviveAReload() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let first = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        let second = try list.add(
            name: "Two", url: url("https://two.example/prefix"), token: "token-two")
        #expect(list.activeID == second.id)

        let reloaded = ServerList(defaults: fixture.defaults, tokens: tokens)
        #expect(reloaded.servers == [first, second])
        #expect(reloaded.activeID == second.id)
        #expect(reloaded.active == second)
        #expect(try reloaded.token(for: first.id) == "token-one")
        #expect(try reloaded.token(for: second.id) == "token-two")
    }

    @Test func theTokenIsNeverInDefaults() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let token = "token-7f3a-never-in-defaults"
        let list = ServerList(defaults: fixture.defaults, tokens: MemoryTokenStore())
        _ = try list.add(name: "One", url: url("https://one.example/prefix"), token: token)

        let domain = fixture.defaults.persistentDomain(forName: fixture.suite) ?? [:]
        #expect(domain["servers"] != nil)
        for (key, value) in domain {
            let text: String
            if let string = value as? String {
                text = string
            } else if let data = value as? Data {
                text = String(decoding: data, as: UTF8.self)
            } else {
                text = String(describing: value)
            }
            #expect(!text.contains(token), "\(key) holds the token")
        }
    }

    @Test func movingAServerToAnotherHostDropsItsToken() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example/prefix"), token: "token-one")
        let moved = url("https://two.example/prefix")
        try list.update(profile.id, name: profile.name, url: moved)

        #expect(list.servers.first?.url == moved)
        #expect(try list.token(for: profile.id) == nil)
        let reloaded = ServerList(defaults: fixture.defaults, tokens: tokens)
        #expect(reloaded.servers.first?.url == moved)
        #expect(try reloaded.token(for: profile.id) == nil)
    }

    @Test func renamingKeepsIt() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        try list.update(profile.id, name: "Renamed", url: profile.url)

        #expect(list.servers.first?.name == "Renamed")
        #expect(list.servers.first?.url == profile.url)
        #expect(try list.token(for: profile.id) == "token-one")
    }

    @Test func changingSchemeDropsTheToken() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://127.0.0.1:8035"), token: "token-one")
        let moved = url("http://127.0.0.1:8035")
        try list.update(profile.id, name: profile.name, url: moved)

        #expect(list.servers.first?.url == moved)
        #expect(try list.token(for: profile.id) == nil)
    }

    @Test func changingPortDropsTheToken() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example:8035"), token: "token-one")
        let moved = url("https://one.example:8443")
        try list.update(profile.id, name: profile.name, url: moved)

        #expect(list.servers.first?.url == moved)
        #expect(try list.token(for: profile.id) == nil)
    }

    @Test func anExplicitDefaultPortKeepsTheToken() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        let moved = url("https://one.example:443")
        try list.update(profile.id, name: profile.name, url: moved)

        #expect(list.servers.first?.url == moved)
        #expect(try list.token(for: profile.id) == "token-one")
    }

    @Test func aRefusedDeleteInUpdateLeavesTheOldURL() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = RefusingTokenStore(refuseDelete: true)
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        do {
            try list.update(profile.id, name: "Moved", url: url("https://two.example"))
            Issue.record("update succeeded though the token delete was refused")
        } catch {}

        #expect(list.servers == [profile])
        #expect(list.servers.first?.url == profile.url)
        #expect(list.servers.first?.name == "One")
        #expect(list.activeID == profile.id)
        #expect(try list.token(for: profile.id) == "token-one")
    }

    @Test func aRefusedKeychainWriteLeavesNoServer() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = RefusingTokenStore(refuseWrite: true)
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        do {
            _ = try list.add(name: "One", url: url("https://one.example"), token: "token-one")
            Issue.record("add succeeded though the token write was refused")
        } catch {}

        #expect(list.servers.isEmpty)
        #expect(list.activeID == nil)
        #expect(list.active == nil)
        let reloaded = ServerList(defaults: fixture.defaults, tokens: tokens)
        #expect(reloaded.servers.isEmpty)
        #expect(reloaded.activeID == nil)
    }

    @Test func aRefusedDeleteKeepsTheServer() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = RefusingTokenStore(refuseDelete: true)
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        do {
            try list.remove(profile.id)
            Issue.record("remove succeeded though the token delete was refused")
        } catch {}

        #expect(list.servers == [profile])
        #expect(list.activeID == profile.id)
        #expect(try list.token(for: profile.id) == "token-one")
        let reloaded = ServerList(defaults: fixture.defaults, tokens: tokens)
        #expect(reloaded.servers == [profile])
    }

    @Test func signOutKeepsTheServer() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let list = ServerList(defaults: fixture.defaults, tokens: MemoryTokenStore())
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        try list.signOut(profile.id)

        #expect(list.servers == [profile])
        #expect(list.activeID == profile.id)
        #expect(try list.token(for: profile.id) == nil)
    }

    @Test func removingTheActiveServerActivatesAnotherOrNone() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let first = try list.add(
            name: "First", url: url("https://first.example"), token: "token-first")
        let second = try list.add(
            name: "Second", url: url("https://second.example"), token: "token-second")
        #expect(list.activeID == second.id)

        try list.remove(second.id)
        #expect(list.servers == [first])
        #expect(list.activeID == first.id)
        #expect(try list.token(for: second.id) == nil)

        try list.remove(first.id)
        #expect(list.servers.isEmpty)
        #expect(list.activeID == nil)
        #expect(list.active == nil)
        let reloaded = ServerList(defaults: fixture.defaults, tokens: tokens)
        #expect(reloaded.servers.isEmpty)
        #expect(reloaded.activeID == nil)
    }

    @Test func aRefusedSignOutLeavesTheCacheAndDraftsAlone() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = RefusingTokenStore(refuseDelete: true)
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "ServersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: parent.appending(path: "rafiki", directoryHint: .isDirectory))
        await cache.saveQuestions([], server: profile.id)
        var drafts: [UUID: [String: String]] = [profile.id: ["c1": "typed"]]
        var wiped = false
        var forgot = false
        do {
            try await ServerDeparture.perform(
                { try list.signOut(profile.id) },
                then: {
                    wiped = true
                    await cache.wipe(server: profile.id)
                    forgot = true
                    drafts[profile.id] = nil
                })
            Issue.record("signOut succeeded though the token delete was refused")
        } catch {}

        #expect(!wiped)
        #expect(!forgot)
        #expect(await cache.questions(server: profile.id) != nil)
        #expect(drafts[profile.id]?["c1"] == "typed")
        #expect(list.servers == [profile])
        #expect(try list.token(for: profile.id) == "token-one")
    }

    @Test func aRefusedRemoveLeavesTheCacheAndDraftsAlone() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = RefusingTokenStore(refuseDelete: true)
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "ServersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: parent.appending(path: "rafiki", directoryHint: .isDirectory))
        await cache.saveQuestions([], server: profile.id)
        var drafts: [UUID: [String: String]] = [profile.id: ["c1": "typed"]]
        do {
            try await ServerDeparture.perform(
                { try list.remove(profile.id) },
                then: {
                    await cache.wipe(server: profile.id)
                    drafts[profile.id] = nil
                })
            Issue.record("remove succeeded though the token delete was refused")
        } catch {}

        #expect(await cache.questions(server: profile.id) != nil)
        #expect(drafts[profile.id]?["c1"] == "typed")
        #expect(list.servers == [profile])
        #expect(list.activeID == profile.id)
        #expect(try list.token(for: profile.id) == "token-one")
    }

    @Test func aSuccessfulSignOutClearsTheCacheAndDraftsAfterTheToken() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "token-one")
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "ServersTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: parent.appending(path: "rafiki", directoryHint: .isDirectory))
        await cache.saveQuestions([], server: profile.id)
        var drafts: [UUID: [String: String]] = [profile.id: ["c1": "typed"]]
        var wiped = false
        var forgot = false
        try await ServerDeparture.perform(
            { try list.signOut(profile.id) },
            then: {
                wiped = true
                await cache.wipe(server: profile.id)
                forgot = true
                drafts[profile.id] = nil
            })

        #expect(wiped)
        #expect(forgot)
        #expect(try list.token(for: profile.id) == nil)
        #expect(await cache.questions(server: profile.id) == nil)
        #expect(drafts[profile.id] == nil)
        #expect(list.servers == [profile])
    }

    @Test func badTokensAreRefused() throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let tokens = MemoryTokenStore()
        let list = ServerList(defaults: fixture.defaults, tokens: tokens)
        let bad = [
            "", "   ", "abc def", "abc\ndef", "abc\tdef", "abc\u{0}def", "abc\u{7F}def",
            "abc\u{200B}def", "abc\u{FEFF}def", "token-one\u{200B}", "abc\u{00E9}def",
        ]

        for token in bad {
            do {
                _ = try list.add(
                    name: "One", url: url("https://one.example"), token: token)
                Issue.record("add accepted the token \(token.debugDescription)")
            } catch {}
        }
        #expect(list.servers.isEmpty)
        #expect(list.activeID == nil)

        let profile = try list.add(
            name: "One", url: url("https://one.example"), token: "  token-one  ")
        #expect(try list.token(for: profile.id) == "token-one")
        for token in bad {
            do {
                try list.setToken(token, for: profile.id)
                Issue.record("setToken accepted the token \(token.debugDescription)")
            } catch {}
        }
        #expect(try list.token(for: profile.id) == "token-one")
    }
}
