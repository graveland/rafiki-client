import Foundation

#if os(macOS)
    import AppKit
#elseif os(iOS)
    import AuthenticationServices
    import UIKit
#endif

/// Shows the authorization address and returns when the browser session ends by
/// itself. The task is cancelled once the redirect arrives or the user cancels.
func presentBrowser(_ url: URL) async {
    #if os(macOS)
        let opened = await MainActor.run { NSWorkspace.shared.open(url) }
        guard opened else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
        }
    #elseif os(iOS)
        let box = await MainActor.run { WebAuthBox() }
        await withTaskCancellationHandler {
            await box.run(url)
        } onCancel: {
            Task { @MainActor in box.cancel() }
        }
    #endif
}

#if os(iOS)
    @MainActor
    private final class WebAuthBox {
        private var session: ASWebAuthenticationSession?
        private var continuation: CheckedContinuation<Void, Never>?
        private var cancelled = false
        private let anchor = WebAuthAnchor()

        func run(_ url: URL) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.continuation = continuation
                if cancelled {
                    finish()
                    return
                }
                let session = ASWebAuthenticationSession(
                    url: url, callback: .customScheme("rafiki-client-signin")
                ) { [weak self] _, _ in
                    Task { @MainActor in self?.finish() }
                }
                session.presentationContextProvider = anchor
                session.prefersEphemeralWebBrowserSession = false
                self.session = session
                if !session.start() { finish() }
            }
        }

        func cancel() {
            cancelled = true
            session?.cancel()
            finish()
        }

        private func finish() {
            guard continuation != nil else { return }
            session = nil
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class WebAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first ?? ASPresentationAnchor()
        }
    }
#endif
