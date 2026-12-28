import RafikiKit
import RafikiSDK
import SwiftUI

#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
#endif

/// The sheet that answers a question or a round of questions. Each page is one
/// question: the answer form, the thread and, when the asker is open, a reply
/// box. Nothing is retried, and no refusal discards what the operator typed.
struct QuestionSheet: View {
    private let store: QuestionStore
    private let startID: String
    private let asker: String?
    private let isOnline: Bool
    private let onOpenAgent: (String) -> Void
    private let onClose: () -> Void
    private let onTypedTextChange: (Bool) -> Void
    private let confirmsOpenAgent: Bool

    @State private var drafts: [String: QuestionDraft] = [:]
    @State private var replies: [String: String] = [:]
    @State private var known: [String: Rafiki_V1_Question] = [:]
    @State private var anchorGroup: String?
    @State private var currentID: String
    @State private var closed: QuestionClosed?
    @State private var banner: String?
    @State private var errorText: String?
    @State private var uncertain = false
    @State private var inFlight = false
    /// When the sheet last changed page or its question by itself.
    @State private var movedAt = Date.distantPast
    @State private var pendingDiscard: QuestionSheetDiscard?
    @State private var formScrolledOut = false
    @State private var width: CGFloat = 0
    @State private var threadPosition = ScrollPosition(edge: .bottom)
    #if os(macOS)
        @State private var formPager = ScrollPager()
    #endif
    /// The row the arrow keys just picked, to bring into view.
    @State private var arrowSelection: QuestionAnswerForm.Selection?

    @FocusState private var focused: QuestionFocus?
    @FocusState private var rootFocused: Bool
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private let answerFormAnchor = "rafiki-question-answer-form"
    private let wideBreakpoint: CGFloat = 800

    init(
        store: QuestionStore,
        startID: String,
        asker: String? = nil,
        isOnline: Bool,
        onOpenAgent: @escaping (String) -> Void,
        onClose: @escaping () -> Void,
        onTypedTextChange: @escaping (Bool) -> Void = { _ in },
        confirmsOpenAgent: Bool = true
    ) {
        self.store = store
        let start = QuestionDisplay.key(startID) ?? ""
        self.startID = start
        self.asker = asker
        self.isOnline = isOnline
        self.onOpenAgent = onOpenAgent
        self.onClose = onClose
        self.onTypedTextChange = onTypedTextChange
        self.confirmsOpenAgent = confirmsOpenAgent
        _currentID = State(initialValue: start)
    }

    // MARK: - Pages

    /// The round the start question belongs to, then every other question
    /// awaiting the operator, with the current page kept while the store holds it.
    /// A sheet opened from a chat stays with the questions of that agent.
    private var pages: [Rafiki_V1_Question] {
        QuestionPages.pages(
            forStart: startID,
            in: QuestionPages.asked(by: asker, in: store.questions),
            rememberedGroup: anchorGroup,
            current: currentID
        )
    }

    private var hasTypedText: Bool {
        QuestionTypedText.hasAny(drafts: drafts, replies: replies)
    }

    private var pageKeys: [String] {
        pages.compactMap { QuestionDisplay.key(of: $0) }
    }

    private var currentIndex: Int? {
        pages.firstIndex { QuestionDisplay.key(of: $0) == currentID }
    }

    private var currentQuestion: Rafiki_V1_Question? {
        guard closed == nil, let position = currentIndex else { return nil }
        return pages[position]
    }

    private func currentRound(_ question: Rafiki_V1_Question) -> [Rafiki_V1_Question] {
        QuestionVisibility.round(of: question, in: store.questions)
    }

    // MARK: - Body

    var body: some View {
        platformBody
            #if os(iOS)
                .interactiveDismissDisabled(hasTypedText)
            #endif
            .alert(
                QuestionTypedText.discardTitle,
                isPresented: Binding(
                    get: { pendingDiscard != nil },
                    set: { presented in
                        if !presented { pendingDiscard = nil }
                    }
                ),
                presenting: pendingDiscard
            ) { action in
                Button("Discard", role: .destructive) { confirmDiscard(action) }
                Button("Cancel", role: .cancel) { pendingDiscard = nil }
            } message: { _ in
                Text(QuestionTypedText.discardMessage)
            }
            .onChange(of: hasTypedText, initial: true) { _, has in
                onTypedTextChange(has)
            }
            .onDisappear {
                onTypedTextChange(false)
            }
            .onChange(of: pageKeys, initial: true) { old, new in
                syncPages(from: old, to: new)
            }
            .onChange(of: pages.map(\.rev)) { _, _ in
                syncPages(from: pageKeys, to: pageKeys)
            }
            .onChange(of: inFlight) { _, inFlight in
                if !inFlight { syncPages(from: pageKeys, to: pageKeys) }
            }
            .onChange(of: store.state) { _, state in
                guard state == .live else { return }
                syncPages(from: pageKeys, to: pageKeys)
            }
    }

    /// Keeps the draft of every page and remembers the questions it saw, then
    /// reacts to the shown question leaving the store: the next question takes
    /// its place, and with none left the sheet closes. While an action is on its
    /// way its own outcome decides.
    private func syncPages(from old: [String], to new: [String]) {
        if anchorGroup == nil,
            let group = QuestionPages.anchorGroup(
                forStart: startID, in: store.questions, remembered: nil)
        {
            anchorGroup = group
        }
        for question in pages {
            guard let key = QuestionDisplay.key(of: question) else { continue }
            if var draft = drafts[key] {
                // An action on its way reports by itself that the question changed under it.
                if inFlight { continue }
                if let news = draft.follow(question, shown: known[key]) {
                    drafts[key] = draft
                    if key == currentID { show(news) }
                }
            } else {
                drafts[key] = QuestionDraft(question: question)
            }
            known[key] = question
        }
        if let item = closed, new.contains(item.id) {
            closed = nil
        }
        guard closed == nil, !inFlight else { return }
        if new.contains(currentID) { return }
        let wasShown = old.contains(currentID) || known[currentID] != nil
        if QuestionPages.closedElsewhere(
            current: currentID,
            in: store.questions,
            wasShown: wasShown,
            isLive: store.state == .live
        ) {
            leaveClosedPage(before: old.compactMap { known[$0] })
            return
        }
        guard !new.isEmpty else { return }
        let index = QuestionSheetLogic.startIndex(in: pages, start: currentID)
        if pages.indices.contains(index), let key = QuestionDisplay.key(of: pages[index]) {
            currentID = key
        }
    }

    /// Says that the question on the screen changed. An answer pressed at that moment was meant
    /// for what stood there before.
    private func show(_ news: QuestionNews) {
        guard news != .own else { return }
        movedAt = .now
        if news == .question { showBriefly("The question changed while it was open.") }
    }

    private func leaveClosedPage(before: [Rafiki_V1_Question]) {
        let left = currentID
        let typed = QuestionTypedText.parts(drafts: drafts, replies: replies, question: left)
        switch QuestionPages.departure(
            of: left, before: before, after: pages, hasTypedText: !typed.isEmpty)
        {
        case .stay:
            closed = QuestionClosed(
                id: left, finalQuestion: nil, message: nil, symbol: "xmark.circle")
        case .show(let next):
            clearNotices()
            movedAt = .now
            currentID = next
            let title = known[left].map(QuestionDisplay.title) ?? "The question"
            showBriefly("Closed elsewhere: \(title)")
        case .close:
            if hasTypedText {
                closed = QuestionClosed(
                    id: left, finalQuestion: nil, message: nil, symbol: "xmark.circle")
            } else {
                close()
            }
        }
    }

    private func showBriefly(_ text: String) {
        banner = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if banner == text { banner = nil }
        }
    }

    /// Whether an answer pressed now may be meant for what was just replaced.
    private var justMoved: Bool {
        Date.now.timeIntervalSince(movedAt) < 0.7
    }

    @ViewBuilder private var platformBody: some View {
        #if os(iOS)
            NavigationStack {
                surface
                    .navigationTitle("Question")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { requestClose() }
                                .keyboardShortcut(.cancelAction)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Answer") { answerCurrent() }
                                .fontWeight(.semibold)
                                .disabled(!canAnswerCurrent)
                        }
                    }
            }
        #else
            surface
                .frame(minWidth: wideBreakpoint, minHeight: 400)
        #endif
    }

    private var surface: some View {
        container
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.width
            } action: { measured in
                width = measured
            }
            #if os(macOS)
                .focusable()
                .focusEffectDisabled()
                .focused($rootFocused)
                .onWindowKeyDown { handleKey($0) }
                .task { rootFocused = true }
                .onChange(of: focused) { _, target in
                    if target == nil { rootFocused = true }
                }
                .onChange(of: currentID) { _, _ in
                    if focused == nil { rootFocused = true }
                }
            #endif
    }

    private func close() {
        pendingDiscard = nil
        onClose()
    }

    private func requestClose() {
        if hasTypedText {
            pendingDiscard = .close
        } else {
            close()
        }
    }

    private func confirmDiscard(_ action: QuestionSheetDiscard) {
        pendingDiscard = nil
        switch action {
        case .close:
            close()
        case .openAgent(let id):
            performOpenAgent(id)
        }
    }

    private func requestOpenAgent(_ id: String) {
        guard confirmsOpenAgent, hasTypedText else {
            performOpenAgent(id)
            return
        }
        pendingDiscard = .openAgent(id)
    }

    private func performOpenAgent(_ id: String) {
        focused = nil
        onOpenAgent(id)
    }

    private var isWide: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular || width >= wideBreakpoint
        #else
            width >= wideBreakpoint
        #endif
    }

    @ViewBuilder private var container: some View {
        if closed == nil && pages.isEmpty {
            ContentUnavailableView("No questions", systemImage: "questionmark.circle")
        } else {
            VStack(spacing: 0) {
                header
                if let banner {
                    notice(banner, symbol: "exclamationmark.triangle", tint: .orange) {
                        self.banner = nil
                    }
                }
                if let errorText {
                    notice(errorText, symbol: "xmark.octagon", tint: .red) {
                        self.errorText = nil
                    }
                }
                if uncertain {
                    uncertainNotice
                }
                Divider()
                if let closed {
                    closedContent(closed)
                } else if let question = currentQuestion {
                    content(question)
                } else {
                    Color.clear
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if closed == nil, pages.count > 1, let position = currentIndex {
                Button {
                    page(from: position, by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(pageTarget(from: position, by: -1) == nil)
                .accessibilityLabel("Previous question")
                Text("\(position + 1) of \(pages.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    page(from: position, by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(pageTarget(from: position, by: 1) == nil)
                .accessibilityLabel("Next question")
            }
            Spacer(minLength: 0)
            questionMenu
            #if os(macOS)
                Button("Close") { requestClose() }
                    .buttonStyle(.borderless)
                if closed == nil {
                    Button("Answer") { answerCurrent() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canAnswerCurrent)
                }
            #endif
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func pageTarget(from position: Int, by direction: Int) -> Int? {
        QuestionSheetLogic.pageMove(
            direction, index: position, count: pages.count, inFlight: inFlight)
    }

    private func page(from position: Int, by direction: Int) {
        guard let target = pageTarget(from: position, by: direction) else { return }
        go(to: target)
    }

    private func go(to index: Int) {
        guard pages.indices.contains(index), let key = QuestionDisplay.key(of: pages[index])
        else { return }
        closed = nil
        clearNotices()
        currentID = key
    }

    /// Dismissing lives away from the primary action and is sent at once.
    private var questionMenu: some View {
        Menu {
            Button("Dismiss question", role: .destructive) {
                dismissQuestion()
            }
            .disabled(currentQuestion == nil || inFlight || !isOnline)
        } label: {
            Image(systemName: "ellipsis.circle")
                .imageScale(.large)
        }
        #if os(macOS)
            .menuStyle(.borderlessButton)
        #endif
        .fixedSize()
        .accessibilityLabel("Question actions")
    }

    // MARK: - Content

    @ViewBuilder private func content(_ question: Rafiki_V1_Question) -> some View {
        if isWide {
            wideContent(question)
        } else {
            narrowContent(question)
        }
    }

    private func wideContent(_ question: Rafiki_V1_Question) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    answerForm(question)
                        .padding(16)
                        .id(QuestionDisplay.key(of: question))
                        #if os(macOS)
                            .background(ScrollPagerView(pager: formPager))
                        #endif
                }
                .onChange(of: arrowSelection) { _, selection in
                    guard let selection else { return }
                    proxy.scrollTo(selection)
                    arrowSelection = nil
                }
                .onChange(of: currentID) { _, id in
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    conversation(question)
                        .padding(16)
                }
                .scrollPosition($threadPosition)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: conversationRows(question).count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        threadPosition.scrollTo(edge: .bottom)
                    }
                }
                .onChange(of: currentID) { _, _ in
                    threadPosition.scrollTo(edge: .bottom)
                }
                .onAppear {
                    threadPosition.scrollTo(edge: .bottom)
                }
                Divider()
                replySection(question)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func narrowContent(_ question: Rafiki_V1_Question) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        answerForm(question)
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                geometry.frame(in: .scrollView).maxY
                            } action: { bottomEdge in
                                formScrolledOut = QuestionSheetLogic.formIsScrolledOut(
                                    bottomEdge: bottomEdge)
                            }
                            .id(answerFormAnchor)
                        Divider()
                        conversation(question)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay(alignment: .topTrailing) {
                    if formScrolledOut {
                        Button {
                            withAnimation {
                                proxy.scrollTo(answerFormAnchor, anchor: .top)
                            }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.body.weight(.semibold))
                                .frame(width: 36, height: 36)
                                .background(.regularMaterial, in: Circle())
                                .overlay {
                                    Circle().strokeBorder(.quaternary)
                                }
                        }
                        .buttonStyle(.plain)
                        .padding(12)
                        .accessibilityLabel("Back to the answer form")
                    }
                }
            }
            Divider()
            replySection(question)
        }
    }

    // MARK: - Answer form

    private var showsCommandChord: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    private func canAnswer(_ question: Rafiki_V1_Question) -> Bool {
        guard isOnline, !inFlight else { return false }
        return payload(for: question) != nil
    }

    private var canAnswerCurrent: Bool {
        guard let question = currentQuestion else { return false }
        return canAnswer(question)
    }

    private func canAccept(_ question: Rafiki_V1_Question) -> Bool {
        QuestionRoundAcceptance.canOfferAccept(currentRound(question), drafts: drafts)
    }

    private func answerForm(_ question: Rafiki_V1_Question) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(question.title)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            askerLine(question)
            if !question.body.isEmpty {
                QuestionMarkdown(question.body)
            }
            if !question.options.isEmpty {
                optionList(question)
            }
            if let unavailable = draft(for: question).unavailableKey {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text("The answer you picked (\(unavailable)) is no longer offered. Choose again.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.callout)
                    .foregroundStyle(.orange)
                    commentField(question)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
            otherRow(question)
                .id(QuestionAnswerForm.Selection.other)
            if canAccept(question) {
                Button("Accept all recommended") { acceptRecommended(question) }
                    .buttonStyle(.bordered)
                    .disabled(inFlight || !isOnline)
            }
            #if os(macOS)
                Text(commandHint(for: question))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func askerLine(_ question: Rafiki_V1_Question) -> some View {
        if let asker = QuestionDisplay.askerID(question) {
            Button {
                requestOpenAgent(asker)
            } label: {
                Label(QuestionDisplay.askedByName(question), systemImage: "person.crop.circle")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Open agent \(QuestionDisplay.askedByName(question))")
        } else {
            Text(QuestionDisplay.askedByName(question))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    #if os(macOS)
        /// The chord legend under the form, naming only what this question can do.
        private func commandHint(for question: Rafiki_V1_Question) -> String {
            var parts: [String] = []
            if pages.count > 1 { parts.append("⌘←/→ page") }
            if !question.options.isEmpty {
                parts.append("↑/↓ choose")
                parts.append("⌘1-9 answer")
            }
            parts.append("⌘0 other")
            if payload(for: question) != nil { parts.append("⌘⏎ send") }
            return parts.joined(separator: " · ")
        }
    #endif

    private func optionList(_ question: Rafiki_V1_Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(question.options.enumerated()), id: \.element.key) { offset, option in
                optionRow(
                    question,
                    option: option,
                    number: QuestionAnswerForm.displayNumber(forOptionAt: offset)
                )
                .id(QuestionAnswerForm.Selection.option(option.key))
            }
        }
    }

    @ViewBuilder private func selectableCard<Content: View>(
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(iOS)
            content()
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onTapGesture(perform: action)
                .allowsHitTesting(!inFlight)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(isSelected ? "Selected" : "")
                .accessibilityAction { action() }
        #else
            Button(action: action) {
                content()
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(inFlight)
            .accessibilityValue(isSelected ? "Selected" : "")
        #endif
    }

    private func optionRow(
        _ question: Rafiki_V1_Question,
        option: Rafiki_V1_QuestionOption,
        number: Int
    ) -> some View {
        let isSelected = draft(for: question).selection == .option(option.key)
        let recommended = option.key == question.recommended
        return VStack(alignment: .leading, spacing: 0) {
            selectableCard(isSelected: isSelected) {
                select(.option(option.key), for: question)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(
                            QuestionAnswerForm.shortcutLabel(
                                number: number, showsCommand: showsCommandChord)
                        )
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        Text(option.label.isEmpty ? option.key : option.label)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if recommended {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    if recommended, !question.reason.isEmpty {
                        Label {
                            Text(question.reason)
                        } icon: {
                            Image(systemName: "lightbulb")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if !option.detail.isEmpty || isSelected {
                VStack(alignment: .leading, spacing: 8) {
                    if !option.detail.isEmpty {
                        QuestionMarkdown(option.detail)
                            .contentShape(Rectangle())
                            // Beside the text's own gestures, so links open and text can be selected.
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    select(.option(option.key), for: question)
                                })
                    }
                    if isSelected {
                        commentField(question)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.5))
            }
        }
    }

    private func commentField(_ question: Rafiki_V1_Question) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Comment (optional)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(
                "Add a comment (optional)",
                text: commentBinding(for: question),
                axis: .vertical
            )
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .focused($focused, equals: QuestionDisplay.key(of: question).map(QuestionFocus.comment))
            .disabled(inFlight)
        }
    }

    /// Other is always the last row and always numbered zero. Its text is the
    /// answer, so typing into it selects it.
    private func otherRow(_ question: Rafiki_V1_Question) -> some View {
        let isSelected = draft(for: question).selection == .other
        return VStack(alignment: .leading, spacing: 8) {
            selectableCard(isSelected: isSelected) {
                select(.other, for: question)
            } content: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(
                        QuestionAnswerForm.shortcutLabel(
                            number: QuestionAnswerForm.otherNumber,
                            showsCommand: showsCommandChord)
                    )
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Text("Other")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            TextField("Type your own answer", text: otherBinding(for: question), axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: QuestionDisplay.key(of: question).map(QuestionFocus.other))
                .disabled(inFlight)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                #if os(macOS)
                    .onKeyPress { press in
                        guard press.key == .return else { return .ignored }
                        guard
                            QuestionSheetLogic.returnSends(
                                shift: press.modifiers.contains(.shift))
                        else { return .ignored }
                        sendAnswer(question)
                        return .handled
                    }
                #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.5))
            }
        }
    }

    // MARK: - Conversation

    private func conversationRows(_ question: Rafiki_V1_Question) -> [QuestionConversationRow] {
        QuestionAnswerForm.conversationRows(
            events: question.events,
            options: question.options,
            answerKey: question.answerKey
        )
    }

    private func conversation(_ question: Rafiki_V1_Question) -> some View {
        let rows = conversationRows(question)
        return VStack(alignment: .leading, spacing: 10) {
            if rows.isEmpty {
                Text("No replies yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    conversationRow(row, question: question)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func conversationRow(
        _ row: QuestionConversationRow,
        question: Rafiki_V1_Question
    ) -> some View {
        switch row {
        case .opening:
            QuestionBubble(side: .leading, background: questionBubbleBackground) {
                QuestionMarkdown(question.title)
            }
        case .operatorReply(let text):
            QuestionBubble(side: .trailing, background: Color.accentColor) {
                QuestionMarkdown(text, foreground: .white)
            }
        case .askerReply(let text):
            QuestionBubble(side: .leading, background: questionBubbleBackground) {
                QuestionMarkdown(text)
            }
        case .updated(let rev):
            conversationCaption("Agent updated the question (rev \(rev))")
        case .askerWithdrew:
            conversationCaption("Agent withdrew the question")
        case .operatorDismissed:
            conversationCaption("You dismissed the question")
        case .answered(let text):
            conversationCaption(text.map { "Answered: \($0)" } ?? "Answered")
        }
    }

    private func conversationCaption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func replySection(_ question: Rafiki_V1_Question) -> some View {
        if QuestionVisibility.canReply(question) {
            composer(question)
        }
    }

    private func composer(_ question: Rafiki_V1_Question) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !question.awaitingOperator {
                Label("Waiting on agent", systemImage: "hourglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                #if os(macOS)
                    Text(replyText(for: question).isEmpty ? " " : replyText(for: question))
                        .lineLimit(1...6)
                        .opacity(0)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .topLeading) {
                            if replyText(for: question).isEmpty {
                                Text("Reply")
                                    .foregroundStyle(.tertiary)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay {
                            TextEditor(text: replyBinding(for: question))
                                .scrollContentBackground(.hidden)
                                .focused(
                                    $focused,
                                    equals: QuestionDisplay.key(of: question).map(QuestionFocus.reply)
                                )
                                .disabled(inFlight)
                                .onKeyPress { press in
                                    guard press.key == .return else { return .ignored }
                                    guard
                                        QuestionSheetLogic.returnSends(
                                            shift: press.modifiers.contains(.shift))
                                    else { return .ignored }
                                    sendReply(question)
                                    return .handled
                                }
                        }
                        .padding(8)
                        .background(questionBubbleBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                #else
                    TextField("Reply", text: replyBinding(for: question), axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused, equals: QuestionDisplay.key(of: question).map(QuestionFocus.reply))
                        .disabled(inFlight)
                #endif
                Button {
                    sendReply(question)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .disabled(!canSendReply(question))
                .accessibilityLabel("Send reply")
            }
        }
        .padding(12)
    }

    // MARK: - Notices

    private func notice(
        _ text: String,
        symbol: String,
        tint: Color,
        dismiss: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.small)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.1))
    }

    private var uncertainNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.orange)
                .imageScale(.small)
            Text("The answer may have been sent.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Reload") {
                reload()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(inFlight)
            Button {
                uncertain = false
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }

    private func reload() {
        clearNotices()
        store.start()
    }

    // MARK: - Closed page

    private func closedContent(_ item: QuestionClosed) -> some View {
        let shown = item.finalQuestion ?? known[item.id]
        let parts = QuestionTypedText.parts(
            drafts: drafts, replies: replies, question: item.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let shown {
                    Text(QuestionDisplay.title(shown))
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                closeMessage(item)
                if !parts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Your typed text")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, text in
                            Text(text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let next = nextPageID {
                    Button("Next question") {
                        open(next)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func closeMessage(_ item: QuestionClosed) -> some View {
        Label {
            Text(closeText(item))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: item.symbol)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func closeText(_ item: QuestionClosed) -> String {
        if let message = item.message { return message }
        guard let finalQuestion = item.finalQuestion else {
            return "This question was closed elsewhere."
        }
        return finalNotice(finalQuestion)
    }

    private func finalNotice(_ question: Rafiki_V1_Question) -> String {
        guard question.state == "answered" else { return "This question was withdrawn." }
        if let label = QuestionAnswerForm.answeredLabel(
            text: question.answerText,
            options: question.options,
            answerKey: question.answerKey
        ) {
            return "This question was answered: \(label)"
        }
        return "This question was answered."
    }

    private var nextPageID: String? {
        guard let closed else { return nil }
        return QuestionPages.nextAfterClosed(closed.id, in: pages)
    }

    private func open(_ id: String) {
        guard let key = QuestionDisplay.key(id) else { return }
        closed = nil
        clearNotices()
        currentID = key
    }

    // MARK: - Drafts and replies

    private func draft(for question: Rafiki_V1_Question) -> QuestionDraft {
        guard let key = QuestionDisplay.key(of: question) else {
            return QuestionDraft(question: question)
        }
        return drafts[key] ?? QuestionDraft(question: question)
    }

    private func updateDraft(
        _ question: Rafiki_V1_Question,
        _ change: (inout QuestionDraft) -> Void
    ) {
        guard let key = QuestionDisplay.key(of: question) else { return }
        var draft = draft(for: question)
        change(&draft)
        drafts[key] = draft
    }

    private func select(
        _ selection: QuestionAnswerForm.Selection,
        for question: Rafiki_V1_Question
    ) {
        guard !inFlight else { return }
        updateDraft(question) { $0.choose(selection) }
    }

    private func commentBinding(for question: Rafiki_V1_Question) -> Binding<String> {
        Binding(
            get: { draft(for: question).comment },
            set: { text in
                updateDraft(question) { $0.comment = text }
            }
        )
    }

    /// Typing into Other selects it, because the text is the answer.
    private func otherBinding(for question: Rafiki_V1_Question) -> Binding<String> {
        Binding(
            get: { draft(for: question).otherText },
            set: { text in
                updateDraft(question) { draft in
                    draft.otherText = text
                    if !text.isEmpty { draft.choose(.other) }
                }
            }
        )
    }

    private func replyText(for question: Rafiki_V1_Question) -> String {
        guard let key = QuestionDisplay.key(of: question) else { return "" }
        return replies[key] ?? ""
    }

    private func replyBinding(for question: Rafiki_V1_Question) -> Binding<String> {
        let key = QuestionDisplay.key(of: question)
        return Binding(
            get: { key.flatMap { replies[$0] } ?? "" },
            set: { text in
                if let key { replies[key] = text }
            }
        )
    }

    private func canSendReply(_ question: Rafiki_V1_Question) -> Bool {
        guard isOnline, !inFlight, QuestionVisibility.canReply(question) else { return false }
        return QuestionTypedText.hasText(replyText(for: question))
    }

    // MARK: - Command shortcuts

    #if os(macOS)
        /// Every shortcut is a chord with Command, so it means the same from a text field as from
        /// the options. Returns whether the key was used.
        private func handleKey(_ event: NSEvent) -> Bool {
            let modifiers = QuestionModifiers(event.modifierFlags)
            let code = Int(event.keyCode)
            if code == kVK_Escape, modifiers.isEmpty {
                requestClose()
                return true
            }
            if code == kVK_LeftArrow || code == kVK_RightArrow {
                let text = (event.window?.firstResponder as? NSText)?.string ?? ""
                guard QuestionSheetLogic.pages(with: modifiers, whileEditingText: !text.isEmpty) else {
                    return false
                }
                if closed == nil, let position = currentIndex,
                    let target = pageTarget(from: position, by: code == kVK_LeftArrow ? -1 : 1)
                {
                    go(to: target)
                }
                return true
            }
            if modifiers.isEmpty, !(event.window?.firstResponder is NSText), closed == nil,
                let question = currentQuestion
            {
                switch code {
                case kVK_UpArrow, kVK_DownArrow:
                    let next = QuestionSheetLogic.nextSelection(
                        after: draft(for: question).selection, by: code == kVK_UpArrow ? -1 : 1,
                        options: question.options.map(\.key))
                    select(next, for: question)
                    arrowSelection = next
                    return true
                case kVK_PageUp, kVK_PageDown:
                    formPager.page(down: code == kVK_PageDown)
                    return true
                default:
                    break
                }
            }
            guard modifiers == .command, closed == nil, let question = currentQuestion else {
                return false
            }
            if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
                if let payload = QuestionSheetLogic.submitPress(
                    draft: draft(for: question), reply: replyText(for: question),
                    inFlight: inFlight || !isOnline)
                {
                    sendAnswer(question, key: payload.key, text: payload.text)
                }
                return true
            }
            guard let character = event.charactersIgnoringModifiers?.first,
                let digit = QuestionAnswerForm.digit(character)
            else { return false }
            switch QuestionSheetLogic.digitPress(
                digit,
                optionsCount: question.options.count,
                inFlight: inFlight
            ) {
            case .answer(let number):
                guard isOnline, question.options.indices.contains(number - 1) else { return false }
                let option = question.options[number - 1]
                guard
                    let payload = draft(for: question).payload(
                        for: .option(option.key), reply: replyText(for: question))
                else { return false }
                sendAnswer(question, key: payload.key, text: payload.text)
                return true
            case .other:
                if isOnline,
                    let payload = draft(for: question).payload(
                        for: .other, reply: replyText(for: question))
                {
                    sendAnswer(question, key: payload.key, text: payload.text)
                    return true
                }
                updateDraft(question) { $0.choose(.other) }
                focused = QuestionDisplay.key(of: question).map(QuestionFocus.other)
                return true
            case .none:
                return false
            }
        }
    #endif

    // MARK: - Actions

    /// The answer as it stands, with everything typed on the page.
    private func payload(for question: Rafiki_V1_Question) -> QuestionAnswerBody? {
        draft(for: question).payload(reply: replyText(for: question))
    }

    private func answerCurrent() {
        guard let question = currentQuestion else { return }
        sendAnswer(question)
    }

    private func sendAnswer(_ question: Rafiki_V1_Question) {
        guard let payload = payload(for: question) else { return }
        sendAnswer(question, key: payload.key, text: payload.text)
    }

    private func sendAnswer(_ question: Rafiki_V1_Question, key: String?, text: String?) {
        guard isOnline, !inFlight, !justMoved, closed == nil else { return }
        guard let id = QuestionDisplay.key(of: question) else { return }
        let rev = draft(for: question).rev
        let before = pages
        inFlight = true
        clearNotices()
        let store = self.store
        Task { @MainActor in
            do {
                try await store.answer(id: id, rev: rev, key: key ?? "", text: text ?? "")
                clearSentAnswer(id: id)
                advance(after: id, before: before, ending: .answered)
            } catch let failure as QuestionActionError {
                handleSingleFailure(failure, sentRev: rev)
            } catch {
                errorText = error.localizedDescription
            }
            inFlight = false
        }
    }

    private func clearSentAnswer(id: String) {
        replies[id] = ""
        guard var draft = drafts[id] else { return }
        draft.clearSentAnswer()
        drafts[id] = draft
    }

    private func sendReply(_ question: Rafiki_V1_Question) {
        guard isOnline, !inFlight, closed == nil, QuestionVisibility.canReply(question)
        else { return }
        guard let id = QuestionDisplay.key(of: question) else { return }
        let text = replyText(for: question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let rev = draft(for: question).rev
        inFlight = true
        clearNotices()
        let store = self.store
        Task { @MainActor in
            do {
                try await store.reply(id: id, rev: rev, text: text)
                replies[id] = ""
            } catch let failure as QuestionActionError {
                handleSingleFailure(failure, sentRev: rev)
            } catch {
                errorText = error.localizedDescription
            }
            inFlight = false
        }
    }

    private func dismissQuestion() {
        guard isOnline, !inFlight, !justMoved, closed == nil, let question = currentQuestion
        else { return }
        guard let id = QuestionDisplay.key(of: question) else { return }
        let rev = draft(for: question).rev
        let before = pages
        inFlight = true
        clearNotices()
        let store = self.store
        Task { @MainActor in
            do {
                try await store.withdraw(id: id, rev: rev)
                advance(after: id, before: before, ending: .withdrawn)
            } catch let failure as QuestionActionError {
                handleSingleFailure(failure, sentRev: rev)
            } catch {
                errorText = error.localizedDescription
            }
            inFlight = false
        }
    }

    private func acceptRecommended(_ question: Rafiki_V1_Question) {
        guard isOnline, !inFlight, !justMoved, closed == nil else { return }
        let round = currentRound(question)
        guard QuestionRoundAcceptance.canOfferAccept(round, drafts: drafts) else { return }
        guard let accept = QuestionRoundAccept.draftAccept(round: round, drafts: drafts)
        else { return }
        let currentKey = QuestionDisplay.key(of: question) ?? currentID
        let before = pages
        inFlight = true
        clearNotices()
        let store = self.store
        Task { @MainActor in
            do {
                try await store.acceptGroup(accept.groupID, items: accept.items)
                advance(after: currentKey, before: before, ending: .answered)
            } catch let failure as QuestionActionError {
                handleGroupFailure(failure, sentRevs: accept.revisions)
            } catch {
                errorText = error.localizedDescription
            }
            inFlight = false
        }
    }

    // MARK: - Failures

    private func clearNotices() {
        banner = nil
        errorText = nil
        uncertain = false
    }

    private func refusedMessage(_ error: RafikiError) -> String {
        let message = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "The request was refused." : message
    }

    private func applyStale(_ updated: Rafiki_V1_Question, oldRev: Int64) {
        guard let id = QuestionDisplay.key(of: updated) else { return }
        var draft = drafts[id] ?? QuestionDraft(question: updated)
        draft.apply(stale: updated)
        drafts[id] = draft
        banner = QuestionDraft.banner(old: oldRev, new: updated.rev)
    }

    private func handleSingleFailure(_ failure: QuestionActionError, sentRev: Int64) {
        switch failure {
        case .changed(let updated):
            applyStale(updated, oldRev: sentRev)
        case .final(let question):
            handleFinal(question)
        case .uncertain:
            uncertain = true
        case .refused(let error):
            errorText = refusedMessage(error)
        }
    }

    private func handleGroupFailure(
        _ failure: QuestionActionError,
        sentRevs: [String: Int64]
    ) {
        switch failure {
        case .changed(let updated):
            let old = QuestionDisplay.key(of: updated).flatMap { sentRevs[$0] } ?? updated.rev
            applyStale(updated, oldRev: old)
        case .final(let question):
            handleFinal(question)
        case .uncertain:
            uncertain = true
        case .refused(let error):
            errorText = refusedMessage(error)
        }
    }

    private func handleFinal(_ question: Rafiki_V1_Question) {
        guard let id = QuestionDisplay.key(of: question) else { return }
        if id == currentID || closed?.id == id {
            currentID = id
            closed = QuestionClosed(
                id: id,
                finalQuestion: question,
                message: nil,
                symbol: question.state == "answered" ? "checkmark.circle" : "xmark.circle"
            )
            clearNotices()
        } else {
            banner = finalNotice(question)
        }
    }

    private func advance(after id: String, before: [Rafiki_V1_Question], ending: QuestionEnding) {
        closed = nil
        clearNotices()
        if let next = QuestionPages.landing(after: id, before: before, after: pages) {
            currentID = next
            return
        }
        if hasTypedText {
            currentID = id
            closed = QuestionClosed(
                id: id, finalQuestion: nil, message: ending.message, symbol: ending.symbol)
            return
        }
        close()
    }
}

#if os(macOS)
    extension QuestionModifiers {
        /// The chord alone: an arrow key also reports the numeric pad.
        fileprivate init(_ flags: NSEvent.ModifierFlags) {
            self = []
            if flags.contains(.command) { insert(.command) }
            if flags.contains(.option) { insert(.option) }
            if flags.contains(.shift) { insert(.shift) }
            if flags.contains(.control) { insert(.control) }
        }
    }
#endif

private enum QuestionFocus: Hashable {
    case comment(String)
    case other(String)
    case reply(String)
}

private enum QuestionSheetDiscard: Equatable {
    case close
    case openAgent(String)
}

private struct QuestionClosed: Equatable {
    let id: String
    let finalQuestion: Rafiki_V1_Question?
    let message: String?
    let symbol: String
}

private struct QuestionEnding {
    let message: String
    let symbol: String

    static let answered = QuestionEnding(
        message: "This question was answered.", symbol: "checkmark.circle")
    static let withdrawn = QuestionEnding(
        message: "This question was withdrawn.", symbol: "xmark.circle")
}

private enum QuestionBubbleSide {
    case leading
    case trailing
}

private struct QuestionBubble<Content: View>: View {
    let side: QuestionBubbleSide
    let background: Color
    private let content: Content

    init(
        side: QuestionBubbleSide,
        background: Color,
        @ViewBuilder content: () -> Content
    ) {
        self.side = side
        self.background = background
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center) {
            if side == .trailing {
                Spacer(minLength: 60)
            }
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            if side == .leading {
                Spacer(minLength: 60)
            }
        }
    }
}

private var questionBubbleBackground: Color {
    Color.secondary.opacity(0.12)
}
