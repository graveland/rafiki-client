import RafikiKit
import RafikiSDK
import SwiftUI

/// The memories that wait for approval. On the Mac the proposal opens beside the list.
struct MemoryReviewView: View {
    let model: AppModel
    let review: MemoryReview
    #if os(macOS)
        let onOpenAgent: (String) -> Void
        @State private var selected: Rafiki_V1_PendingMemory?
    #else
        let onOpen: (Rafiki_V1_PendingMemory) -> Void
    #endif

    var body: some View {
        content.task { await review.load() }
    }

    #if os(macOS)
        private var content: some View {
            HSplitView {
                list.frame(minWidth: 240, idealWidth: 300, maxWidth: 460, maxHeight: .infinity)
                Group {
                    if let selected {
                        MemoryProposalView(
                            model: model, review: review, item: selected, onOpenAgent: onOpenAgent,
                            onShow: { self.selected = $0 }
                        )
                        .id(selected)
                    } else {
                        ContentUnavailableView("Select a proposal", systemImage: "brain")
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await review.load() } }
                        .disabled(review.isLoading)
                }
            }
        }

        private var list: some View {
            List(selection: $selected) {
                rows { row($0).tag($0) }
            }
            .listStyle(.inset)
            .overlay { emptyState }
        }
    #else
        private var content: some View {
            List {
                rows { item in
                    Button {
                        onOpen(item)
                    } label: {
                        row(item).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .overlay { emptyState }
            .refreshable { await review.load() }
            .onChange(of: review.items, initial: true) { openWanted() }
            .onChange(of: model.wantedProposal) { openWanted() }
            .onDisappear { model.wantedProposal = nil }
            .navigationTitle("Memory approvals")
            .navigationBarTitleDisplayMode(.inline)
        }

        /// Opens the proposal of a tapped notification once it is read. The list stays when it was
        /// decided meanwhile.
        private func openWanted() {
            guard let wanted = model.wantedProposal,
                let item = review.items.first(where: { $0.id == wanted })
            else { return }
            model.wantedProposal = nil
            onOpen(item)
        }
    #endif

    @ViewBuilder private func rows<Row: View>(
        @ViewBuilder row: @escaping (Rafiki_V1_PendingMemory) -> Row
    ) -> some View {
        if let error = review.error {
            Text(error).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
        }
        ForEach(review.items, id: \.id, content: row)
        if review.hasMore {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .id(review.items.count)
                .onAppear { Task { await review.loadMore() } }
        }
    }

    private func row(_ item: Rafiki_V1_PendingMemory) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(VisibleText(item.path).plain).lineLimit(2).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(MemoryDiff.Change(item).title)
                if item.hasPendingAt {
                    Text("\u{00B7}")
                    Text(item.pendingAt.date.formatted(.relative(presentation: .named)))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var emptyState: some View {
        if review.items.isEmpty, review.error == nil {
            if review.isLoaded {
                ContentUnavailableView(
                    "Nothing to approve", systemImage: "checkmark.circle",
                    description: Text(
                        "Changes that agents propose to your standing instructions wait here."))
            } else {
                ProgressView()
            }
        }
    }
}

/// One proposal: what it changes, and the decision on exactly that text.
struct MemoryProposalView: View {
    let model: AppModel
    let review: MemoryReview
    let item: Rafiki_V1_PendingMemory
    let onOpenAgent: (String) -> Void
    /// Shows another proposal in place of this one, or none once it is decided.
    let onShow: (Rafiki_V1_PendingMemory?) -> Void
    @State private var refusal: String?
    @State private var asksToReject = false
    private let diff: MemoryDiff

    init(
        model: AppModel, review: MemoryReview, item: Rafiki_V1_PendingMemory,
        onOpenAgent: @escaping (String) -> Void, onShow: @escaping (Rafiki_V1_PendingMemory?) -> Void
    ) {
        self.model = model
        self.review = review
        self.item = item
        self.onOpenAgent = onOpenAgent
        self.onShow = onShow
        diff = MemoryDiff(item)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    lines
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
        }
        .alert("Reject this proposal?", isPresented: $asksToReject) {
            Button("Reject", role: .destructive) { decide(approve: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The proposed text is deleted. The memory stays as it is.")
        }
        #if os(iOS)
            .navigationTitle(diff.change.title)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkedText(text: VisibleText(item.path)).font(.headline).textSelection(.enabled)
            HStack(spacing: 10) {
                Text(proposer).foregroundStyle(.secondary)
                if let agent {
                    Button("Open agent") { onOpenAgent(agent.id) }
                }
            }
            .font(.callout)
            Text(diff.change.explanation).font(.callout)
            hiddenWarning(diff.hiddenInProposal, in: "The proposed text")
            hiddenWarning(diff.hiddenInLive, in: "The text as it is now")
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(diff.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.kind.sign)
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .accessibilityLabel(line.kind.spoken)
                    MarkedText(text: line.text)
                        .strikethrough(diff.change == .deletion)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(line.kind.color)
            }
        }
        .font(.callout.monospaced())
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
    }

    @ViewBuilder private var footer: some View {
        let newer = review.newer(than: item)
        VStack(alignment: .leading, spacing: 8) {
            if let refusal {
                Text(refusal).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            if let newer {
                HStack {
                    Text("The agent has changed this proposal.").font(.callout)
                    Button("Show the new text") { onShow(newer) }
                }
            }
            HStack {
                Button("Reject", role: .destructive) { asksToReject = true }
                Spacer()
                if review.isDeciding { ProgressView().controlSize(.small) }
                Button("Approve") { decide(approve: true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .disabled(review.isDeciding || newer != nil)
        }
        .padding()
    }

    private var agent: Agent? {
        item.pendingByChild.isEmpty ? nil : model.session?.agents.tree.agent(item.pendingByChild)
    }

    private var proposer: String {
        var text = "Proposed"
        if !item.pendingByChild.isEmpty {
            text += " by \(agent.map { $0.name.isEmpty ? $0.id : $0.name } ?? item.pendingByChild)"
        }
        if item.hasPendingAt {
            text += " \(item.pendingAt.date.formatted(.relative(presentation: .named)))"
        }
        return text
    }

    @ViewBuilder private func hiddenWarning(_ count: Int, in text: String) -> some View {
        if count > 0 {
            Label(
                "\(text) has \(count) hidden \(count == 1 ? "character" : "characters"), marked below.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.callout)
            .foregroundStyle(.orange)
        }
    }

    private func decide(approve: Bool) {
        Task {
            refusal = nil
            switch await review.decide(item, approve: approve) {
            case .decided: onShow(nil)
            case .refused(let reason): refusal = reason
            }
        }
    }
}

/// Text with its hidden characters spelled out and standing out.
struct MarkedText: View {
    let text: VisibleText

    var body: some View {
        Text(
            text.pieces.reduce(into: AttributedString()) { result, piece in
                var part = AttributedString(piece.text)
                if piece.isHidden {
                    part.foregroundColor = .black
                    part.backgroundColor = .orange
                }
                result += part
            })
    }
}

extension MemoryDiff.Change {
    var title: String {
        switch self {
        case .new: "New memory"
        case .edit: "Change"
        case .deletion: "Deletion"
        case .none: "No change"
        }
    }

    fileprivate var explanation: String {
        switch self {
        case .new: "Once approved, new sessions get this text."
        case .edit: "Once approved, new sessions get the changed text."
        case .deletion: "Once approved, new sessions no longer get this text."
        case .none: "The proposed text is the same as the text now. It still needs a decision."
        }
    }
}

extension MemoryDiff.Line.Kind {
    fileprivate var sign: String {
        switch self {
        case .same: ""
        case .removed: "\u{2212}"
        case .added: "+"
        }
    }

    fileprivate var spoken: String {
        switch self {
        case .same: "Unchanged"
        case .removed: "Removed"
        case .added: "Added"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .same: .clear
        case .removed: .red.opacity(0.15)
        case .added: .green.opacity(0.15)
        }
    }
}
