//
//  NewTabPicker.swift
//  iGhostVT
//

#if targetEnvironment(macCatalyst)
    import SwiftUI
    import UIKit

    /// Searchable new-tab popover for Catalyst (live-updating so remote sessions fill in without closing).
    struct NewTabPicker: View {
        @ObservedObject var tabManager: TabManager
        let dismiss: () -> Void
        let onOpen: () -> Void

        @ObservedObject private var recents = RecentDirectoryStore.shared
        @ObservedObject private var remoteHosts = RemoteHostDirectory.shared
        @ObservedObject private var remoteSessions = RemoteSessionCatalog.shared

        @State private var query = ""
        @State private var chosenScope: NewTabPickerContent.Scope
        @State private var highlightedID: String?
        // Ignore hover briefly after keyboard navigation so programmatic scrolling doesn't steal the highlight back.
        @State private var keyboardMove = KeyboardMove(rowID: "", at: .distantPast)

        private struct KeyboardMove: Equatable {
            var rowID: String
            var at: Date
        }

        init(
            tabManager: TabManager,
            scope: NewTabPickerContent.Scope,
            dismiss: @escaping () -> Void,
            onOpen: @escaping () -> Void,
        ) {
            self.tabManager = tabManager
            self.dismiss = dismiss
            self.onOpen = onOpen
            _chosenScope = State(initialValue: scope)
        }

        private static let scopeColumnWidth: CGFloat = 240
        private static let resultColumnWidth: CGFloat = 420
        private static let listHeights: ClosedRange<CGFloat> = 120 ... 400
        private static let searchRowHeight: CGFloat = 44
        fileprivate static let rowHeight: CGFloat = 32
        fileprivate static let rowSpacing: CGFloat = 2

        var body: some View {
            let choices = NewTabDirectoryChoices(tabManager: tabManager)
            let content = NewTabPickerContent(choices: choices, tabManager: tabManager)
            let scopes = content.scopes
            let scope = scopes.contains { $0.scope == chosenScope } ? chosenScope : .all
            let pane = content.pane(for: scope, query: query)
            let rows = pane.sections.flatMap(\.rows).filter(\.isEnabled)
            let highlighted = rows.first { $0.id == highlightedID } ?? rows.first

            VStack(spacing: 0) {
                HStack(spacing: DS.Padding.s) {
                    Image(systemName: "magnifyingglass")
                        .font(DS.Font.body)
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                    NewTabSearchField(
                        text: $query,
                        placeholder: String(
                            localized: "Search",
                            comment: "Placeholder of the search field over the Mac's new-tab popover",
                        ),
                        onMove: { step in move(by: step, in: rows, from: highlighted) },
                        onSubmit: {
                            if let highlighted { perform(highlighted) }
                        },
                        onCycleScope: { step in cycleScope(by: step, in: scopes, from: scope) },
                        onCancel: dismiss,
                    )
                }
                .padding(.horizontal, DS.Padding.l)
                .frame(height: Self.searchRowHeight)

                Divider()

                HStack(spacing: 0) {
                    if scopes.count > 1 {
                        scopeColumn(scopes, selected: scope)
                            .frame(width: Self.scopeColumnWidth)
                        Divider()
                    }
                    resultColumn(pane, highlighted: highlighted)
                        .frame(width: Self.resultColumnWidth)
                }
            }
            // Keep height stable from resting content so switching scopes or filtering never resizes the popover.
            // The 1 is the divider under the search row.
            .frame(
                height: Self.searchRowHeight + 1
                    + min(max(content.restingListHeight, Self.listHeights.lowerBound), Self.listHeights.upperBound),
            )
            .onAppear { NewTabMenuElements.askRemoteDevices() }
        }

        // MARK: - Columns

        private func scopeColumn(_ scopes: [NewTabPickerContent.ScopeItem], selected: NewTabPickerContent.Scope) -> some View {
            // Hide indicators so permanent mouse scrollbars don't overlap trailing session counts.
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(scopes) { item in
                        if item.startsDevices {
                            NewTabPickerHeader(title: String(localized: "Other Devices"))
                        }
                        Button {
                            chosenScope = item.scope
                            highlightedID = nil
                        } label: {
                            NewTabScopeRow(item: item, isSelected: item.scope == selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(item.scope == selected ? [.isSelected] : [])
                    }
                }
                .padding(DS.Padding.s)
            }
        }

        private func resultColumn(_ pane: NewTabPickerContent.Pane, highlighted: NewTabPickerContent.Row?) -> some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Self.rowSpacing) {
                        ForEach(pane.sections) { section in
                            if let title = section.title {
                                NewTabPickerHeader(title: title)
                            }
                            ForEach(section.rows) { row in
                                Button {
                                    perform(row)
                                } label: {
                                    NewTabPickerRow(row: row, isHighlighted: row.id == highlighted?.id)
                                }
                                .buttonStyle(.plain)
                                .disabled(!row.isEnabled)
                                .onHover { isInside in
                                    guard isInside, row.isEnabled,
                                          Date().timeIntervalSince(keyboardMove.at) > 0.3
                                    else { return }
                                    highlightedID = row.id
                                }
                                .id(row.id)
                            }
                        }
                        if let note = pane.note {
                            Text(verbatim: note)
                                .font(DS.Font.label)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: pane.sections.isEmpty ? .center : .leading)
                                .padding(.horizontal, DS.Padding.m)
                                .padding(.vertical, pane.sections.isEmpty ? DS.Padding.xl : DS.Padding.s)
                        }
                    }
                    .padding(DS.Padding.s)
                    .padding(.trailing, DS.Padding.s)
                }
                .onChange(of: keyboardMove) { move in
                    proxy.scrollTo(move.rowID)
                }
            }
        }

        // MARK: - Actions

        private func move(by step: Int, in rows: [NewTabPickerContent.Row], from current: NewTabPickerContent.Row?) {
            guard !rows.isEmpty else { return }
            let index = current.flatMap { current in rows.firstIndex { $0.id == current.id } }
            let next = index.map { min(max($0 + step, 0), rows.count - 1) } ?? 0
            highlightedID = rows[next].id
            keyboardMove = KeyboardMove(rowID: rows[next].id, at: Date())
        }

        private func cycleScope(
            by step: Int,
            in scopes: [NewTabPickerContent.ScopeItem],
            from current: NewTabPickerContent.Scope,
        ) {
            guard scopes.count > 1, let index = scopes.firstIndex(where: { $0.scope == current }) else { return }
            chosenScope = scopes[(index + step + scopes.count) % scopes.count].scope
            highlightedID = nil
        }

        private func perform(_ row: NewTabPickerContent.Row) {
            guard row.isEnabled else { return }
            dismiss()
            switch row.action {
            case let .open(origin):
                tabManager.newTab(origin)
            case let .attach(hostID, sessionIDs):
                for sessionID in sessionIDs {
                    tabManager.openRemoteTab(attachingTo: sessionID, hostID: hostID)
                }
            }
            onOpen()
        }
    }

    // MARK: - Content

    @MainActor
    struct NewTabPickerContent {
        enum Scope: Hashable {
            case all
            case local
            case host(String)
        }

        struct ScopeItem: Identifiable {
            var scope: Scope
            var title: String
            var symbol: String
            var count: Int?
            var status: String?
            var isAvailable = true
            var startsDevices = false

            var id: Scope {
                scope
            }
        }

        struct Row: Identifiable {
            enum Action {
                case open(TabManager.Origin)
                case attach(hostID: String, sessionIDs: [UInt64])
            }

            var id: String
            var title: String
            var detail: String?
            var symbol: String
            var isOpenHere = false
            var isEnabled = true
            var action: Action
            var keywords: [String] = []
        }

        struct Section: Identifiable {
            var id: String
            var title: String?
            var rows: [Row]
        }

        struct Pane {
            var sections: [Section]
            var note: String?
        }

        let choices: NewTabDirectoryChoices
        let tabManager: TabManager

        /// Collapse into a single list when there are two or fewer paired devices.
        private static let singleListDeviceLimit = 2

        private var isSingleList: Bool {
            choices.remoteHosts.count <= Self.singleListDeviceLimit
        }

        var restingListHeight: CGFloat {
            let row = NewTabPicker.rowHeight + NewTabPicker.rowSpacing
            let header: CGFloat = 36
            let padding = DS.Padding.s * 2
            let scopes = scopes
            let column = scopes.count > 1 ? CGFloat(scopes.count) * row + header : 0
            let pane = pane(for: .all, query: "")
            let page = pane.sections.reduce(0) { height, section in
                height + CGFloat(section.rows.count) * row + (section.title == nil ? 0 : header)
            }
            return max(column, page) + padding
        }

        var scopes: [ScopeItem] {
            guard !isSingleList else {
                return [ScopeItem(scope: .all, title: "", symbol: "desktopcomputer")]
            }
            var items = [
                ScopeItem(
                    scope: .all,
                    title: String(
                        localized: "All Devices",
                        comment: "New-tab popover on the Mac: the choice that lists this Mac and every paired device together",
                    ),
                    symbol: "square.grid.2x2",
                ),
                ScopeItem(
                    scope: .local,
                    title: String(
                        localized: "This Mac",
                        comment: "New-tab popover on the Mac: the choice that lists only this Mac's directories",
                    ),
                    symbol: "desktopcomputer",
                ),
            ]
            for (index, host) in choices.remoteHosts.enumerated() {
                var item = ScopeItem(scope: .host(host.id), title: host.displayName, symbol: "network")
                item.startsDevices = index == 0
                if let unavailable = choices.unavailableText(for: host) {
                    item.status = unavailable
                    item.isAvailable = false
                } else {
                    switch choices.listing(of: host) {
                    case let .listed(sessions):
                        item.count = sessions.isEmpty ? nil : sessions.count
                    case let other:
                        item.status = RemoteSessionCatalog.statusText(other)
                    }
                }
                items.append(item)
            }
            return items
        }

        func pane(for scope: Scope, query: String) -> Pane {
            let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
            let isSearching = !words.isEmpty
            var sections: [Section] = []
            var note: String?
            switch scope {
            case .local:
                sections = localSections
            case .all:
                sections = localSections
                for host in choices.remoteHosts {
                    var rows: [Row] = []
                    if let unavailable = choices.unavailableText(for: host) {
                        if isSingleList { rows = [statusRow(unavailable, on: host)] }
                    } else if isSingleList {
                        rows = self.rows(on: host)
                        if let status = RemoteSessionCatalog.statusText(choices.listing(of: host)) {
                            rows.append(statusRow(status, on: host))
                        }
                    } else {
                        rows = isSearching ? self.rows(on: host) : sessionRows(on: host)
                    }
                    sections.append(Section(id: "host:\(host.id)", title: host.displayName, rows: rows))
                }
            case let .host(hostID):
                guard let host = choices.remoteHosts.first(where: { $0.id == hostID }) else { break }
                if let unavailable = choices.unavailableText(for: host) {
                    return Pane(sections: [], note: unavailable)
                }
                sections = hostSections(host)
                note = RemoteSessionCatalog.statusText(choices.listing(of: host))
            }
            if isSearching {
                sections = sections.map { section in
                    var section = section
                    section.rows = section.rows.filter { row in
                        guard row.isEnabled else { return false }
                        let text = ([row.title, row.detail ?? "", section.title ?? ""] + row.keywords).joined(separator: "\n")
                        return words.allSatisfy { text.localizedStandardContains($0) }
                    }
                    return section
                }
            }
            sections.removeAll { $0.rows.isEmpty }
            if isSearching, sections.isEmpty {
                note = String(
                    localized: "No Results",
                    comment: "New-tab popover on the Mac: nothing matches what was typed in the search field",
                )
            }
            return Pane(sections: sections, note: note)
        }

        // MARK: This Mac

        private var localSections: [Section] {
            guard !AppEdition.isRemoteOnly else { return [] }
            let home = Row(
                id: "home",
                title: String(
                    localized: "Home (directory)",
                    comment: "Menu item: opens a terminal in the home directory; the English text is “Home”",
                ),
                detail: "~",
                symbol: "house",
                action: .open(.home),
            )
            let open = choices.openTabs.map { tab in
                directoryRow(
                    id: "tab:\(tab.sessionID)",
                    tab.directory,
                    symbol: "macwindow",
                    action: .open(.session(tab.sessionID)),
                )
            }
            let recent = choices.recents.map { directory in
                directoryRow(id: "dir:\(directory.path)", directory, symbol: "clock", action: .open(.directory(directory)))
            }
            return [
                Section(id: "home", title: nil, rows: [home]),
                Section(id: "tabs", title: String(localized: "Open Tabs"), rows: open),
                Section(id: "recent", title: String(localized: "Recent"), rows: recent),
            ]
        }

        private func directoryRow(id: String, _ directory: TerminalDirectory, symbol: String, action: Row.Action) -> Row {
            Row(
                id: id,
                title: directory.name,
                detail: directory.label == directory.name ? nil : directory.label,
                symbol: symbol,
                action: action,
            )
        }

        // MARK: A paired device

        private func hostSections(_ host: PairedRemoteHost) -> [Section] {
            var actions = [freshRow(on: host)]
            let sessions = choices.sessions(on: host)
            if !sessions.isEmpty {
                let closed = sessions.filter { !tabManager.hasOpenRemoteSession($0, on: host) }
                actions.append(Row(
                    id: "all:\(host.id)",
                    title: String(localized: "Open All"),
                    symbol: "square.stack",
                    isEnabled: !closed.isEmpty,
                    action: .attach(hostID: host.id, sessionIDs: closed.map(\.id)),
                ))
            }
            return [
                Section(id: "actions:\(host.id)", title: nil, rows: actions),
                Section(id: "sessions:\(host.id)", title: String(localized: "Open Terminals"), rows: sessionRows(on: host)),
                Section(id: "recent:\(host.id)", title: String(localized: "Recent"), rows: recentRows(on: host)),
            ]
        }

        private func rows(on host: PairedRemoteHost) -> [Row] {
            [freshRow(on: host)] + sessionRows(on: host) + recentRows(on: host)
        }

        private func statusRow(_ status: String, on host: PairedRemoteHost) -> Row {
            Row(
                id: "status:\(host.id)",
                title: status,
                symbol: "ellipsis",
                isEnabled: false,
                action: .attach(hostID: host.id, sessionIDs: []),
            )
        }

        private func freshRow(on host: PairedRemoteHost) -> Row {
            Row(
                id: "new:\(host.id)",
                title: String(localized: "New Terminal", comment: "Menu item: a fresh shell on another device"),
                symbol: "plus",
                action: .open(.remote(hostID: host.id)),
                keywords: [host.displayName],
            )
        }

        private func sessionRows(on host: PairedRemoteHost) -> [Row] {
            choices.sessions(on: host).map { session in
                let place = session.directory?.name
                return Row(
                    id: "session:\(host.id):\(session.id)",
                    title: session.menuTitle,
                    detail: place == session.menuTitle ? nil : place,
                    symbol: "terminal",
                    isOpenHere: tabManager.hasOpenRemoteSession(session, on: host),
                    action: .attach(hostID: host.id, sessionIDs: [session.id]),
                    keywords: [host.displayName, session.processName ?? "", session.directory?.label ?? ""],
                )
            }
        }

        private func recentRows(on host: PairedRemoteHost) -> [Row] {
            (choices.remoteRecents[host.id] ?? []).map { directory in
                var row = directoryRow(
                    id: "recent:\(host.id):\(directory.path)",
                    directory,
                    symbol: "clock",
                    action: .open(.remote(hostID: host.id, directory: directory)),
                )
                row.keywords = [host.displayName]
                return row
            }
        }
    }

    // MARK: - Rows

    private struct NewTabPickerHeader: View {
        let title: String

        var body: some View {
            Text(verbatim: title)
                .font(DS.Font.captionEmphasis)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .padding(.horizontal, DS.Padding.m)
                .padding(.top, DS.Padding.m)
                .padding(.bottom, DS.Padding.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private struct NewTabScopeRow: View {
        let item: NewTabPickerContent.ScopeItem
        let isSelected: Bool

        var body: some View {
            HStack(spacing: DS.Padding.s) {
                Image(systemName: item.symbol)
                    .font(DS.Font.label)
                    .frame(width: 20)
                Text(verbatim: item.title)
                    .font(isSelected ? DS.Font.labelEmphasis : DS.Font.label)
                    .lineLimit(1)
                Spacer(minLength: DS.Padding.xs)
                if let count = item.count {
                    Text(verbatim: "\(count)")
                        .font(DS.Font.caption)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
            .foregroundColor(item.isAvailable ? .primary : .secondary)
            .pickerRowChrome(isSelected: isSelected)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: item.title))
            .accessibilityValue(Text(verbatim: item.count.map { "\($0)" } ?? item.status ?? ""))
        }
    }

    private struct NewTabPickerRow: View {
        let row: NewTabPickerContent.Row
        let isHighlighted: Bool

        var body: some View {
            HStack(spacing: DS.Padding.s) {
                Image(systemName: row.symbol)
                    .font(DS.Font.label)
                    .foregroundColor(.secondary)
                    .frame(width: 20)
                Text(verbatim: row.title)
                    .font(DS.Font.label)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: DS.Padding.s)
                if let detail = row.detail {
                    Text(verbatim: detail)
                        .font(DS.Font.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                if row.isOpenHere {
                    Image(systemName: "checkmark")
                        .font(DS.Font.captionEmphasis)
                        .foregroundColor(.accentColor)
                        .accessibilityLabel("Already Open in This Window")
                }
            }
            .opacity(row.isEnabled ? 1 : 0.4)
            .pickerRowChrome(isSelected: isHighlighted)
        }
    }

    // MARK: - Search field

    /// UIKit field so ↑/↓/Tab/Escape drive list navigation on Catalyst 15+ (SwiftUI key handling requires 17+).
    private struct NewTabSearchField: UIViewRepresentable {
        @Binding var text: String
        let placeholder: String
        let onMove: (Int) -> Void
        let onSubmit: () -> Void
        let onCycleScope: (Int) -> Void
        let onCancel: () -> Void
        @Environment(\.interfaceTextScale) private var scale

        func makeUIView(context: Context) -> Field {
            let field = Field(frame: .zero)
            field.borderStyle = .none
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.returnKeyType = .go
            field.focusEffect = nil
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.delegate = context.coordinator
            field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
            return field
        }

        func updateUIView(_ field: Field, context: Context) {
            context.coordinator.parent = self
            field.owner = context.coordinator
            if field.text != text {
                field.text = text
            }
            field.placeholder = placeholder
            field.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize * scale)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        final class Coordinator: NSObject, UITextFieldDelegate {
            var parent: NewTabSearchField

            init(parent: NewTabSearchField) {
                self.parent = parent
            }

            @objc func changed(_ field: UITextField) {
                parent.text = field.text ?? ""
            }

            func textFieldShouldReturn(_: UITextField) -> Bool {
                parent.onSubmit()
                return false
            }
        }

        final class Field: UITextField {
            weak var owner: Coordinator?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                guard window != nil else { return }
                // Defer until the popover's window is key, or becomeFirstResponder is refused.
                DispatchQueue.main.async { [weak self] in
                    _ = self?.becomeFirstResponder()
                }
            }

            // Yield arrows, Tab, and Escape to the input method while composing marked text.
            override var keyCommands: [UIKeyCommand]? {
                guard markedTextRange == nil else { return [] }
                return [
                    command(UIKeyCommand.inputUpArrow, [], #selector(moveUp(_:))),
                    command(UIKeyCommand.inputDownArrow, [], #selector(moveDown(_:))),
                    command("\t", [], #selector(nextScope(_:))),
                    command("\t", .shift, #selector(previousScope(_:))),
                    command(UIKeyCommand.inputEscape, [], #selector(cancel(_:))),
                ]
            }

            private func command(_ input: String, _ modifiers: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
                let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
                command.wantsPriorityOverSystemBehavior = true
                return command
            }

            @objc private func moveUp(_: Any?) {
                owner?.parent.onMove(-1)
            }

            @objc private func moveDown(_: Any?) {
                owner?.parent.onMove(1)
            }

            @objc private func nextScope(_: Any?) {
                owner?.parent.onCycleScope(1)
            }

            @objc private func previousScope(_: Any?) {
                owner?.parent.onCycleScope(-1)
            }

            @objc private func cancel(_: Any?) {
                owner?.parent.onCancel()
            }
        }
    }

    // MARK: - Presentation

    extension View {
        func newTabPicker(
            isPresented: Binding<Bool>,
            tabManager: TabManager,
            arrowEdge: Edge = .top,
            scope: NewTabPickerContent.Scope = .all,
            onOpen: @escaping () -> Void = {},
        ) -> some View {
            popover(isPresented: isPresented, arrowEdge: arrowEdge) {
                NewTabPicker(
                    tabManager: tabManager,
                    scope: scope,
                    dismiss: { isPresented.wrappedValue = false },
                    onOpen: onOpen,
                )
                .keepsPopover()
            }
        }

        /// Keeps a popover a popover: a narrow window or sheet reads as compact, and a compact popover becomes a sheet.
        @ViewBuilder
        func keepsPopover() -> some View {
            if #available(macCatalyst 16.4, *) {
                presentationCompactAdaptation(.popover)
            } else {
                self
            }
        }
    }

    private extension View {
        func pickerRowChrome(isSelected: Bool) -> some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
            return padding(.horizontal, DS.Padding.m)
                .frame(height: NewTabPicker.rowHeight)
                .background(shape.fill(isSelected ? Color.primary.opacity(0.12) : Color.clear))
                .contentShape(shape)
        }
    }
#endif
