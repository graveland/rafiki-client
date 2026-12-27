#if os(iOS)
    import RafikiKit
    import SwiftUI

    /// The open server's name in the top line. It opens the list of servers, to
    /// switch to another one, and counts the questions that wait on all of them.
    struct ServerPicker: View {
        let model: AppModel
        @State private var isOpen = false

        var body: some View {
            if let active = model.servers.active {
                Button {
                    isOpen = true
                } label: {
                    HStack(spacing: 6) {
                        Text(active.displayName)
                            .font(.headline)
                            .lineLimit(1)
                            .frame(width: active.displayName.count > 18 ? 180 : nil, alignment: .leading)
                        Image(systemName: "chevron.down")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        if model.otherServersQuestionCount > 0 {
                            CountBadge(count: model.otherServersQuestionCount)
                        }
                    }
                    // The bar offers its items less than they need, and the name is what gives way.
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Switches server")
                .popover(isPresented: $isOpen) {
                    list
                        .presentationCompactAdaptation(.popover)
                }
            }
        }

        private var list: some View {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.servers.servers) { server in
                        if server.id != model.servers.servers.first?.id {
                            Divider()
                        }
                        row(server)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minWidth: 260)
        }

        private func row(_ server: ServerProfile) -> some View {
            let isActive = server.id == model.servers.activeID
            return Button {
                isOpen = false
                model.activate(server.id)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark")
                        .font(.body.bold())
                        .foregroundStyle(Color.accentColor)
                        .opacity(isActive ? 1 : 0)
                        .accessibilityHidden(true)
                    Text(server.displayName)
                        .lineLimit(1)
                    Spacer(minLength: 16)
                    if let count = model.questionCount(for: server.id), count > 0 {
                        CountBadge(count: count)
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }
#endif
