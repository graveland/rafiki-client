import RafikiKit
import RafikiSDK
import SwiftUI

/// The searchable list of models for a new agent. On the Mac the arrow keys move through the
/// list and Return picks while the search field keeps the keyboard.
struct ModelPickerView<Form: ModelChoosing>: View {
    @Bindable var form: Form
    let onDone: () -> Void
    @State private var highlighted: String?
    @FocusState private var searchFocused: Bool

    private typealias Entry = ModelEntry

    private var emptyEntries: [Entry] {
        isPlain && form.emptyModelTitle != nil ? [Entry(id: "default", row: nil)] : []
    }

    private var isPlain: Bool {
        form.modelQuery.text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var recent: [Entry] {
        isPlain ? form.recentModels.map { Entry(id: "recent/\($0.id)", row: $0) } : []
    }

    var body: some View {
        let found = form.modelQuery.apply(to: form.models)
        let recent = recent
        let listed = found.map { Entry(id: "all/\($0.id)", row: $0) }
        let entries = emptyEntries + recent + listed
        NavigationStack {
            VStack(spacing: 0) {
                searchField(entries)
                filterBar(count: found.count)
                Divider()
                ScrollViewReader { proxy in
                    List {
                        ForEach(emptyEntries) { entryRow($0) }
                        if !recent.isEmpty {
                            heading("Recent")
                            ForEach(recent) { entryRow($0) }
                            heading("All models")
                        }
                        ForEach(listed) { entryRow($0) }
                    }
                    .listStyle(.plain)
                    .overlay { if found.isEmpty, recent.isEmpty { emptyState } }
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: form.modelQuery) { old, new in
                        guard old != new else { return }
                        #if os(macOS)
                            highlighted = isPlain ? nil : entries.first?.id
                        #endif
                        if let first = entries.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
            .navigationTitle("Model")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDone)
                        #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                        #endif
                }
            }
        }
        #if os(macOS)
            .frame(width: 760, height: 600)
            .onAppear { searchFocused = true }
            .onWindowKeyDown { event in handleKey(event, entries: entries) }
        #endif
        .onDisappear { form.modelQuery.text = "" }
    }

    // MARK: - Search and filters

    private func searchField(_ entries: [Entry]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search by name or id", text: $form.modelQuery.text)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                #endif
            if !form.modelQuery.text.isEmpty {
                Button {
                    form.modelQuery.text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.top, 10)
    }

    private func filterBar(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    choice("Sort", selection: $form.modelQuery.sort) {
                        ForEach(ModelQuery.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    choice("Provider", selection: $form.modelQuery.provider) {
                        Text("Any provider").tag(String?.none)
                        ForEach(ModelFacts.providers(form.models), id: \.self) {
                            Text($0).tag(String?.some($0))
                        }
                    }
                    choice("Input price", selection: $form.modelQuery.maxPrice) {
                        Text("Any price").tag(Double?.none)
                        Text("Free").tag(Double?.some(0))
                        ForEach([0.5, 1, 3, 5, 10], id: \.self) { price in
                            Text("Up to $\(price.formatted()) per M").tag(Double?.some(price))
                        }
                    }
                    choice("Context", selection: $form.modelQuery.minContext) {
                        Text("Any context").tag(Int32?.none)
                        ForEach([128_000, 200_000, 400_000, 1_000_000] as [Int32], id: \.self) {
                            Text("\(ModelFacts.tokens($0)) or more").tag(Int32?.some($0))
                        }
                    }
                    Toggle("Tools", isOn: $form.modelQuery.tools)
                    Toggle("Images", isOn: $form.modelQuery.vision)
                    Toggle("Reasoning", isOn: $form.modelQuery.reasoning)
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .padding(.horizontal)
            }
            HStack(spacing: 8) {
                Text("\(count) of \(form.models.count) models")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if form.modelQuery.hasFilters {
                    Button("Reset filters") {
                        let text = form.modelQuery.text
                        form.modelQuery.clear()
                        form.modelQuery.text = text
                    }
                    .buttonStyle(.borderless)
                }
            }
            .font(.caption)
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
    }

    private func choice<Value: Hashable>(
        _ title: String, selection: Binding<Value>, @ViewBuilder options: () -> some View
    ) -> some View {
        Picker(title, selection: selection, content: options)
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(title)
    }

    // MARK: - Rows

    /// A row and not a section header, which would stay on top and cover the first result.
    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .listRowSeparator(.hidden)
    }

    private func entryRow(_ entry: Entry) -> some View {
        let id = entry.row?.id ?? ""
        return Button {
            pick(entry)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark")
                    .opacity(form.model == id ? 1 : 0)
                    .accessibilityHidden(true)
                if let row = entry.row {
                    ModelRowContent(row: row)
                } else {
                    Text(form.emptyModelTitle ?? "").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(form.model == id ? .isSelected : [])
        .listRowBackground(
            highlighted == entry.id ? Color.accentColor.opacity(0.25) : Color.clear
        )
        .id(entry.id)
    }

    @ViewBuilder private var emptyState: some View {
        if form.models.isEmpty {
            if let error = form.loadError {
                ContentUnavailableView(
                    "No models", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        } else {
            ContentUnavailableView {
                Label("No matching models", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear search and filters") { form.modelQuery.clear() }
            }
        }
    }

    private func pick(_ entry: Entry) {
        form.model = entry.row?.id ?? ""
        onDone()
    }

    #if os(macOS)
        private func handleKey(_ event: NSEvent, entries: [Entry]) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty, !entries.isEmpty else { return false }
            let current = entries.firstIndex { $0.id == highlighted }
            switch event.keyCode {
            case 125:
                highlighted = entries[min((current ?? -1) + 1, entries.count - 1)].id
            case 126:
                highlighted = entries[max((current ?? 0) - 1, 0)].id
            case 36, 76:
                guard let current else { return false }
                pick(entries[current])
            default:
                return false
            }
            return true
        }
    #endif
}

private struct ModelEntry: Identifiable {
    /// Unique in the list; a recent model is there twice.
    let id: String
    let row: Rafiki_V1_ModelRow?
}

private struct ModelRowContent: View {
    let row: Rafiki_V1_ModelRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(ModelFacts.title(row)).lineLimit(1)
                if ModelFacts.vision(row) == true {
                    symbol("photo", "Reads images")
                }
                if ModelFacts.reasoning(row) == true {
                    symbol("brain", "Reasoning")
                }
                if ModelFacts.tools(row) == false {
                    symbol("wrench.and.screwdriver", "Cannot call tools", tint: .orange)
                }
                Spacer(minLength: 0)
            }
            if !row.name.isEmpty {
                Text(row.id)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            let summary = ModelFacts.summary(row)
            if !summary.isEmpty {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func symbol(_ name: String, _ label: String, tint: Color = .secondary) -> some View {
        Image(systemName: name)
            .font(.caption)
            .foregroundStyle(tint)
            .accessibilityLabel(label)
            .help(label)
    }
}
