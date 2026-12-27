import RafikiKit
import RafikiSDK
import SwiftUI

/// Finds a conversation by what was said in it or by its name. Without a query it lists all of
/// them, the last active first. On the Mac the conversation opens beside the list.
struct ConversationSearchView: View {
    let model: AppModel
    let client: RafikiClient
    #if os(macOS)
        let onOpenAgent: (String) -> Void
        let onFork: (ForkSource) -> Void
        @State private var selected: ConversationTarget?
        @FocusState private var isSearching: Bool
    #else
        let onOpen: (ConversationTarget) -> Void
    #endif
    @State private var search: ConversationSearch

    #if os(macOS)
        init(
            model: AppModel, client: RafikiClient, onOpenAgent: @escaping (String) -> Void,
            onFork: @escaping (ForkSource) -> Void
        ) {
            self.model = model
            self.client = client
            self.onOpenAgent = onOpenAgent
            self.onFork = onFork
            _search = State(initialValue: ConversationSearch(client: client))
        }
    #else
        init(
            model: AppModel, client: RafikiClient, onOpen: @escaping (ConversationTarget) -> Void
        ) {
            self.model = model
            self.client = client
            self.onOpen = onOpen
            _search = State(initialValue: ConversationSearch(client: client))
        }
    #endif

    var body: some View {
        content
            .task(id: search.key) {
                // One question for a pause in typing, not one for every key.
                if !search.query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { await search.reload() }
            }
    }

    #if os(macOS)
        private var content: some View {
            HSplitView {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $search.query, prompt: Text("Search conversations"))
                            .textFieldStyle(.plain)
                            .focused($isSearching)
                            .onExitCommand { search.query = "" }
                        if search.isLoading { ProgressView().controlSize(.small) }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    Divider()
                    options.padding(.horizontal, 12).padding(.vertical, 8)
                    list
                }
                .frame(minWidth: 280, idealWidth: 360, maxWidth: 520, maxHeight: .infinity)
                Group {
                    if let selected {
                        ConversationReaderView(
                            client: client, target: selected, model: model, onOpenAgent: onOpenAgent,
                            onFork: onFork
                        )
                        .id(selected)
                    } else {
                        ContentUnavailableView("Select a conversation", systemImage: "text.bubble")
                    }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
            .onAppear { isSearching = true }
            .onChange(of: model.searchRequests) { _, _ in isSearching = true }
        }
    #else
        private var content: some View {
            VStack(spacing: 0) {
                options.padding(.horizontal).padding(.vertical, 8)
                list
            }
            .searchable(
                text: $search.query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search conversations"
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
        }
    #endif

    @ViewBuilder private var options: some View {
        if search.searched.isEmpty {
            Picker("Show", selection: $search.filter) {
                Text("All").tag(ConversationSearch.Filter.all)
                Text("Open").tag(ConversationSearch.Filter.open)
                Text("Finished").tag(ConversationSearch.Filter.finished)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } else {
            Picker("Order", selection: $search.order) {
                Text("Best match").tag(ConversationSearch.Order.best)
                Text("Newest").tag(ConversationSearch.Order.newest)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    #if os(macOS)
        private var list: some View {
            List(selection: $selected) { listContent }
                .listStyle(.inset)
                .overlay { emptyState }
        }
    #else
        private var list: some View {
            List { listContent }
                .listStyle(.plain)
                .listSectionSpacing(0)
                .environment(\.defaultMinListHeaderHeight, 0)
                .overlay { emptyState }
        }
    #endif

    @ViewBuilder private var listContent: some View {
        if let error = search.error {
            Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
        }
        if search.searched.isEmpty {
            ForEach(search.rows) { row in browseRow(row) }
            if search.hasMore {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .id(search.rows.count)
                    .onAppear { Task { await search.loadMore() } }
            }
        } else {
            if !search.named.isEmpty {
                Section("Names") {
                    ForEach(search.named) { row in
                        entry(row.target) { ConversationRowLabel(row: row, query: search.searched) }
                    }
                }
            }
            ForEach(search.matches) { match in
                Section {
                    ForEach(match.passages) { passage in
                        entry(passage.target) {
                            Text(marked(passage.text, search.searched))
                                .font(.callout)
                                .lineLimit(4)
                                .padding(.vertical, 2)
                        }
                    }
                } header: {
                    MatchHeader(match: match)
                }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if search.error == nil {
            if search.searched.isEmpty {
                if search.rows.isEmpty {
                    if search.isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView("No conversations", systemImage: "text.bubble")
                    }
                }
            } else if search.matches.isEmpty, search.named.isEmpty {
                ContentUnavailableView.search(text: search.searched)
            }
        }
    }

    private func browseRow(_ row: ConversationRow) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Button {
                Task { await search.toggle(row.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(search.expanded.contains(row.id) ? 90 : 0))
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(row.childCount > 0 ? 1 : 0)
            .disabled(row.childCount == 0)
            .accessibilityHidden(row.childCount == 0)
            .accessibilityLabel(search.expanded.contains(row.id) ? "Collapse" : "Expand")
            entry(row.target) { ConversationRowLabel(row: row) }
        }
        .padding(.leading, CGFloat(row.depth) * 16)
        .tag(row.target)
    }

    /// A row that opens a conversation: the list's selection on the Mac, a push on the phone.
    @ViewBuilder private func entry<Label: View>(
        _ target: ConversationTarget, @ViewBuilder label: () -> Label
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
}

/// `text` with the searched words standing out.
func marked(_ text: String, _ query: String) -> AttributedString {
    var result = AttributedString(text)
    for range in SearchText.matches(of: query, in: text) {
        guard let range = Range(range, in: result) else { continue }
        result[range].inlinePresentationIntent = .stronglyEmphasized
        result[range].backgroundColor = .yellow.opacity(0.3)
    }
    return result
}

private struct MatchHeader: View {
    let match: ConversationMatch

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                Text(match.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if let date = match.date { ConversationDate(date: date) }
            }
            // A header dims the styles, and keeps the colors.
            .foregroundStyle(Color.primary)
            if !match.subject.isEmpty {
                Text(match.subject).font(.caption).foregroundStyle(Color.secondary).lineLimit(2)
            }
            let facts = ConversationRowLabel.facts(match.row, repo: match.repo)
            if !facts.isEmpty {
                Text(facts).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
            }
        }
        .textCase(nil)
        .padding(.top, 6)
    }
}

private struct ConversationRowLabel: View {
    let row: ConversationRow
    var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(marked(row.title, query)).lineLimit(1)
                Spacer(minLength: 8)
                if let date = row.lastActivity { ConversationDate(date: date) }
            }
            Text(Self.facts(row)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    static func facts(_ row: ConversationRow?, repo: String = "") -> String {
        var facts: [String] = []
        if let row {
            switch row.state {
            case .open: facts.append("Open")
            case .exited: facts.append("Exited")
            case .closed: facts.append("Closed")
            case .noAgent: break
            }
            if !row.model.isEmpty { facts.append(row.model) }
            if row.costUSD > 0 { facts.append(row.costUSD.formatted(.currency(code: "USD"))) }
        }
        if !repo.isEmpty { facts.append(repo) }
        return facts.joined(separator: " \u{00B7} ")
    }
}

/// The time for today, else the day.
private struct ConversationDate: View {
    let date: Date

    var body: some View {
        Text(
            Calendar.current.isDateInToday(date)
                ? date.formatted(date: .omitted, time: .shortened)
                : date.formatted(date: .abbreviated, time: .omitted)
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .fixedSize()
    }
}
