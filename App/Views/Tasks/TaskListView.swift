import RafikiKit
import SwiftUI

extension TaskStanding {
    var color: Color {
        switch self {
        case .ready, .assigned, .dropped: .secondary
        case .inProgress: .accentColor
        case .waiting, .blocked, .abandoned: .orange
        case .completed: .green
        case .failed: .red
        }
    }
}

struct TaskSymbol: View {
    let standing: TaskStanding

    var body: some View {
        Image(systemName: standing.symbol)
            .foregroundStyle(standing.color)
            .frame(width: 18)
            .accessibilityLabel(standing.label)
            .help(standing.label)
    }
}

/// The tasks of one list. A click on a task shows the rest of it, and a click on the number of
/// another task goes there.
struct TaskListView: View {
    let list: TaskList
    let people: TaskPeople
    /// The number of the task to go to, taken when it is set.
    @Binding var target: String?
    let onOpenAgent: (String) -> Void
    @State private var expanded: Set<String> = []
    @State private var showsFinished = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The list of a project can have more than a thousand tasks.
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(list.open) { row($0) }
                    if !list.finished.isEmpty, !list.open.isEmpty { finishedHeader }
                    if showsFinished || list.open.isEmpty {
                        ForEach(list.finished) { row($0) }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: target, initial: true) { _, handle in
                guard let handle, let task = list[handle] else { return }
                target = nil
                expanded.insert(handle)
                if !task.state.isOpen { showsFinished = true }
                Task { @MainActor in
                    // The row has a place only once it is laid out.
                    await Task.yield()
                    withAnimation { proxy.scrollTo(task.id, anchor: .center) }
                }
            }
        }
    }

    private var failedCount: Int { list.finished.count { $0.state == .failed } }

    private var finishedHeader: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { showsFinished.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(showsFinished ? 90 : 0))
                    .frame(width: 18)
                Text("Finished (\(list.finished.count))")
                if failedCount > 0 {
                    Text("\(failedCount) failed").foregroundStyle(.red)
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsFinished ? "Expanded" : "Collapsed")
    }

    private func row(_ task: TaskEntry) -> some View {
        TaskRow(
            task: task, list: list, people: people, isExpanded: expanded.contains(task.handle),
            onToggle: {
                withAnimation(.easeOut(duration: 0.15)) {
                    if expanded.remove(task.handle) == nil { expanded.insert(task.handle) }
                }
            },
            onShow: { target = $0 }, onOpenAgent: onOpenAgent
        )
        .padding(.leading, CGFloat(task.depth) * 18)
        .id(task.id)
    }
}

private struct TaskRow: View {
    let task: TaskEntry
    let list: TaskList
    let people: TaskPeople
    let isExpanded: Bool
    let onToggle: () -> Void
    let onShow: (String) -> Void
    let onOpenAgent: (String) -> Void

    private var standing: TaskStanding { list.standing(of: task, people: people) }
    private var isOver: Bool { !task.state.isOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TaskSymbol(standing: standing)
                    Text(task.handle).monospacedDigit().foregroundStyle(.secondary)
                    Text(task.text)
                        .strikethrough(task.state == .dropped)
                        .foregroundStyle(isOver ? .secondary : .primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the details" : "Shows the details")
            Group {
                if !isOver || isExpanded { facts }
                if isExpanded { details }
            }
            .padding(.leading, 26)
        }
        .padding(8)
        .background(
            isExpanded ? Color.gray.opacity(0.15) : .clear,
            in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var facts: some View {
        if !task.name.isEmpty, !isExpanded {
            Text(task.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        TaskOwnerLabel(task: task, people: people, onOpenAgent: onOpenAgent)
        if !task.waitsFor.isEmpty, !isExpanded {
            Text(waitsText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        onShow(url.lastPathComponent)
                        return .handled
                    })
        }
    }

    /// The numbers are links, and those of finished tasks are crossed out.
    private var waitsText: AttributedString {
        var text = AttributedString("Waits for ")
        for (index, handle) in task.waitsFor.enumerated() {
            if index > 0 { text += AttributedString(", ") }
            var number = AttributedString(handle)
            number.link = URL(string: "task:///\(handle)")
            if let state = list[handle]?.state, state == .completed || state == .dropped {
                number.strikethroughStyle = .single
            }
            text += number
        }
        return text
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(standing.label, systemImage: standing.symbol)
                .foregroundStyle(standing.color)
            if !task.dropReason.isEmpty {
                Text(task.dropReason).textSelection(.enabled)
            }
            links("Waits for", list.blockers(of: task))
            links("Blocks", list.waiting(for: task))
            if !task.name.isEmpty { fact("Name", task.name) }
            ForEach(task.metadata.sorted { $0.key < $1.key }, id: \.key) { fact($0.key, $0.value) }
        }
        .font(.callout)
        .padding(.top, 4)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    @ViewBuilder private func links(_ title: String, _ tasks: [TaskEntry]) -> some View {
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                ForEach(tasks) { other in
                    Button {
                        onShow(other.handle)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            TaskSymbol(standing: list.standing(of: other, people: people))
                            Text(other.handle).monospacedDigit().foregroundStyle(.secondary)
                            Text(other.text).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Goes to the task")
                }
            }
        }
    }
}

/// Who has a task. An agent that is still in the list opens with a click.
private struct TaskOwnerLabel: View {
    let task: TaskEntry
    let people: TaskPeople
    let onOpenAgent: (String) -> Void

    var body: some View {
        Group {
            switch TaskOwner(task, people: people) {
            case .nobody:
                EmptyView()
            case .person(let name):
                Label(name, systemImage: "person")
            case .unknownAgent(_, let isGone):
                Label(isGone ? "Closed agent" : "Agent", systemImage: "person.slash")
            case .agent(let agent):
                Button {
                    onOpenAgent(agent.id)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: AgentRowText.symbol(for: agent))
                        Text(agent.title).foregroundStyle(Color.accentColor)
                        Text(AgentRowText.accessibilityLabel(for: agent))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the agent")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
