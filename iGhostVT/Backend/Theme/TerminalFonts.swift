//
//  TerminalFonts.swift
//  iGhostVT
//

#if os(iOS) && !targetEnvironment(macCatalyst)
    import Combine
    import UIKit

    /// The font packages under the bootstrap's `/usr/share/ighostvt/fonts`, registered so that Ghostty finds them by
    /// family, and the one the terminal uses.
    @MainActor
    final class TerminalFonts: ObservableObject {
        static let shared = TerminalFonts()

        private static let key = "Terminal.fontFamily"

        @Published private(set) var families: [String] = []

        /// Sent once `family` may read differently (`$families` publishes before).
        let didChange = PassthroughSubject<Void, Never>()

        private let folder = PackageArchitecture
            .installRoot(
                bundlePath: Bundle.main.bundlePath,
                rootlessPrefix: PackageArchitecture.defaultRootlessPrefix
            )
            .map { URL(fileURLWithPath: $0 + "/usr/share/ighostvt/fonts", isDirectory: true) }
        /// Registered now, with the manifest each was read by: an update of the package brings another.
        private var registered: [URL: (manifest: Data, package: FontPackage)] = [:]
        /// Why a package was left out, so that the log says it once.
        private var skipped: [URL: String] = [:]
        private var activation: AnyCancellable?

        private init() {}

        /// The chosen family while its package is installed. The choice outlives the package, for when it comes back.
        var family: String? {
            UserDefaults.standard.string(forKey: Self.key).flatMap { families.contains($0) ? $0 : nil }
        }

        func choose(_ family: String?) {
            objectWillChange.send()
            UserDefaults.standard.set(family, forKey: Self.key)
            didChange.send()
        }

        /// Comes before the first tab, which would otherwise start in the default font.
        func start() {
            rescan()
            activation = NotificationCenter.default
                .publisher(for: AppActivity.didBecomeActive)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.rescan() }
                }
        }

        /// Packages come and go with no word to the app, often from one of its own tabs.
        func rescan() {
            let installed = installedManifests()
            for (folder, entry) in registered where installed[folder] != entry.manifest {
                entry.package.unregister()
                registered[folder] = nil
            }
            skipped = skipped.filter { installed[$0.key] != nil }
            for (folder, manifest) in installed where registered[folder] == nil {
                do {
                    let package = try FontPackage(at: folder, manifest: manifest)
                    try package.register()
                    registered[folder] = (manifest, package)
                    skipped[folder] = nil
                } catch {
                    let reason = String(describing: error)
                    guard skipped[folder] != reason else { continue }
                    skipped[folder] = reason
                    AppLog.warning(.ghostty, "left out the font \(folder.lastPathComponent): \(reason)")
                }
            }
            let families = Set(registered.values.map(\.package.family)).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            guard families != self.families else { return }
            self.families = families
            didChange.send()
        }

        private func installedManifests() -> [URL: Data] {
            guard let folder,
                  let contents = try? FileManager.default.contentsOfDirectory(
                      at: folder,
                      includingPropertiesForKeys: nil
                  )
            else { return [:] }
            return contents.filter { $0.pathExtension == FontPackage.fileExtension }.reduce(into: [:]) { found, package in
                let manifest = package.appendingPathComponent(FontPackage.manifestName)
                found[package] = (try? Data(contentsOf: manifest)) ?? Data()
            }
        }
    }
#endif
