import Foundation
import RafikiSDK
import SwiftProtobuf
import Synchronization

#if os(iOS)
    import UIKit
#endif

public struct SignInResult: Sendable, Equatable {
    public let token: String
    public let username: String
    public let expiresAt: Date?

    public init(token: String, username: String, expiresAt: Date?) {
        self.token = token
        self.username = username
        self.expiresAt = expiresAt
    }
}

enum OIDCSignInError: Error, LocalizedError, Equatable, Sendable {
    case unsafeAuthorizeURL
    case missingLoginID
    case noToken
    case timedOut
    case browserUnavailable

    var errorDescription: String? {
        switch self {
        case .unsafeAuthorizeURL:
            "the server sent a sign-in address that must be https, or http to this machine"
        case .missingLoginID:
            "the server did not return a login id"
        case .noToken:
            "the server completed the sign-in without a token"
        case .timedOut:
            "timed out waiting for the sign-in redirect"
        case .browserUnavailable:
            "could not open the browser for sign-in"
        }
    }
}

public enum OIDCSignIn {
    /// Whether iOS offers browser sign-in. It depends on the loopback listener surviving a
    /// switch to an authenticator app.
    public static let isAvailableOnIOS = false

    private static let callbackDeadline = Duration.seconds(300)
    private static let browserGrace = Duration.seconds(1)

    /// `present` shows the address and returns true when the browser session
    /// opened and ended by itself, false when it could not open; it is
    /// cancelled once the redirect arrives.
    public static func run(
        client: RafikiClient, clientHost: String,
        present: @escaping @Sendable (URL) async -> Bool
    ) async throws -> SignInResult {
        let listener = LoopbackListener()
        do {
            let freePort = try await listener.bind(port: 0)
            var beginRequest = Rafiki_V1_BeginLoginRequest()
            beginRequest.redirectPort = UInt32(freePort)
            beginRequest.clientHost = clientHost
            let begin = try await client.callLogin { await $0.beginLogin(request: beginRequest) }
            if begin.redirectPort != 0, begin.redirectPort != UInt32(freePort) {
                guard begin.redirectPort <= UInt32(UInt16.max) else {
                    throw LoopbackListenerError.portUnavailable(begin.redirectPort)
                }
                _ = try await listener.bind(port: UInt16(begin.redirectPort))
            }
            let address = try authorizeAddress(begin.authorizeURL)
            await listener.expectState(OIDCQuery.parameter("state", in: address))
            guard !begin.loginID.isEmpty else { throw OIDCSignInError.missingLoginID }
            let query = try await awaitRedirect(
                listener: listener, address: address, present: present)
            await listener.close()
            var completeRequest = Rafiki_V1_CompleteLoginRequest()
            completeRequest.loginID = begin.loginID
            completeRequest.callbackQuery = query
            let complete = try await client.callLogin {
                await $0.completeLogin(request: completeRequest)
            }
            guard !complete.token.isEmpty else { throw OIDCSignInError.noToken }
            return SignInResult(
                token: complete.token, username: complete.username, expiresAt: expiry(complete))
        } catch {
            await listener.close()
            throw error
        }
    }

    private static func authorizeAddress(_ text: String) throws -> URL {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
            let host = url.host(), !host.isEmpty
        else { throw OIDCSignInError.unsafeAuthorizeURL }
        if scheme == "https" { return url }
        if scheme == "http" {
            let name = host.lowercased()
            if name == "127.0.0.1" || name == "localhost" || name == "::1" {
                return url
            }
        }
        throw OIDCSignInError.unsafeAuthorizeURL
    }

    private static func expiry(_ response: Rafiki_V1_CompleteLoginResponse) -> Date? {
        guard response.hasExpiresAt, response.expiresAt.seconds > 0 else { return nil }
        let stamp = response.expiresAt
        return Date(
            timeIntervalSince1970: TimeInterval(stamp.seconds)
                + TimeInterval(stamp.nanos) / 1_000_000_000)
    }

    private static func awaitRedirect(
        listener: LoopbackListener, address: URL,
        present: @escaping @Sendable (URL) async -> Bool
    ) async throws -> String {
        #if os(iOS)
            let lifecycle = IOSLifecycle(listener: listener)
            let observers = observeLifecycle(lifecycle)
            defer {
                for observer in observers {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        #endif
        do {
            let query = try await waitForRedirect(
                listener: listener, address: address, present: present)
            #if os(iOS)
                await lifecycle.stop()
            #endif
            return query
        } catch {
            #if os(iOS)
                await lifecycle.stop()
            #endif
            throw error
        }
    }

    private enum RedirectEvent: Sendable {
        case query(String)
        case browserClosed
        case browserFailed
        case graceExpired
        case deadline
        case cancelled
    }

    private static func waitForRedirect(
        listener: LoopbackListener, address: URL,
        present: @escaping @Sendable (URL) async -> Bool
    ) async throws -> String {
        let (events, continuation) = AsyncStream<RedirectEvent>.makeStream()
        let presenter = Task {
            let opened = await present(address)
            continuation.yield(opened ? .browserClosed : .browserFailed)
        }
        let deadline = Task {
            do {
                try await Task.sleep(for: callbackDeadline)
            } catch {
                return
            }
            continuation.yield(.deadline)
        }
        let queries = Task {
            for await query in listener.queries {
                continuation.yield(.query(query))
                return
            }
        }
        var grace: Task<Void, Never>?
        defer {
            presenter.cancel()
            deadline.cancel()
            queries.cancel()
            grace?.cancel()
            continuation.finish()
        }
        return try await withTaskCancellationHandler {
            for await event in events {
                switch event {
                case .query(let query):
                    return query
                case .browserClosed:
                    grace?.cancel()
                    grace = Task {
                        do {
                            try await Task.sleep(for: browserGrace)
                        } catch {
                            return
                        }
                        continuation.yield(.graceExpired)
                    }
                case .browserFailed:
                    throw OIDCSignInError.browserUnavailable
                case .graceExpired:
                    throw CancellationError()
                case .deadline:
                    throw OIDCSignInError.timedOut
                case .cancelled:
                    throw CancellationError()
                }
            }
            if Task.isCancelled { throw CancellationError() }
            throw OIDCSignInError.timedOut
        } onCancel: {
            continuation.yield(.cancelled)
        }
    }

    #if os(iOS)
        private final class IOSLifecycle: Sendable {
            private let listener: LoopbackListener
            private let background = Mutex<UIBackgroundTaskIdentifier>(.invalid)
            private let stopped = Mutex(false)

            init(listener: LoopbackListener) {
                self.listener = listener
            }

            func enteredBackground() async {
                guard !stopped.withLock({ $0 }) else { return }
                await MainActor.run {
                    guard !stopped.withLock({ $0 }),
                        background.withLock({ $0 == .invalid })
                    else { return }
                    let id = UIApplication.shared.beginBackgroundTask(withName: "Rafiki sign-in") {
                        [weak self] in
                        guard let self else { return }
                        MainActor.assumeIsolated {
                            self.endBackgroundOnMain()
                        }
                    }
                    background.withLock { current in
                        if current == .invalid { current = id }
                    }
                }
            }

            func becameActive() async {
                await endBackground()
                guard !stopped.withLock({ $0 }) else { return }
                await listener.rebindIfNeeded()
            }

            func stop() async {
                stopped.withLock { $0 = true }
                await endBackground()
            }

            func endBackground() async {
                await MainActor.run {
                    self.endBackgroundOnMain()
                }
            }

            @MainActor
            private func endBackgroundOnMain() {
                let id = background.withLock {
                    current -> UIBackgroundTaskIdentifier in
                    let value = current
                    current = .invalid
                    return value
                }
                guard id != .invalid else { return }
                UIApplication.shared.endBackgroundTask(id)
            }
        }

        private static func observeLifecycle(_ lifecycle: IOSLifecycle) -> [NSObjectProtocol] {
            let center = NotificationCenter.default
            let background = center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
            ) { _ in
                Task { await lifecycle.enteredBackground() }
            }
            let active = center.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
            ) { _ in
                Task { await lifecycle.becameActive() }
            }
            return [background, active]
        }
    #endif
}
