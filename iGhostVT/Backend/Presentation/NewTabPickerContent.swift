//
//  NewTabPickerContent.swift
//  iGhostVT
//

#if os(macOS) || targetEnvironment(macCatalyst)
    import Foundation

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
                        let text = ([row.title, row.detail ?? "", section.title ?? ""] + row.keywords)
                            .joined(separator: "\n")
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
                directoryRow(
                    id: "dir:\(directory.path)",
                    directory,
                    symbol: "clock",
                    action: .open(.directory(directory))
                )
            }
            return [
                Section(id: "home", title: nil, rows: [home]),
                Section(id: "tabs", title: String(localized: "Open Tabs"), rows: open),
                Section(id: "recent", title: String(localized: "Recent"), rows: recent),
            ]
        }

        private func directoryRow(
            id: String,
            _ directory: TerminalDirectory,
            symbol: String,
            action: Row.Action
        ) -> Row {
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
                Section(
                    id: "sessions:\(host.id)",
                    title: String(localized: "Open Terminals"),
                    rows: sessionRows(on: host)
                ),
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
#endif
