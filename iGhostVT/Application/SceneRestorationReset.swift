import Foundation

/// Removes this bundle's `.savedState` archive on cold launch before UIKit can
/// restore a stale scene configuration or delegate class.
enum SceneRestorationReset {
    static func removeSavedState(in library: URL, bundleIdentifier: String) throws {
        let savedState = library
            .appendingPathComponent("Saved Application State", isDirectory: true)
            .appendingPathComponent("\(bundleIdentifier).savedState", isDirectory: true)
        guard FileManager.default.fileExists(atPath: savedState.path) else { return }
        try FileManager.default.removeItem(at: savedState)
    }
}
