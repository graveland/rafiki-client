#if os(macOS)
    import Observation
    import Sparkle

    /// Looks for new releases of the Mac app and installs them. A debug build does not: a release
    /// would replace it.
    @MainActor @Observable
    final class AppUpdater {
        private(set) var canCheck = false
        private(set) var checksAutomatically = false

        @ObservationIgnored private let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        @ObservationIgnored private var observations: [NSKeyValueObservation] = []

        init() {
            let updater = controller.updater
            // Sparkle changes both on the main thread. The second also follows the answer to its
            // own question, at the second launch, whether to look for updates.
            observations = [
                updater.observe(\.canCheckForUpdates, options: .initial) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.readState() }
                },
                updater.observe(\.automaticallyChecksForUpdates, options: .initial) {
                    [weak self] _, _ in
                    MainActor.assumeIsolated { self?.readState() }
                },
            ]
            #if !DEBUG
                controller.startUpdater()
            #endif
        }

        func check() {
            controller.updater.checkForUpdates()
        }

        func setChecksAutomatically(_ on: Bool) {
            controller.updater.automaticallyChecksForUpdates = on
        }

        private func readState() {
            canCheck = controller.updater.canCheckForUpdates
            checksAutomatically = controller.updater.automaticallyChecksForUpdates
        }
    }
#endif
