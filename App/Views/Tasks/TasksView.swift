import RafikiKit
import SwiftUI

/// A task list, and the task in it to go to.
struct TaskTarget: Hashable {
    let scope: String
    var handle: String?
}

/// Every task list of the server, with a search over all tasks. On the Mac the list opens beside it.
struct TasksView: View {
    let session: ServerSession
    #if os(macOS)
        let onOpenAgent: (String) -> Void
        @State private var selected: TaskTarget?
    #else
        let onOpen: (TaskTarget) -> Void
    #endif
    @State private var query = ""
    @State private var filter = TaskOverview.Filter.all
    @State private var showsOld = false

    private var store: TaskStore { session.tasks }
    private var searched: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Whether single tasks are shown and not whole lists.
    private var showsTasks: Bool { !searched.isEmpty || filter != .all }

    var body: some View {
        content
            .task { await store.showOverview() }
            .task(id: "\(showsTasks) \(store.hasEverything) \(store.hasLedgers)") {
                if showsTasks, store.hasLedgers { await store.loadEverything() }
            }
    }

    #if os(macOS)
        private var content: some View {
            HSplitView {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $query, prompt: Text("Search tasks"))
                            .textFieldStyle(.plain)
                            .onExitCommand { query = "" }
                        if store.isLoading { ProgressView().controlSize(.small) }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    Divider()
                    filterPicker
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    List(selection: $selected) { rows }
                        .listStyle(.inset)
                        .overlay { emptyState }
                }
                .frame(minWidth: 280, idealWidth: 360, maxWidth: 520, maxHeight: .infinity)
                Group {
                    if let selected {
                        TaskListPage(session: session, target: selected, onOpenAgent: onOpenAgent)
                            .id(selected)
                    } else {
                        ContentUnavailableView("Select a list", systemImage: "checklist")
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
        }
    #else
        private var content: some View {
            List { rows }
                .listStyle(.insetGrouped)
                .overlay { emptyState }
                .searchable(
                    text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search tasks"
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .navigationTitle("Tasks")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .primaryAction) { filterPicker } }
        }
    #endif

    private var filterPicker: some View {
        Picker("Show", selection: $filter) {
            ForEach(TaskOverview.Filter.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder private var rows: some View {
        let people = session.taskPeople
        let (current, old) = TaskOverview.split(store.ledgers, people: people)
        if let error = store.error {
            Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
        }
        if showsTasks {
            let current = matches(current, people)
            let old = matches(old, people)
            ForEach(current) { matchSection($0, people) }
            if !old.isEmpty {
                // Somebody who searches wants to see what there is. What an old list still has
                // open is mostly forgotten.
                if searched.isEmpty { oldHeader(old.reduce(0) { $0 + $1.tasks.count }, "Tasks in old lists") }
                if !searched.isEmpty || showsOld { ForEach(old) { matchSection($0, people) } }
            }
        } else {
            Section { ForEach(current) { ledgerRow($0, people) } }
            if !old.isEmpty {
                Section {
                    oldHeader(old.count, "Old lists")
                    if showsOld { ForEach(old) { ledgerRow($0, people) } }
                }
            }
        }
    }

    private func matches(_ ledgers: [TaskLedger], _ people: TaskPeople) -> [TaskOverview.Match] {
        TaskOverview.matches(
            in: ledgers, lists: store.lists, query: searched, filter: filter, people: people)
    }

    private func oldHeader(_ count: Int, _ title: String) -> some View {
        Button {
            withAnimation { showsOld.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(showsOld ? 90 : 0))
                Text("\(title) (\(count))")
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsOld ? "Expanded" : "Collapsed")
    }

    private func ledgerRow(_ ledger: TaskLedger, _ people: TaskPeople) -> some View {
        entry(TaskTarget(scope: ledger.scope)) {
            LedgerLabel(ledger: ledger, title: ledger.title(people: people, names: store.names))
        }
        .task { await loadName(of: ledger, people) }
    }

    private func matchSection(_ match: TaskOverview.Match, _ people: TaskPeople) -> some View {
        Section {
            ForEach(match.tasks) { task in
                entry(TaskTarget(scope: task.scope, handle: task.handle)) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let list = store.lists[task.scope] {
                            TaskSymbol(standing: list.standing(of: task, people: people))
                        }
                        Text(task.handle).monospacedDigit().foregroundStyle(.secondary)
                        Text(marked(task.text, searched)).lineLimit(3)
                    }
                }
            }
        } header: {
            HStack {
                Text(match.ledger.title(people: people, names: store.names))
                Spacer(minLength: 8)
                if let date = match.ledger.startedAt { ConversationDate(date: date) }
            }
            .textCase(nil)
            .task { await loadName(of: match.ledger, people) }
        }
    }

    private func loadName(of ledger: TaskLedger, _ people: TaskPeople) async {
        if let id = ledger.agentID, people.agent(id) == nil { await store.loadName(id) }
    }

    /// The list's selection on the Mac, a push on the phone.
    @ViewBuilder private func entry<Label: View>(
        _ target: TaskTarget, @ViewBuilder label: () -> Label
    ) -> some View {
        #if os(macOS)
            label().frame(maxWidth: .infinity, alignment: .leading).tag(target)
        #else
            Button {
                onOpen(target)
            } label: {
                label().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder private var emptyState: some View {
        if store.error == nil {
            if !store.hasLedgers || showsTasks && !store.hasEverything && store.lists.isEmpty {
                ProgressView()
            } else if store.ledgers.isEmpty {
                ContentUnavailableView("No tasks", systemImage: "checklist")
            } else if showsTasks, store.hasEverything,
                matches(store.ledgers, session.taskPeople).isEmpty
            {
                if searched.isEmpty {
                    ContentUnavailableView("No such tasks", systemImage: "checklist")
                } else {
                    ContentUnavailableView.search(text: searched)
                }
            }
        }
    }
}

private struct LedgerLabel: View {
    let ledger: TaskLedger
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).lineLimit(1)
                Spacer(minLength: 8)
                if let date = ledger.startedAt { ConversationDate(date: date) }
            }
            HStack(spacing: 8) {
                if ledger.openCount > 0 {
                    ProgressView(value: Double(ledger.completedCount), total: Double(ledger.plannedCount))
                        .frame(width: 60)
                        .accessibilityHidden(true)
                }
                Text(facts)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    private var facts: String {
        var facts = ["\(ledger.completedCount) of \(ledger.plannedCount) done"]
        for (state, name) in [(TaskState.blocked, "blocked"), (.failed, "failed"), (.orphaned, "abandoned")] {
            if let count = ledger.counts[state], count > 0 { facts.append("\(count) \(name)") }
        }
        return facts.joined(separator: " \u{00B7} ")
    }
}

/// One list of the overview.
struct TaskListPage: View {
    let session: ServerSession
    let onOpenAgent: (String) -> Void
    private let scope: String
    @State private var target: String?

    init(session: ServerSession, target: TaskTarget, onOpenAgent: @escaping (String) -> Void) {
        self.session = session
        self.onOpenAgent = onOpenAgent
        scope = target.scope
        _target = State(initialValue: target.handle)
    }

    private var store: TaskStore { session.tasks }

    private var title: String {
        let row = store.ledgers.first { $0.scope == scope }
        return row?.title(people: session.taskPeople, names: store.names) ?? scope
    }

    /// The agent that the list belongs to, while it is still there.
    private var agent: Agent? {
        TaskLedger.agentID(scope).flatMap { session.taskPeople.agent($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                HStack {
                    Text(title).font(.headline).lineLimit(1)
                    Spacer()
                    openButton
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                Divider()
            #endif
            if let error = store.listErrors[scope] {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding()
            }
            if let list = store.lists[scope] {
                if list.tasks.isEmpty {
                    ContentUnavailableView("No tasks", systemImage: "checklist")
                } else {
                    TaskListView(
                        list: list, people: session.taskPeople, target: $target, onOpenAgent: onOpenAgent)
                }
            } else if store.listErrors[scope] == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .task(id: scope) { await store.showList(scope) }
        #if os(iOS)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .primaryAction) { openButton } }
        #endif
    }

    @ViewBuilder private var openButton: some View {
        if let agent {
            Button("Open agent") { onOpenAgent(agent.id) }
        }
    }
}
