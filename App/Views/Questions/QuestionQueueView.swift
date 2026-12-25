import RafikiKit
import RafikiSDK
import SwiftUI

/// The operator's open questions, the operator's turn first and oldest first.
struct QuestionQueueView: View {
    private let store: QuestionStore
    private let isOnline: Bool
    private let onOpen: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var metadataLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 6))
    }

    init(store: QuestionStore, isOnline: Bool, onOpen: @escaping (String) -> Void) {
        self.store = store
        self.isOnline = isOnline
        self.onOpen = onOpen
    }

    private var ordered: [Rafiki_V1_Question] {
        QuestionPages.queueOrder(store.questions)
    }

    var body: some View {
        Group {
            if ordered.isEmpty {
                ContentUnavailableView("No questions", systemImage: "questionmark.circle")
            } else {
                List {
                    ForEach(ordered, id: \.id) { question in
                        row(question)
                    }
                }
            }
        }
        .navigationTitle("Questions")
    }

    private func row(_ question: Rafiki_V1_Question) -> some View {
        Button {
            onOpen(question.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(QuestionDisplay.title(question))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                metadataLayout {
                    Text(QuestionDisplay.askedByName(question))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let created = QuestionDisplay.created(question) {
                        Text(created, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    turnBadge(question)
                    if QuestionDisplay.isRound(question) {
                        roundBadge
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOnline ? "" : "Offline")
    }

    private func turnBadge(_ question: Rafiki_V1_Question) -> some View {
        let waiting = !question.awaitingOperator
        let color: Color = waiting ? .orange : .accentColor
        return Text(waiting ? "Waiting on agent" : "Your turn")
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15))
            .clipShape(Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var roundBadge: some View {
        Text("Round")
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(.secondary)
            .background(Color.secondary.opacity(0.15))
            .clipShape(Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Part of a round")
    }
}
