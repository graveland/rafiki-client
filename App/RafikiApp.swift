import RafikiKit
import SwiftUI

@main struct RafikiApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
