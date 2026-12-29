import RafikiKit
import SwiftUI

/// The tasks that a conversation is about: those of its agent, and the one that the agent was
/// started for.
struct ConversationTasks {
    var own: TaskList?
    /// The list of the agent that started this one.
    var parent: TaskList?
    var parentTitle = ""
    /// The number of this agent's task in the parent's list.
    var given: String?
    let people: TaskPeople
    let openAgent: (String) -> Void

    /// Nil when nothing is left to do.
    var line: String? {
        if let text = own?.summary(people: people) { return text }
        guard let given, let task = parent?[given], task.state.isOpen else { return nil }
        return "Task \(given) of \(parentTitle) \u{00B7} \(task.text)"
    }
}

/// The line above the message box about the tasks of the agent. A click shows all of them.
struct TaskLine: View {
    let text: String
    let tasks: ConversationTasks
    @State private var showsList = false

    var body: some View {
        Button {
            showsList = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checklist").foregroundStyle(.tint)
                Text(text).foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.footnote)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 6)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows all tasks")
        .popover(isPresented: $showsList, arrowEdge: .aboveLine) {
            TaskPopover(tasks: tasks) { id in
                showsList = false
                tasks.openAgent(id)
            }
            .presentationCompactAdaptation(.sheet)
            .presentationDetents([.medium, .large])
        }
    }
}

private struct TaskPopover: View {
    let tasks: ConversationTasks
    let onOpenAgent: (String) -> Void
    @State private var showsParent: Bool
    @State private var target: String?

    init(tasks: ConversationTasks, onOpenAgent: @escaping (String) -> Void) {
        self.tasks = tasks
        self.onOpenAgent = onOpenAgent
        let hasOwn = tasks.own?.tasks.isEmpty == false
        _showsParent = State(initialValue: !hasOwn)
        _target = State(initialValue: hasOwn ? nil : tasks.given)
    }

    private var hasBoth: Bool { tasks.own?.tasks.isEmpty == false && tasks.given != nil }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if hasBoth {
                    Picker("Tasks", selection: $showsParent) {
                        Text("Own tasks").tag(false)
                        Text(tasks.parentTitle).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } else {
                    Text(showsParent ? "Tasks of \(tasks.parentTitle)" : "Tasks")
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)
            // A scroll view that touches the title draws its text behind it.
            Divider()
            if let list = showsParent ? tasks.parent : tasks.own {
                TaskListView(
                    list: list, people: tasks.people, target: $target, onOpenAgent: onOpenAgent
                )
                .id(list.scope)
            }
        }
        .onChange(of: showsParent) { _, parent in target = parent ? tasks.given : nil }
        #if os(macOS)
            .frame(width: 480, height: height)
        #else
            .frame(idealWidth: 480, idealHeight: height)
        #endif
    }

    /// A list scrolls, so it has no height of its own to ask for.
    private var height: CGFloat {
        let shown = (showsParent ? tasks.parent : tasks.own)?.open.count ?? 0
        return min(max(CGFloat(shown) * 56 + 110, 260), 560)
    }
}
