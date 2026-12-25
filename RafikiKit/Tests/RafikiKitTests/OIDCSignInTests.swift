import Darwin
import Foundation
import RafikiSDK
import SwiftProtobuf
import Synchronization
import Testing

@testable import RafikiKit

private struct RawResponse: Sendable {
    let status: Int?
    let body: String
}

private struct BeginAnswer: Sendable {
    let authorize: String
    let redirectPort: UInt32
}

private final class Recorder: Sendable {
    let begins = Mutex<[Rafiki_V1_BeginLoginRequest]>([])
    let completes = Mutex<[Rafiki_V1_CompleteLoginRequest]>([])
}

private final class Stub: Sendable {
    let server: StubServer
    let client: RafikiClient
    let recorder: Recorder

    init(server: StubServer, client: RafikiClient, recorder: Recorder) {
        self.server = server
        self.client = client
        self.recorder = recorder
    }

    var beginsSeen: [Rafiki_V1_BeginLoginRequest] { recorder.begins.withLock { $0 } }
    var completed: [Rafiki_V1_CompleteLoginRequest] { recorder.completes.withLock { $0 } }
}

private func isMethod(_ request: StubServer.Request, _ name: String) -> Bool {
    request.method.lowercased() == name
}

private func authorizeURL(port: UInt32, state: String? = "state1") -> String {
    let base =
        "https://idp.example/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A\(port)%2Foidc%2Fcallback"
    guard let state else { return base }
    return base + "&state=\(state)"
}

private func callbackPort(from authorize: URL) -> UInt16? {
    guard let components = URLComponents(url: authorize, resolvingAgainstBaseURL: false),
        let redirect = components.queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
        let url = URL(string: redirect), let port = url.port
    else { return nil }
    return UInt16(exactly: port)
}

private func makeStub(
    expires: Bool = true,
    begin: @escaping @Sendable (Rafiki_V1_BeginLoginRequest) -> BeginAnswer = { request in
        BeginAnswer(authorize: authorizeURL(port: request.redirectPort), redirectPort: 0)
    }
) async throws -> Stub {
    let recorder = Recorder()
    let server = try await StubServer { request in
        if isMethod(request, "beginlogin") {
            let parsed = try request.message(Rafiki_V1_BeginLoginRequest.self)
            recorder.begins.withLock { $0.append(parsed) }
            let reply = begin(parsed)
            var answer = Rafiki_V1_BeginLoginResponse()
            answer.loginID = "login-1"
            answer.authorizeURL = reply.authorize
            answer.redirectPort = reply.redirectPort
            return try StubServer.Answer.unary(answer)
        }
        if isMethod(request, "completelogin") {
            let parsed = try request.message(Rafiki_V1_CompleteLoginRequest.self)
            recorder.completes.withLock { $0.append(parsed) }
            var answer = Rafiki_V1_CompleteLoginResponse()
            answer.token = "secret-token"
            answer.username = "brent"
            if expires {
                var stamp = Google_Protobuf_Timestamp()
                stamp.seconds = 1_800_000_000
                answer.expiresAt = stamp
            }
            return try StubServer.Answer.unary(answer)
        }
        return try StubServer.Answer.error(404, code: "not_found")
    }
    let client = try RafikiClient(baseURL: server.url, token: nil)
    return Stub(server: server, client: client, recorder: recorder)
}

private func freePorts(count: Int) async throws -> [UInt16] {
    var listeners: [LoopbackListener] = []
    var ports: [UInt16] = []
    for _ in 0..<count {
        let listener = LoopbackListener()
        let port = try await listener.bind(port: 0)
        listeners.append(listener)
        ports.append(port)
    }
    for listener in listeners {
        await listener.close()
    }
    return ports
}

private func connectedSocket(address: String, port: UInt16) -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    // A write after the listener has closed must fail, not end the test process.
    var noSignal: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    var target = in_addr()
    guard inet_pton(AF_INET, address, &target) == 1 else {
        close(fd)
        return -1
    }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = target
    let connected = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connected == 0 else {
        close(fd)
        return -1
    }
    return fd
}

private func parseRawResponse(_ data: Data) -> RawResponse? {
    guard let end = data.range(of: Data("\r\n\r\n".utf8)),
        let head = String(data: data[..<end.lowerBound], encoding: .utf8)
    else { return nil }
    let first = head.components(separatedBy: "\r\n").first ?? ""
    let parts = first.split(separator: " ")
    let status = parts.count >= 2 ? Int(parts[1]) : nil
    let body = String(decoding: data[end.upperBound...], as: UTF8.self)
    return RawResponse(status: status, body: body)
}

private func rawRequest(
    address: String = "127.0.0.1", port: UInt16, target: String,
    host: String, method: String = "GET"
) async -> RawResponse? {
    await Task.detached {
        let fd = connectedSocket(address: address, port: port)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let request = Data(
            "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8)
        var sent = 0
        request.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while sent < raw.count {
                let wrote = send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if wrote <= 0 { break }
                sent += wrote
            }
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let got = recv(fd, &buffer, buffer.count, 0)
            if got <= 0 { break }
            data.append(contentsOf: buffer[0..<got])
        }
        return parseRawResponse(data)
    }.value
}

private func lanIPv4() -> String? {
    var interfaces: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
    defer { freeifaddrs(first) }
    var fallback: String?
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let interface = cursor {
        defer { cursor = interface.pointee.ifa_next }
        let flags = interface.pointee.ifa_flags
        guard flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_LOOPBACK) == 0,
            let address = interface.pointee.ifa_addr,
            address.pointee.sa_family == UInt8(AF_INET)
        else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = host.withUnsafeMutableBufferPointer { buffer in
            getnameinfo(
                address, socklen_t(address.pointee.sa_len),
                buffer.baseAddress, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
        }
        guard result == 0 else { continue }
        let text = String(
            decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard text != "0.0.0.0", !text.hasPrefix("169.254.") else { continue }
        let name = String(cString: interface.pointee.ifa_name)
        if name.hasPrefix("en") { return text }
        if fallback == nil { fallback = text }
    }
    return fallback
}

@Suite struct OIDCSignInTests {
    @Test func aRedirectSignsIn() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let rawQuery = "code=abc%20def&state=state1&scope=openid%20email&x=%E2%9C%93"
        let response = Mutex<RawResponse?>(nil)
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            let answer = await rawRequest(
                port: port, target: "/oidc/callback?\(rawQuery)", host: "127.0.0.1:\(port)")
            response.withLock { $0 = answer }
            return true
        }
        #expect(result.token == "secret-token")
        #expect(result.username == "brent")
        #expect(result.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
        let completed = stub.completed
        #expect(completed.count == 1)
        #expect(completed.first?.loginID == "login-1")
        #expect(completed.first?.callbackQuery == rawQuery)
        #expect(await eventually { response.withLock { $0 != nil } })
        #expect(response.withLock { $0?.status } == 200)
        #expect(response.withLock { $0?.body } == "Signed in. You can return to Rafiki.")
    }

    @Test func aWrongStateRedirectIsIgnored() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let rejected = Mutex<[RawResponse?]>([])
        let query = "code=good&state=state1"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            let host = "127.0.0.1:\(port)"
            let wrong = await rawRequest(
                port: port, target: "/oidc/callback?code=stolen&state=wrong", host: host)
            let failed = await rawRequest(
                port: port,
                target: "/oidc/callback?error=access_denied&error_description=injected", host: host)
            rejected.withLock { $0 = [wrong, failed] }
            _ = await rawRequest(port: port, target: "/oidc/callback?\(query)", host: host)
            return true
        }
        #expect(result.token == "secret-token")
        let answers = rejected.withLock { $0 }
        #expect(answers.count == 2)
        #expect(answers.allSatisfy { $0?.status == 404 })
        #expect(answers.allSatisfy { $0?.body == "Not found." })
        #expect(stub.completed.count == 1)
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func anErrorRedirectWithTheStateIsPassedThrough() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let query = "error=access_denied&error_description=user%20said%20no&state=state1"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            _ = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: "127.0.0.1:\(port)")
            return true
        }
        #expect(result.token == "secret-token")
        #expect(stub.completed.count == 1)
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func aCallbackWithoutAnAuthorizeStateIsAccepted() async throws {
        let stub = try await makeStub(begin: { request in
            BeginAnswer(
                authorize: authorizeURL(port: request.redirectPort, state: nil), redirectPort: 0)
        })
        defer { stub.client.shutdown() }
        let query = "code=no-state&state=anything"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            _ = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: "127.0.0.1:\(port)")
            return true
        }
        #expect(result.token == "secret-token")
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func aPinnedPortIsUsed() async throws {
        let candidates = try await freePorts(count: 3)
        let pinned = Mutex<UInt32?>(nil)
        let stub = try await makeStub(begin: { request in
            let choice = candidates.first { UInt32($0) != request.redirectPort } ?? candidates[0]
            pinned.withLock { $0 = UInt32(choice) }
            return BeginAnswer(
                authorize: authorizeURL(port: UInt32(choice)), redirectPort: UInt32(choice))
        })
        defer { stub.client.shutdown() }
        let query = "code=pinned&state=state1"
        let presented = Mutex<UInt16?>(nil)
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            let port = callbackPort(from: url)
            presented.withLock { $0 = port }
            guard let port else { return false }
            _ = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: "127.0.0.1:\(port)")
            return true
        }
        #expect(result.token == "secret-token")
        let pinnedPort = pinned.withLock { $0 }
        #expect(presented.withLock { $0 } == pinnedPort.map { UInt16($0) })
        #expect(stub.beginsSeen.first.map { $0.redirectPort } != pinnedPort)
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func aTakenPinnedPortIsReported() async throws {
        let taken = LoopbackListener()
        let takenPort = try await taken.bind(port: 0)
        let stub = try await makeStub(begin: { _ in
            BeginAnswer(
                authorize: authorizeURL(port: UInt32(takenPort)), redirectPort: UInt32(takenPort))
        })
        defer { stub.client.shutdown() }
        var caught: Error?
        do {
            _ = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { _ in true }
        } catch {
            caught = error
        }
        await taken.close()
        let message = caught?.localizedDescription ?? ""
        #expect(caught is LoopbackListenerError)
        #expect(message.contains("\(takenPort)"))
        #expect(stub.completed.isEmpty)
    }

    @Test func otherPathsAreIgnored() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let responses = Mutex<[String: RawResponse?]>([:])
        let query = "code=only&state=state1"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            let host = "127.0.0.1:\(port)"
            for target in ["/", "/favicon.ico", "/oidc/callback/extra", "/oidc/callbackX?code=x"] {
                let answer = await rawRequest(port: port, target: target, host: host)
                responses.withLock { $0[target] = answer }
            }
            let post = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: host, method: "POST")
            responses.withLock { $0["POST"] = post }
            _ = await rawRequest(port: port, target: "/oidc/callback?\(query)", host: host)
            return true
        }
        #expect(result.token == "secret-token")
        let seen = responses.withLock { $0 }
        #expect(seen.count == 5)
        #expect(seen.values.allSatisfy { $0?.status == 404 })
        #expect(seen.values.allSatisfy { $0?.body == "Not found." })
        #expect(stub.completed.count == 1)
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func aForeignHostIsRefused() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let foreign = Mutex<[RawResponse?]>([])
        let query = "code=local&state=state1"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            let hosts = [
                "evil.example", "evil.example:\(port)", "127.0.0.1.evil.example:\(port)",
                "localhost.evil.example",
            ]
            for host in hosts {
                let answer = await rawRequest(
                    port: port, target: "/oidc/callback?code=stolen&state=x", host: host)
                foreign.withLock { $0.append(answer) }
            }
            _ = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: "localhost:\(port)")
            return true
        }
        #expect(result.token == "secret-token")
        let answers = foreign.withLock { $0 }
        #expect(answers.count == 4)
        #expect(answers.allSatisfy { $0?.status == 404 })
        let completed = stub.completed
        #expect(completed.count == 1)
        #expect(completed.first?.callbackQuery == query)
    }

    @Test func aHalfOpenConnectionDoesNotBlock() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let stalled = Mutex<Int32>(-1)
        let query = "code=after-stall&state=state1"
        let result = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
            guard let port = callbackPort(from: url) else { return false }
            let fd = await Task.detached { connectedSocket(address: "127.0.0.1", port: port) }.value
            stalled.withLock { $0 = fd }
            _ = await rawRequest(
                port: port, target: "/oidc/callback?\(query)", host: "127.0.0.1:\(port)")
            if fd >= 0 { close(fd) }
            return true
        }
        #expect(stalled.withLock { $0 } >= 0)
        #expect(result.token == "secret-token")
        #expect(stub.completed.first?.callbackQuery == query)
    }

    @Test func aBrowserThatCannotOpenIsReported() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        var caught: Error?
        do {
            _ = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { _ in false }
        } catch {
            caught = error
        }
        let message = caught?.localizedDescription ?? ""
        #expect(caught as? OIDCSignInError == .browserUnavailable)
        #expect(!(caught is CancellationError))
        #expect(!message.isEmpty)
        #expect(stub.completed.isEmpty)
        let port = try #require(stub.beginsSeen.first.flatMap { UInt16(exactly: $0.redirectPort) })
        #expect(await rawRequest(port: port, target: "/", host: "127.0.0.1") == nil)
    }

    @Test func closingTheBrowserCancels() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let started = ContinuousClock.now
        var caught: Error?
        do {
            _ = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { _ in true }
        } catch {
            caught = error
        }
        let elapsed = ContinuousClock.now - started
        #expect(caught is CancellationError)
        #expect(elapsed >= .milliseconds(900))
        #expect(stub.completed.isEmpty)
        let port = try #require(stub.beginsSeen.first.flatMap { UInt16(exactly: $0.redirectPort) })
        #expect(await rawRequest(port: port, target: "/", host: "127.0.0.1") == nil)
    }

    @Test func cancellingClosesThePort() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let (stream, continuation) = AsyncStream<URL>.makeStream()
        let task = Task {
            try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
                continuation.yield(url)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                }
                return true
            }
        }
        let authorize = try #require(await stream.first { _ in true })
        let port = try #require(callbackPort(from: authorize))
        #expect(await rawRequest(port: port, target: "/", host: "127.0.0.1")?.status == 404)
        task.cancel()
        var caught: Error?
        do {
            _ = try await task.value
        } catch {
            caught = error
        }
        #expect(caught is CancellationError)
        #expect(await rawRequest(port: port, target: "/", host: "127.0.0.1") == nil)
        #expect(stub.completed.isEmpty)
    }

    @Test func anUnsafeAuthorizeURLIsRefused() async throws {
        let addresses = [
            "http://idp.example/authorize?state=x",
            "http://127.0.0.1.evil.example/authorize?state=x",
            "ftp://idp.example/authorize?state=x",
            "not a url",
        ]
        for address in addresses {
            let stub = try await makeStub(begin: { _ in
                BeginAnswer(authorize: address, redirectPort: 0)
            })
            let presented = Mutex(false)
            var caught: Error?
            do {
                _ = try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { _ in
                    presented.withLock { $0 = true }
                    return true
                }
            } catch {
                caught = error
            }
            stub.client.shutdown()
            #expect(caught as? OIDCSignInError == .unsafeAuthorizeURL)
            #expect(presented.withLock { $0 } == false)
            #expect(stub.completed.isEmpty)
        }
    }

    @Test(.enabled(if: lanIPv4() != nil))
    func onlyLoopbackIsBound() async throws {
        let stub = try await makeStub()
        defer { stub.client.shutdown() }
        let (stream, continuation) = AsyncStream<URL>.makeStream()
        let task = Task {
            try await OIDCSignIn.run(client: stub.client, clientHost: "test-client") { url in
                continuation.yield(url)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                }
                return true
            }
        }
        let authorize = try #require(await stream.first { _ in true })
        let port = try #require(callbackPort(from: authorize))
        let lan = try #require(lanIPv4())
        #expect(
            await rawRequest(address: lan, port: port, target: "/", host: "\(lan):\(port)") == nil)
        #expect(await rawRequest(port: port, target: "/", host: "127.0.0.1")?.status == 404)
        task.cancel()
        _ = try? await task.value
    }
}
