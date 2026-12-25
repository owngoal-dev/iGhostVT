//
//  LogViewerModel.swift
//  iGhostVT
//

import Combine
import Foundation

extension LogEntry.Level {
    var title: String {
        switch self {
        case .verbose: String(localized: "Verbose")
        case .info: String(localized: "Info")
        case .warning: String(localized: "Warning")
        case .error: String(localized: "Error")
        case .critical: String(localized: "Critical")
        }
    }
}

/// State for the log page; reads run off the main actor to keep large logs responsive.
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

    /// The helper's lines carry no level.
    private var hasLevels: Bool {
        #if GHOST_REMOTE
            true
        #else
            source != .daemon
        #endif
    }

    var visibleEntries: [LogEntry] {
        document.entries.filter { entry in
            (!hasLevels || levels.contains(entry.level))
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

    func toggle(_ level: LogEntry.Level) {
        levels.formSymmetricDifference([level])
    }

    func toggle(_ category: String) {
        categories.formSymmetricDifference([category])
    }
}
