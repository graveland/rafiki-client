import RafikiKit
import SwiftUI

/// The message of a store's other failure, above the cached content.
struct SessionProblemBanner: View {
    @Bindable var model: AppModel

    var body: some View {
        if let message = SessionProblemText.message(model.session?.problem) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
        }
    }
}
