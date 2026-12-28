import RafikiKit
import RafikiSDK
import SwiftUI

/// What waits for the person on one server: questions, the operator's turn first and oldest first,
/// then proposed changes of instructions, then the results that were not read, then phones that no
/// longer get notifications.
struct ForYouView: View {
    let session: ServerSession
    let onOpenQuestion: (String) -> Void
    let onOpenProposal: (String) -> Void
    let onOpenAgent: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var metadataLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 6))
    }

    var body: some View {
        let questions = QuestionPages.queueOrder(session.questions.questions)
        let proposals = session.memory.items
        let results = session.notices.results
        let phones = session.phones.phones
        Group {
            if questions.isEmpty, proposals.isEmpty, results.isEmpty, phones.isEmpty {
                ContentUnavailableView(
                    "Nothing waits for you", systemImage: "checkmark.circle",
                    description: Text("Questions, memory approvals and results of agents come here."))
            } else {
                List {
                    if !questions.isEmpty {
                        Section("Questions") { ForEach(questions, id: \.id) { row($0) } }
                    }
                    if !proposals.isEmpty {
                        Section("Memory approvals") { ForEach(proposals, id: \.id) { row($0) } }
                    }
                    if !results.isEmpty {
                        Section("Results") { ForEach(results, id: \.id) { row($0) } }
                    }
                    if !phones.isEmpty {
                        Section("Phones") { ForEach(phones, id: \.id) { row($0) } }
                    }
                }
            }
        }
        .navigationTitle("For you")
    }

    private func row(_ item: Rafiki_V1_PendingMemory) -> some View {
        let agent = session.agents.tree.agent(item.pendingByChild)?.title
        return Button {
            onOpenProposal(item.id)
        } label: {
            label(
                VisibleText(item.path).plain, agent: agent,
                date: item.hasPendingAt ? item.pendingAt.date : nil,
                detail: MemoryDiff.Change(item).title)
        }
        .buttonStyle(.plain)
    }

    private func row(_ result: Rafiki_V1_Notice) -> some View {
        Button {
            onOpenAgent(result.agentID)
            session.notices.see([result])
        } label: {
            label(
                result.title, agent: session.agents.tree.agent(result.agentID)?.title ?? result.agentName,
                date: result.createdAt.date, detail: nil)
        }
        .buttonStyle(.plain)
        .contextMenu { dismiss(result) }
        .swipeActions { dismiss(result) }
    }

    private func row(_ phone: Rafiki_V1_PushDevice) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(phone.name.isEmpty ? "A phone" : phone.name) gets no notifications")
                Text(
                    phone.state == .signedOut
                        ? "Its login has expired. Sign in on it again."
                        : "Open Rafiki on it to turn them on again."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Remove") { session.phones.remove(phone) }
                .help("For a phone you no longer use")
        }
    }

    private func dismiss(_ result: Rafiki_V1_Notice) -> some View {
        Button("Dismiss", systemImage: "checkmark") { session.notices.see([result]) }
    }

    private func label(_ title: String, agent: String?, date: Date?, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            metadataLayout {
                if let agent, !agent.isEmpty { Text(agent).lineLimit(1) }
                if let date { Text(date, style: .relative).lineLimit(1) }
                if let detail { Text(detail).lineLimit(1) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func row(_ question: Rafiki_V1_Question) -> some View {
        Button {
            onOpenQuestion(question.id)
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
        .accessibilityValue(session.isOnline ? "" : "Offline")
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
