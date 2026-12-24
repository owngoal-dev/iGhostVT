//
//  LogViewerView.swift
//  iGhostVT
//

import SwiftUI
import UIKit

#if !targetEnvironment(macCatalyst)
    /// Read-only log viewer for the app journal and daemon log (`LogReader`), newest at the bottom.
    struct LogViewerView: View {
        @StateObject private var model = LogViewerModel()
        @State private var window: UIWindow?
        /// Stays hidden until the initial jump to bottom completes to avoid visible flicker.
        @State private var revealed = false

        var body: some View {
            content
                .navigationTitle("Logs")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        menu
                    }
                }
                .background(WindowReader(window: $window))
                .onAppear(perform: model.loadOnce)
        }

        @ViewBuilder
        private var content: some View {
            let entries = model.visibleEntries
            if entries.isEmpty {
                emptyState
            } else {
                // Above the list so plain-list sticky section headers aren't re-laid out on scroll-to-end.
                VStack(spacing: 0) {
                    header(count: entries.count)
                    ScrollViewReader { proxy in
                        List {
                            ForEach(entries) { entry in
                                LogEntryRow(entry: entry)
                                    .id(entry.id)
                            }
                        }
                        .listStyle(.plain)
                        .opacity(revealed ? 1 : 0)
                        .onAppear {
                            scrollToEnd(proxy)
                        }
                        .onChange(of: model.document.readAt) { _ in
                            scrollToEnd(proxy)
                        }
                    }
                }
            }
        }

        private func header(count: Int) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: DS.Padding.s) {
                Image(systemName: "doc.text")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Padding.xs) {
                    Text(verbatim: model.fileName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(String.localizedStringWithFormat(
                        NSLocalizedString("%lld entries", comment: "A log entry count"),
                        count,
                    ))
                    .foregroundColor(Color.secondary.opacity(0.7))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(DS.Font.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, DS.Padding.l)
            .padding(.vertical, DS.Padding.s)
            .background(Color(.secondarySystemGroupedBackground))
            .overlay(alignment: .bottom) {
                Divider()
            }
            .accessibilityElement(children: .combine)
        }

        private var emptyState: some View {
            VStack(spacing: DS.Padding.m) {
                if model.isLoading {
                    ProgressView()
                } else {
                    Image(systemName: model.document.unreadable ? "doc.text.magnifyingglass" : "doc.text")
                        .font(DS.Font.heroSymbol)
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                    Text(
                        model.document.unreadable
                            ? LocalizedStringKey("Unable to read the log file. Refresh to try again.")
                            : LocalizedStringKey("No log entries. Refresh to check again."),
                    )
                    .font(DS.Font.body)
                    .foregroundColor(.secondary)
                    Text(verbatim: model.document.location)
                        .font(DS.Font.codeCaption)
                        .foregroundColor(Color.secondary.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(DS.Padding.xl)
        }

        /// Scrolls to the last row while hidden on first load, then fades the list in.
        private func scrollToEnd(_ proxy: ScrollViewProxy) {
            guard let last = model.visibleEntries.last else {
                revealed = true
                return
            }
            DispatchQueue.main.async {
                proxy.scrollTo(last.id, anchor: .bottom)
                DispatchQueue.main.async {
                    withAnimation(DS.Motion.smooth) {
                        revealed = true
                    }
                }
            }
        }

        private var menu: some View {
            Menu {
                // Ghost Remote has no helper, and no log of one to read.
                if !AppEdition.isRemoteOnly {
                    Picker("Source", selection: $model.source) {
                        Label("App", systemImage: "app")
                            .tag(LogSource.app)
                        Label("Terminal Helper", systemImage: "terminal")
                            .tag(LogSource.daemon)
                    }
                }
                if model.source == .app {
                    if !model.olderLaunches.isEmpty {
                        Menu {
                            Picker("Launch", selection: $model.launch) {
                                Text("Current Launch")
                                    .tag(URL?.none)
                                ForEach(model.olderLaunches) { launch in
                                    Text(verbatim: model.title(of: launch))
                                        .tag(Optional(launch.url))
                                }
                            }
                        } label: {
                            Label("Launch", systemImage: "clock")
                        }
                    }
                    // Daemon lines carry no level, so the level filter only applies to app logs.
                    Menu {
                        ForEach(LogEntry.Level.allCases, id: \.self) { level in
                            Toggle(isOn: model.setBinding(\.levels, member: level)) {
                                Text(level.title)
                            }
                        }
                    } label: {
                        Label("Level", systemImage: "slider.horizontal.3")
                    }
                }
                if !model.document.categories.isEmpty {
                    Menu {
                        Toggle(isOn: model.allCategoriesBinding) {
                            Text("All Categories")
                        }
                        Divider()
                        ForEach(model.document.categories, id: \.self) { category in
                            Toggle(isOn: model.setBinding(\.categories, member: category)) {
                                Text(verbatim: category)
                            }
                        }
                    } label: {
                        Label("Category", systemImage: "tag")
                    }
                }
                Divider()
                Button(action: model.reload) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                Button(action: share) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                if model.source == .app, !model.olderLaunches.isEmpty {
                    Divider()
                    Button(role: .destructive, action: model.deleteOlderLaunches) {
                        Label("Delete Older Logs", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Log Options")
        }

        private func share() {
            guard let url = LogReader.exportFile(model.source, launch: model.launch) else { return }
            ShareSheet.present(url, in: window)
        }
    }

    private struct LogEntryRow: View {
        let entry: LogEntry

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Padding.xs) {
                Text(verbatim: entry.message)
                    .font(DS.Font.code)
                    .foregroundColor(messageColor)
                HStack(spacing: DS.Padding.xs) {
                    if !entry.timestamp.isEmpty {
                        Text(verbatim: entry.timestamp)
                        Text(verbatim: "·")
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: entry.category)
                    if entry.level != .info {
                        Text(verbatim: "·")
                            .accessibilityHidden(true)
                        Text(entry.level.title)
                    }
                }
                .font(DS.Font.codeCaption)
                .foregroundColor(metaColor)
            }
            .padding(.vertical, DS.Padding.xs)
            .accessibilityElement(children: .combine)
            .listRowBackground(rowBackground)
            .contextMenu {
                Button {
                    UIPasteboard.general.string = entry.text
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button {
                    UIPasteboard.general.string = entry.message
                } label: {
                    Label("Copy Message", systemImage: "text.quote")
                }
            }
        }

        private var messageColor: Color {
            switch entry.level {
            case .verbose: .secondary
            case .info: .primary
            case .warning: .orange
            case .error, .critical: .red
            }
        }

        private var metaColor: Color {
            switch entry.level {
            case .warning: Color.orange.opacity(0.8)
            case .error, .critical: Color.red.opacity(0.8)
            default: Color.secondary.opacity(0.7)
            }
        }

        private var rowBackground: Color? {
            switch entry.level {
            case .warning: Color.orange.opacity(0.06)
            case .error, .critical: Color.red.opacity(0.06)
            default: nil
            }
        }
    }

    extension LogEntry.Level {
        var title: LocalizedStringKey {
            switch self {
            case .verbose: "Verbose"
            case .info: "Info"
            case .warning: "Warning"
            case .error: "Error"
            case .critical: "Critical"
            }
        }
    }

    /// State for `LogViewerView`; reads run off the main actor to keep large logs responsive.
    @MainActor
    final class LogViewerModel: ObservableObject {
        @Published var source: LogSource = .app {
            didSet {
                if source != oldValue {
                    // The two logs name their categories differently.
                    categories = []
                    reload()
                }
            }
        }

        /// Journal file to read; nil selects the current launch.
        @Published var launch: URL? {
            didSet {
                if launch != oldValue {
                    reload()
                }
            }
        }

        @Published var levels: Set<LogEntry.Level> = Set(LogEntry.Level.allCases)
        /// Empty means every tag.
        @Published var categories: Set<String> = []
        @Published private(set) var document = LogDocument()
        @Published private(set) var launches: [LogLaunch] = []
        @Published private(set) var isLoading = false

        var olderLaunches: [LogLaunch] {
            let current = AppLog.currentFile?.standardizedFileURL
            return launches.filter { $0.url.standardizedFileURL != current }
        }

        var fileName: String {
            (document.location as NSString).lastPathComponent
        }

        var visibleEntries: [LogEntry] {
            document.entries.filter { entry in
                (source == .daemon || levels.contains(entry.level))
                    && (categories.isEmpty || categories.contains(entry.category))
            }
        }

        private var hasLoaded = false

        func loadOnce() {
            guard !hasLoaded else { return }
            hasLoaded = true
            reload()
        }

        func reload() {
            let source = source
            let launch = launch
            isLoading = true
            Task.detached(priority: .userInitiated) {
                let launches = LogReader.launches()
                let document = LogReader.read(source, launch: launch)
                await MainActor.run { [weak self] in
                    guard let self, self.source == source, self.launch == launch else { return }
                    self.launches = launches
                    self.document = document
                    isLoading = false
                }
            }
        }

        func deleteOlderLaunches() {
            LogReader.deleteOlderLaunches()
            if launch != nil {
                launch = nil // triggers reload
            } else {
                reload()
            }
        }

        func title(of launch: LogLaunch) -> String {
            guard let date = launch.date else { return launch.url.lastPathComponent }
            return Self.launchTitleFormatter.string(from: date)
        }

        private static let launchTitleFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter
        }()

        func setBinding<T: Hashable>(
            _ keyPath: ReferenceWritableKeyPath<LogViewerModel, Set<T>>,
            member: T,
        ) -> Binding<Bool> {
            Binding(
                get: { self[keyPath: keyPath].contains(member) },
                set: { on in
                    if on {
                        self[keyPath: keyPath].insert(member)
                    } else {
                        self[keyPath: keyPath].remove(member)
                    }
                },
            )
        }

        var allCategoriesBinding: Binding<Bool> {
            Binding(
                get: { self.categories.isEmpty },
                set: { on in
                    if on {
                        self.categories = []
                    }
                },
            )
        }
    }
#endif
