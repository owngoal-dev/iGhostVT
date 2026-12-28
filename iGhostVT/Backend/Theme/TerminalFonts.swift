//
//  TerminalFonts.swift
//  iGhostVT
//

import Combine
import Foundation

/// The font packages on this device, registered so that Ghostty finds them by family, and the one the terminal uses.
/// Some come with a package of the bootstrap, and some were opened in the app, which can remove those again.
@MainActor
final class TerminalFonts: ObservableObject {
    private static let key = "Terminal.fontFamily"

    /// By family, which no two of them share.
    @Published private(set) var fonts: [FontPackage] = []

    /// Sent once `family` may read differently (`$fonts` publishes before).
    let didChange = PassthroughSubject<Void, Never>()

    private let own: URL
    private let bootstrap: URL?
    private let defaults: UserDefaults

    /// With the manifest each was read by: an update of the package brings another.
    private var registered: [URL: (manifest: Data, package: FontPackage)] = [:]
    /// Why a package was left out, so that the log says it once.
    private var leftOut: [URL: String] = [:]
    private var activation: AnyCancellable?

    init(own: URL, bootstrap: URL?, defaults: UserDefaults = .standard) {
        self.own = own
        self.bootstrap = bootstrap
        self.defaults = defaults
    }

    /// Comes before the first tab, which would otherwise start in the default font.
    func start(rescanningOn activation: Notification.Name) {
        // Of an installation or a removal that was cut off.
        try? FileManager.default.removeItem(at: staging)
        rescan()
        self.activation = NotificationCenter.default.publisher(for: activation)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.rescan() }
            }
    }

    // MARK: - The choice

    /// The chosen family while its package is installed. The choice outlives a package of the bootstrap, for when it
    /// comes back.
    var family: String? {
        defaults.string(forKey: Self.key).flatMap { family in
            fonts.contains { $0.family == family } ? family : nil
        }
    }

    func choose(_ family: String?) {
        objectWillChange.send()
        defaults.set(family, forKey: Self.key)
        didChange.send()
    }

    // MARK: - What is installed

    /// Packages come and go with no word to the app, often from one of its own tabs.
    func rescan() {
        var reasons: [URL: String] = [:]
        var wanted: [URL: (manifest: Data, package: FontPackage)] = [:]
        var families: Set<String> = []
        // The app's own first: of two with one family it is the one that can be removed here, and the other takes over.
        for folder in packages(in: own) + (bootstrap.map(packages) ?? []) {
            do {
                let manifest = try manifest(of: folder)
                let package = if let known = registered[folder], known.manifest == manifest {
                    known.package
                } else {
                    try FontPackage(at: folder, manifest: manifest)
                }
                guard package.identifier == folder.deletingPathExtension().lastPathComponent else {
                    throw FontPackage.Invalid.damaged("its Identifier is not its name")
                }
                guard families.insert(package.family).inserted else {
                    throw FontPackage.Invalid.damaged("another package has \(package.family)")
                }
                wanted[folder] = (manifest, package)
            } catch {
                reasons[folder] = String(describing: error)
            }
        }
        for (folder, entry) in registered where wanted[folder]?.manifest != entry.manifest {
            entry.package.unregister()
            registered[folder] = nil
        }
        for (folder, entry) in wanted where registered[folder] == nil {
            do {
                try entry.package.register()
                registered[folder] = entry
            } catch {
                reasons[folder] = String(describing: error)
            }
        }
        for (folder, reason) in reasons where leftOut[folder] != reason {
            AppLog.warning(.ghostty, "left out the font \(folder.lastPathComponent): \(reason)")
        }
        leftOut = reasons
        let fonts = registered.values.map(\.package).sorted {
            $0.family.localizedCaseInsensitiveCompare($1.family) == .orderedAscending
        }
        guard fonts != self.fonts else { return }
        self.fonts = fonts
        didChange.send()
    }

    private func packages(in folder: URL) -> [URL] {
        // By name: as URLs they come back with `/var` resolved.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted()
            .map { folder.appendingPathComponent($0, isDirectory: true) }
            .filter { $0.pathExtension == FontPackage.fileExtension }
    }

    private func manifest(of folder: URL) throws -> Data {
        let url = folder.appendingPathComponent(FontPackage.manifestName)
        guard FontPackage.isFile(url) else { throw FontPackage.Invalid.damaged("it has no manifest") }
        return try Data(contentsOf: url)
    }

    // MARK: - The app's own

    /// On the same volume as the packages, and not one of them: a package gets its place, or leaves it, at one stroke.
    private var staging: URL {
        own.appendingPathComponent(".staging", isDirectory: true)
    }

    private func makeStagingFolder() throws -> URL {
        let folder = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func isRemovable(_ font: FontPackage) -> Bool {
        font.folder.deletingLastPathComponent().path == own.path
    }

    /// The font in the place of `opened`, which installing it would replace.
    func predecessor(of opened: FontPackage) -> FontPackage? {
        fonts.first { isRemovable($0) && $0.identifier == opened.identifier }
    }

    /// Whether another package already has the font, one of the bootstrap for example.
    func isInstalledElsewhere(_ opened: FontPackage) -> Bool {
        fonts.contains { font in
            !(isRemovable(font) && font.identifier == opened.identifier)
                && (font.identifier == opened.identifier || font.family == opened.family)
        }
    }

    /// Takes a copy of an opened package, of nothing but what belongs in one. It waits for `install` or `discard`, so
    /// that what is installed is what was checked.
    func stage(_ source: URL) throws -> FontPackage {
        // An opened file comes before the app is active, and the answer depends on what is there now.
        rescan()
        let manifest = try manifest(of: source)
        let opened = try FontPackage(at: source, manifest: manifest)
        let folder = try makeStagingFolder()
        do {
            let copy = folder.appendingPathComponent(
                "\(opened.identifier).\(FontPackage.fileExtension)",
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
            try manifest.write(to: copy.appendingPathComponent(FontPackage.manifestName))
            let license = source.appendingPathComponent(FontPackage.licenseName)
            for file in opened.files + (FontPackage.isFile(license) ? [license] : []) {
                try FileManager.default.copyItem(at: file, to: copy.appendingPathComponent(file.lastPathComponent))
            }
            return try FontPackage(at: copy, manifest: manifest)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func discard(_ staged: FontPackage) {
        try? FileManager.default.removeItem(at: staged.folder.deletingLastPathComponent())
    }

    func install(_ staged: FontPackage) throws {
        let place = own.appendingPathComponent(staged.folder.lastPathComponent, isDirectory: true)
        defer {
            // With the one that was there before.
            discard(staged)
            rescan()
        }
        unregister(place)
        let isReplacing = FileManager.default.fileExists(atPath: place.path)
        guard renamex_np(staged.folder.path, place.path, isReplacing ? UInt32(RENAME_SWAP) : 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Left from a package of the bootstrap that is gone, the choice would put this one in use unasked.
        if family == nil, defaults.string(forKey: Self.key) == staged.family {
            defaults.removeObject(forKey: Self.key)
        }
    }

    /// The choice goes too: installed again, the font waits to be chosen.
    func remove(_ font: FontPackage) throws {
        defer { rescan() }
        let folder = try makeStagingFolder()
        unregister(font.folder)
        try FileManager.default.moveItem(
            at: font.folder,
            to: folder.appendingPathComponent(font.folder.lastPathComponent, isDirectory: true)
        )
        if family == font.family {
            defaults.removeObject(forKey: Self.key)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Before the files change: CoreText goes by their paths.
    private func unregister(_ folder: URL) {
        registered.removeValue(forKey: folder)?.package.unregister()
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
    extension TerminalFonts {
        static let shared = TerminalFonts(
            own: PackageArchitecture.sharedFolder.appendingPathComponent("Fonts", isDirectory: true),
            bootstrap: PackageArchitecture.installRoot.map {
                URL(fileURLWithPath: $0 + "/usr/share/ighostvt/fonts", isDirectory: true)
            }
        )
    }
#endif
