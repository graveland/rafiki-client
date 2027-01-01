import RafikiKit
import SwiftUI

/// The checklist of the names of one preset list: the names the server knows and every stored
/// name it does not, with a search field that offers to add what is typed. A tap changes the
/// draft at once; the preset is stored only by Save.
struct NameChecklistView: View {
    let title: String
    @Binding var list: PresetList
    let known: [String]
    let details: [String: String]
    let onClose: () -> Void
    @State private var checklist: NameChecklist
    @State private var search = ""

    init(
        title: String, list: Binding<PresetList>, known: [String], details: [String: String] = [:],
        isComplete: Bool,
        onClose: @escaping () -> Void
    ) {
        self.title = title
        self._list = list
        self.known = known
        self.details = details
        self.onClose = onClose
        self._checklist = State(
            initialValue: NameChecklist(
                known: known, names: list.wrappedValue.names, isComplete: isComplete))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                Divider()
                ScrollView {
                    rows
                        .padding(.vertical, 6)
                }
            }
            .onChange(of: known) { _, known in checklist.learn(known) }
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onClose() }
                        // Return belongs to a typed name first, so that several can be added.
                        .keyboardShortcut(trimmed.isEmpty ? .defaultAction : nil)
                }
            }
        }
        #if os(macOS)
            .frame(width: 480, height: 560)
        #endif
    }

    private var trimmed: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search or type a name", text: $search)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                .onSubmit {
                    if let name = checklist.offeredName(search) { add(name) }
                }
            if !search.isEmpty {
                Button {
                    search = ""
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
        .padding(.vertical, 8)
    }

    @ViewBuilder private var rows: some View {
        let matches = checklist.matches(search)
        let offered = checklist.offeredName(search)
        if checklist.rows.isEmpty && trimmed.isEmpty {
            Text("Type a name to add it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let offered {
                    Button {
                        add(offered)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                            Text("Add \u{201C}\(offered)\u{201D}").lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .checklistRow()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(offered)")
                    Divider()
                }
                ForEach(matches) { row in
                    NameCheckRow(
                        name: row.name, detail: details[row.name],
                        isChosen: list.names.contains(row.name), note: row.note
                    ) {
                        list.toggle(row.name)
                    }
                    Divider()
                }
            }
        }
    }

    private func add(_ name: String) {
        list.include(name)
        checklist.include(name)
        search = ""
    }
}

/// A name in the checklist: a plain button with a checkmark and the selected trait.
private struct NameCheckRow: View {
    let name: String
    let detail: String?
    let isChosen: Bool
    let note: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isChosen ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.callout.monospaced()).lineLimit(1)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .checklistRow()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var label: String {
        var parts = [name, isChosen ? "chosen" : "not chosen"]
        if let detail { parts.append(detail) }
        if let note { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}

extension View {
    /// The space around a row, all of it part of the button, and enough of it for a finger.
    fileprivate func checklistRow() -> some View {
        padding(.horizontal)
            #if os(iOS)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            #else
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            .contentShape(Rectangle())
    }
}
