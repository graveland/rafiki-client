import RafikiKit
import RafikiSDK
import SwiftUI

/// What the memory list opens.
enum MemoryTarget: Hashable {
    case memory(String)
    /// A new one, with the name the operator starts from.
    case new(below: String)
}

/// The memories that agents share: a tree, a search through it, and the deleted ones. On the Mac a
/// memory opens beside the list.
struct MemoryView: View {
    private enum Page { case memories, deleted }

    let model: AppModel
    let session: ServerSession
    #if os(macOS)
        @State private var selected: MemoryTarget?
        @State private var draft: MemoryEditor?
    #else
        let onOpen: (MemoryTarget) -> Void
    #endif
    @State private var page = Page.memories
    @State private var trash: MemoryTrash

    private var browser: MemoryBrowser { session.memories }

    #if os(macOS)
        init(model: AppModel, session: ServerSession) {
            self.model = model
            self.session = session
            _trash = State(initialValue: MemoryTrash(client: session.client))
        }
    #else
        init(
            model: AppModel, session: ServerSession, onOpen: @escaping (MemoryTarget) -> Void
        ) {
            self.model = model
            self.session = session
            self.onOpen = onOpen
            _trash = State(initialValue: MemoryTrash(client: session.client))
        }
    #endif

    var body: some View {
        content
            .task(id: browser.query) {
                // One question for a pause in typing, not one for every key.
                if !browser.query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { await browser.reload() }
            }
            .task(id: page) { if page == .deleted { await trash.load() } }
    }

    #if os(macOS)
        private var content: some View {
            HSplitView {
                listPane.frame(minWidth: 280, idealWidth: 340, maxWidth: 520, maxHeight: .infinity)
                Group {
                    if let draft {
                        MemoryEditorView(editor: draft, onChanged: changed) { self.draft = nil }
                            .id(ObjectIdentifier(draft))
                    } else if case .memory(let path) = selected {
                        MemoryEditorView(editor: browser.editor(for: path), onChanged: changed)
                            .id(path)
                    } else {
                        ContentUnavailableView("Select a memory", systemImage: "brain")
                    }
                }
                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
            .onChange(of: selected) { _, new in
                // Typed text is not thrown away by a click.
                if new != nil, draft?.hasChanges != true { draft = nil }
            }
        }

        private func changed(_ old: String?, _ path: String?) {
            draft = nil
            selected = path.map(MemoryTarget.memory)
            Task { await browser.changed(old, to: path) }
        }

        private func open(_ target: MemoryTarget) {
            if case .new(let below) = target {
                if draft?.hasChanges != true { draft = browser.newMemory(below: below) }
                selected = nil
            } else {
                selected = target
            }
        }

        /// A new memory starts beside the one that is open.
        private var place: String {
            guard case .memory(let path) = selected, let dot = path.lastIndex(of: ".") else { return "" }
            return String(path[..<dot])
        }
    #else
        private var content: some View {
            listPane
                .navigationTitle("Memory")
                .navigationBarTitleDisplayMode(.inline)
        }

        private func open(_ target: MemoryTarget) { onOpen(target) }
        private var place: String { "" }
    #endif

    private var listPane: some View {
        @Bindable var browser = browser
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $browser.query, prompt: Text("Search memories"))
                    .accessibilityLabel("Search")
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #else
                        .onExitCommand { browser.query = "" }
                    #endif
                    .disabled(page == .deleted)
                if browser.isLoading || trash.isLoading { ProgressView().controlSize(.small) }
                Button("New memory", systemImage: "plus") { open(.new(below: place)) }
                    .labelStyle(.iconOnly)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            Divider()
            Picker("Show", selection: $page) {
                Text("Memories").tag(Page.memories)
                Text("Deleted").tag(Page.deleted)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            switch page {
            case .memories: memories
            case .deleted: MemoryTrashList(trash: trash) { await browser.changed(nil, to: $0) }
            }
        }
    }

    private var memories: some View {
        list
            .listStyle(.plain)
            .overlay {
                if browser.error == nil {
                    if !browser.isLoaded {
                        ProgressView()
                    } else if !browser.searched.isEmpty, browser.hits.isEmpty {
                        ContentUnavailableView.search(text: browser.searched)
                    } else if browser.searched.isEmpty, browser.nodes.isEmpty {
                        ContentUnavailableView("No memories", systemImage: "brain")
                    }
                }
            }
    }

    #if os(macOS)
        private var list: some View { List(selection: $selected) { rows } }
    #else
        private var list: some View { List { rows } }
    #endif

    @ViewBuilder private var rows: some View {
        if let error = browser.error {
            Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
        }
        if browser.searched.isEmpty {
            ForEach(browser.nodes) { node in nodeRow(node) }
        } else {
            ForEach(browser.hits) { hit in
                entry(.memory(hit.path)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.path).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                        Text(marked(hit.text, browser.searched))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder private func nodeRow(_ node: MemoryNode) -> some View {
        let isOpen = browser.expanded.contains(node.path)
        HStack(spacing: 4) {
            Button {
                Task { await browser.toggle(node.path) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(node.below > 0 ? 1 : 0)
            .disabled(node.below == 0)
            .accessibilityHidden(node.below == 0)
            .accessibilityLabel(isOpen ? "Collapse \(node.label)" : "Expand \(node.label)")
            if node.isMemory {
                entry(.memory(node.path)) { nodeLabel(node) }
            } else {
                // There is nothing to read here, so the whole row opens the level.
                Button {
                    Task { await browser.toggle(node.path) }
                } label: {
                    nodeLabel(node).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, CGFloat(node.depth) * 16)
        .tag(MemoryTarget.memory(node.path))
        .selectionDisabled(!node.isMemory)
    }

    private func nodeLabel(_ node: MemoryNode) -> some View {
        HStack(spacing: 6) {
            Text(node.label)
                .foregroundStyle(node.isMemory ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if browser.isUnsaved(node.path) {
                Circle().fill(.orange).frame(width: 6, height: 6).accessibilityLabel("Not saved")
            }
            Spacer(minLength: 8)
            if node.below > 0 {
                Text(node.below, format: .number)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A row that opens a memory: the list's selection on the Mac, a push on the iPad.
    @ViewBuilder private func entry<Label: View>(
        _ target: MemoryTarget, @ViewBuilder label: () -> Label
    ) -> some View {
        #if os(macOS)
            label().frame(maxWidth: .infinity, alignment: .leading).tag(target)
        #else
            Button {
                open(target)
            } label: {
                label().frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        #endif
    }
}

private struct MemoryTrashList: View {
    let trash: MemoryTrash
    /// A memory came back under this name.
    let onRestored: (String) async -> Void

    var body: some View {
        List {
            if let error = trash.error {
                Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
            }
            ForEach(trash.entries, id: \.id) { entry in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(VisibleText(entry.path).plain).lineLimit(2).truncationMode(.middle)
                        if entry.hasDeletedAt {
                            Text(
                                "Deleted \(entry.deletedAt.date.formatted(.relative(presentation: .named)))"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Restore") { restore(entry) }.buttonStyle(.bordered)
                }
                .contextMenu {
                    Button("Restore") { restore(entry) }
                    if trash.together(with: entry) > 1 {
                        Button("Restore everything deleted with it") { restore(entry, withBatch: true) }
                    }
                }
            }
            if trash.hasMore {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .id(trash.entries.count)
                    .onAppear { Task { await trash.loadMore() } }
            }
        }
        .listStyle(.plain)
        .disabled(trash.isRestoring)
        .overlay {
            if trash.isLoaded, trash.entries.isEmpty, !trash.hasMore, trash.error == nil {
                ContentUnavailableView("Nothing is deleted", systemImage: "trash")
            }
        }
    }

    private func restore(_ entry: Rafiki_V1_MemoryTrashEntry, withBatch: Bool = false) {
        Task {
            if await trash.restore(entry, withBatch: withBatch) { await onRestored(entry.path) }
        }
    }
}

/// One memory: its text, and editing, renaming and deleting it.
struct MemoryEditorView: View {
    @Bindable var editor: MemoryEditor
    /// The name it had, and the one it has now: nil for a new or a deleted one.
    let onChanged: (String?, String?) -> Void
    /// Gives up a new memory.
    var onCancelNew: () -> Void = {}
    @State private var asksToDelete = false
    @State private var asksToDiscard = false
    @State private var newName: String?
    @FocusState private var focus: Field?

    private enum Field { case path, body }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding()
            if let error = editor.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding([.horizontal, .bottom])
            }
            Divider()
            if editor.isEditing {
                TextEditor(text: $editor.body)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .focused($focus, equals: .body)
                Divider()
                Text("\(editor.size.formatted()) of \(MemoryEditor.limit.formatted()) bytes")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(editor.size > MemoryEditor.limit ? .red : .secondary)
                    .padding(8)
            } else if let row = editor.row {
                ScrollView {
                    MarkedText(text: VisibleText(row.body))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            } else {
                Group {
                    if editor.error == nil { ProgressView() } else { Color.clear }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task { await editor.load() }
        .onAppear { if editor.isNew { focus = .path } }
        .alert("Delete \(editor.path)?", isPresented: $asksToDelete) {
            Button("Delete", role: .destructive) {
                Task { if await editor.delete() { onChanged(editor.path, nil) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Agents no longer find it. It can be restored from the deleted memories.")
        }
        .alert("Discard what you typed?", isPresented: $asksToDiscard) {
            Button("Discard", role: .destructive) { discard() }
            Button("Keep editing", role: .cancel) {}
        }
        .alert(
            "Rename",
            isPresented: Binding(get: { newName != nil }, set: { if !$0 { newName = nil } })
        ) {
            TextField("Name", text: Binding(get: { newName ?? "" }, set: { newName = $0 }))
                .autocorrectionDisabled()
            Button("Rename") {
                let (old, new) = (editor.path, newName ?? "")
                Task { if new != old, await editor.move(to: new) { onChanged(old, new) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        #if os(iOS)
            .navigationTitle(editor.isNew ? "New memory" : "Memory")
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if editor.isNew {
                    TextField("Name", text: $editor.path, prompt: Text("user.tools.editor"))
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                        .focused($focus, equals: .path)
                        .accessibilityLabel("Name")
                        .onSubmit { focus = .body }
                } else {
                    Text(editor.path).font(.headline).textSelection(.enabled)
                }
                if editor.path.contains(".auto-load.") {
                    Label("New sessions start with this text", systemImage: "text.badge.checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let facts { Text(facts).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            if editor.isBusy { ProgressView().controlSize(.small) }
            if editor.isEditing {
                Button("Cancel") { if editor.hasChanges { asksToDiscard = true } else { discard() } }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!editor.canSave)
            } else if editor.row != nil {
                Button("Edit") {
                    editor.edit()
                    focus = .body
                }
                Menu {
                    Button("Rename") { newName = editor.path }
                    Button("Delete", role: .destructive) { asksToDelete = true }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("More")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
            }
        }
    }

    private var facts: String? {
        guard let row = editor.row else { return nil }
        var facts: [String] = []
        if row.hasUpdatedAt {
            facts.append("Changed \(row.updatedAt.date.formatted(.relative(presentation: .named)))")
        }
        if row.hasValidUntil {
            let date = row.validUntil.date
            facts.append(
                "\(date < .now ? "Expired" : "Expires") \(date.formatted(.relative(presentation: .named)))")
        }
        return facts.isEmpty ? nil : facts.joined(separator: " \u{00B7} ")
    }

    private func save() {
        Task {
            let isNew = editor.isNew
            if await editor.save(), isNew { onChanged(nil, editor.path) }
        }
    }

    private func discard() {
        if editor.isNew { onCancelNew() } else { Task { await editor.cancel() } }
    }
}
