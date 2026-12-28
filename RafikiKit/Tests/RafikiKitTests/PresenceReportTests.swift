import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@MainActor @Suite struct PresenceReportTests {
    private final class Person {
        var isPresent = true
    }

    private func reports(_ daemon: StubServer) throws -> [Bool] {
        try daemon.requests.map { try $0.message(Rafiki_V1_ReportActivityRequest.self).active }
    }

    private func wait(_ condition: () throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while try !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try condition())
    }

    @Test func repeatsWhilePresentAndSaysOnceThatThePersonLeft() async throws {
        let daemon = try await StubServer { _ in try .unary(Rafiki_V1_ReportActivityResponse()) }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let person = Person()
        let report = PresenceReport(client: client, tick: .milliseconds(5)) { person.isPresent }
        report.start()
        try await wait { try reports(daemon).count == 2 }
        person.isPresent = false
        try await wait { try reports(daemon).last == false }
        let count = daemon.requests.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(daemon.requests.count == count, "nothing while away")
        person.isPresent = true
        try await wait { try reports(daemon).last == true }
        report.stop()
    }

    @Test func stopsForAServerThatDoesNotKnowTheCall() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let report = PresenceReport(client: client, tick: .milliseconds(5)) { true }
        report.start()
        try await wait { !daemon.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(daemon.requests.count == 1)
    }
}
