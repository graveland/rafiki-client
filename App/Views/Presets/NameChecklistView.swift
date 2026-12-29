import RafikiKit
import SwiftUI

/// The checklist of the names of one preset list: the names the server knows and every stored
/// name it does not, with a search field that offers to add what is typed. A tap changes the
/// draft at once; the preset is stored only by Save.
struct NameChecklistView: View {
    let title: String
    @Binding var list: PresetList
    let onClose: () -> Void
    @State private var checklist: NameChecklist
    @State private var search = ""

    init(title: String, list: Binding<PresetList>, known: [String], onClose: @escaping () -> Void) {
        self.title = title
        self._list = list
        self.onClose = onClose
        self._checklist = State(
            initialValue: NameChecklist(known: known, names: list.wrappedValue.names))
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
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onClose() }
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(offered)")
                    .padding(.horizontal)
                    .padding(.vertical, 7)
                    Divider()
                }
                if matches.isEmpty && offered == nil {
                    Text("No names match \u{201C}\(search)\u{201D}.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    ForEach(matches) { row in
                        NameCheckRow(
                            name: row.name, isChosen: list.names.contains(row.name), note: row.note
                        ) {
                            list.toggle(row.name)
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private func add(_ name: String) {
        list.include(name)
        search = ""
    }
}

/// A name in the checklist: a plain button with a checkmark and the selected trait.
private struct NameCheckRow: View {
    let name: String
    let isChosen: Bool
    let note: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isChosen ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isChosen ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                Text(name).font(.callout.monospaced()).lineLimit(1)
                Spacer(minLength: 8)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var label: String {
        var parts = [name, isChosen ? "chosen" : "not chosen"]
        if let note { parts.append(note) }
        return parts.joined(separator: ", ")
    }
}
