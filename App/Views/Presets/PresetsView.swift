import RafikiKit
import RafikiSDK
import SwiftUI

/// The presets of the active server: the operator's own, and the worker seats on request.
struct PresetsView: View {
    let model: AppModel

    var body: some View {
        if let session = model.session {
            PresetListView(model: model, client: session.client).id(session.server.id)
        } else {
            ContentUnavailableView("No server is open", systemImage: "server.rack")
        }
    }
}

private struct PresetListView: View {
    let model: AppModel
    let client: RafikiClient
    @State private var library: PresetLibrary
    @State private var editing: PresetForm?
    @State private var deleting: String?
    @State private var filter = ""
    @AppStorage("showsPresetSeats") private var showsSeats = false

    init(model: AppModel, client: RafikiClient) {
        self.model = model
        self.client = client
        _library = State(initialValue: PresetLibrary(client: client))
    }

    var body: some View {
        let (own, groups) = PresetNames.split(library.rows.filter(matches))
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Filter", text: $filter, prompt: Text("Filter by name or model"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Button("New preset", systemImage: "plus") { edit(.init(), isNew: true) }
            }
            .padding([.horizontal, .top])
            Toggle("Show worker seats", isOn: $showsSeats)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let error = library.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom])
            }
            Divider()
            List {
                ForEach(own, id: \.name, content: row)
                if showsSeats {
                    ForEach(groups, id: \.name) { group in
                        Section(group.name) { ForEach(group.rows, id: \.name, content: row) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if !library.isLoaded {
                    ProgressView()
                } else if library.error == nil, own.isEmpty, !showsSeats || groups.isEmpty {
                    ContentUnavailableView {
                        Label(
                            filter.isEmpty ? "No presets of your own" : "No matches",
                            systemImage: "square.stack.3d.up")
                    } description: {
                        if filter.isEmpty {
                            Text("Make one here, or save your choices from the new agent form.")
                        }
                    }
                }
            }
        }
        .task { await library.load() }
        .onChange(of: ObjectIdentifier(client)) {
            library.client = client
            editing?.client = client
        }
        .sheet(item: $editing) { form in
            PresetEditView(
                form: form,
                onSaved: { _ in
                    editing = nil
                    Task { await library.load() }
                },
                onClose: { editing = nil })
        }
        .alert(
            "Delete \(deleting ?? "preset")?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { name in
            Button("Delete", role: .destructive) { Task { await library.delete(name) } }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text(
                PresetNames.isSeat(name)
                    ? "Agents that dispatch workers to this seat will be refused."
                    : "Agents made from it are not affected.")
        }
    }

    private func matches(_ row: Rafiki_V1_PresetRow) -> Bool {
        let text = filter.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || row.name.localizedStandardContains(text)
            || row.model.localizedStandardContains(text)
    }

    private func edit(_ row: Rafiki_V1_PresetRow, isNew: Bool) {
        editing = model.presetForm(row, isNew: isNew, known: library.rows, client: client)
    }

    private func duplicate(_ row: Rafiki_V1_PresetRow) {
        var copy = row
        copy.name = ""
        edit(copy, isNew: true)
    }

    private func row(_ row: Rafiki_V1_PresetRow) -> some View {
        HStack(spacing: 12) {
            Button {
                edit(row, isNew: false)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).fontWeight(.medium)
                    Text([row.kind, row.model].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !row.description_p.isEmpty {
                        Text(row.description_p)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                actions(row)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(row.name)")
        }
        #if os(macOS)
            .padding(.horizontal, 8)
        #endif
        .padding(.vertical, 2)
        .contextMenu { actions(row) }
    }

    @ViewBuilder private func actions(_ row: Rafiki_V1_PresetRow) -> some View {
        Button("Edit", systemImage: "pencil") { edit(row, isNew: false) }
        Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(row) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = row.name }
    }
}
