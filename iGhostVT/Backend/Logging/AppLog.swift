//
//  AppLog.swift
//  iGhostVT
//

import Dog
import Foundation
import os

/// Dual-sink app logger: unified `os.Logger` plus per-launch Dog file journal (written serially to avoid blocking callers).
enum AppLog {
    enum Category: String, CaseIterable {
        case app
        case session
        case tabs
        case transport
        case drop
        case ghostty
        case zmodem
        case keyboard
    }

    enum Level {
        case verbose
        case info
        case warning
        case error

        fileprivate var dogLevel: Dog.DogLevel {
            switch self {
            case .verbose: .verbose
            case .info: .info
            case .warning: .warning
            case .error: .error
            }
        }

        fileprivate var osLogType: OSLogType {
            switch self {
            case .verbose: .debug
            case .info: .info
            case .warning: .default
            case .error: .error
            }
        }
    }

    static let journalFileCount = 32

    /// Journal folder: `~/Library/Logs/iGhostVT/Journal` on Mac; `Documents/<bundleID>/Journal` on iOS (falling back to `Library/Logs` if Documents is unwritable).
    static let journalDirectory: URL = {
        let fileManager = FileManager.default
        let logs = fileManager
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/\(AppEdition.productName)/Journal", isDirectory: true)
        #if os(macOS) || targetEnvironment(macCatalyst)
            return logs
        #else
            let data = fileManager
                .urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? AppEdition.bundlePrefix, isDirectory: true)
                .appendingPathComponent("Journal", isDirectory: true)
            if (try? fileManager.createDirectory(at: data, withIntermediateDirectories: true)) != nil {
                return data
            }
            return logs
        #endif
    }()

    /// The file this launch writes; nil until `start()` ran, or when the
    /// folder could not be opened.
    static var currentFile: URL? {
        Dog.shared.currentLogFileLocation
    }

    /// Per-launch disk cap so verbose output floods cannot fill storage; overflow goes to unified log only.
    private static let journalByteLimit = 256 << 20

    /// Confined to `queue`.
    private nonisolated(unsafe) static var journalBytesWritten = 0

    private static let queue = DispatchQueue(label: "\(AppEdition.bundlePrefix).log", qos: .utility)
    private static let loggers: [Category: Logger] = Dictionary(
        uniqueKeysWithValues: Category.allCases.map {
            ($0, Logger(subsystem: AppEdition.bundlePrefix, category: $0.rawValue))
        },
    )

    static func start() {
        Dog.shared.maximumLogCount = journalFileCount
        do {
            try Dog.shared.initialization(writableDir: journalDirectory.deletingLastPathComponent())
        } catch {
            loggers[.app]?.error("journal could not be opened at \(journalDirectory.path, privacy: .public)")
        }
        // Sweep after initialization so this launch's file is included in the retained window.
        for launch in LogReader.launches().dropFirst(journalFileCount) {
            try? FileManager.default.removeItem(at: launch.url)
        }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        AppLog.info(.app, "\(AppEdition.productName) \(version) (\(build)) on \(ProcessInfo.processInfo.operatingSystemVersionString)")
    }

    static func verbose(_ category: Category, _ message: String) {
        write(.verbose, category, message)
    }

    static func info(_ category: Category, _ message: String) {
        write(.info, category, message)
    }

    static func warning(_ category: Category, _ message: String) {
        write(.warning, category, message)
    }

    static func error(_ category: Category, _ message: String) {
        write(.error, category, message)
    }

    nonisolated(unsafe) static var writesVerbose = false

    private static func write(_ level: Level, _ category: Category, _ message: String) {
        // Logged `.public` for on-device diagnostics (contains only IDs, sizes, and paths).
        loggers[category]?.log(level: level.osLogType, "\(message, privacy: .public)")
        if level == .verbose, !writesVerbose {
            return
        }
        queue.async {
            guard journalBytesWritten <= journalByteLimit else { return }
            // Include ~64 bytes of Dog framing per line so tiny chunks cannot bypass the cap.
            journalBytesWritten += message.utf8.count + 64
            if journalBytesWritten > journalByteLimit {
                Dog.shared.join(
                    Category.app.rawValue,
                    "journal capped at \(journalByteLimit >> 20) MiB for this launch; the rest reaches the unified log only",
                    level: .warning,
                )
                return
            }
            Dog.shared.join(category.rawValue, message, level: level.dogLevel)
        }
    }
}
