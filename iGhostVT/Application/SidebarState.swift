//
//  SidebarState.swift
//  iGhostVT
//

import Foundation

/// Per-window sidebar state: visibility, width, and folded device groups.
///
/// Each window starts from the values last written to `UserDefaults`, then
/// keeps its own copy so toggling, resizing, or folding in one window never
/// alters any other open window. Writing a change persists it back as the
/// starting point for future windows.
struct SidebarState {
    static let visibleKey = "Sidebar.visible"
    static let widthKey = "Sidebar.width"
    static let collapsedDevicesKey = "Sidebar.collapsedDevices"

    /// Open by default at regular width, the way Safari shows its sidebar on
    /// iPad, and remembered for future windows once the user takes a side.
    static let defaultVisible = true
    static let defaultWidth: Double = 300
    /// Wide enough for tab titles, narrow enough to leave the terminal a
    /// usable grid in a half-width Split View window.
    static let widthRange: ClosedRange<Double> = 240 ... 420

    private let defaults: UserDefaults

    var showsSidebar: Bool {
        didSet {
            guard showsSidebar != oldValue else { return }
            defaults.set(showsSidebar, forKey: Self.visibleKey)
        }
    }

    var sidebarWidth: Double {
        didSet {
            let clamped = Self.clampWidth(sidebarWidth)
            if sidebarWidth != clamped {
                sidebarWidth = clamped
            }
            guard sidebarWidth != oldValue else { return }
            defaults.set(sidebarWidth, forKey: Self.widthKey)
        }
    }

    /// The folded device groups' keys (`TabGrouping.Group.key`).
    private(set) var collapsedDevices: Set<String> {
        didSet {
            guard collapsedDevices != oldValue else { return }
            defaults.set(Self.encodeCollapsedDevices(collapsedDevices), forKey: Self.collapsedDevicesKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsSidebar = defaults.object(forKey: Self.visibleKey) as? Bool ?? Self.defaultVisible
        if let storedWidth = defaults.object(forKey: Self.widthKey) as? Double, storedWidth.isFinite {
            sidebarWidth = Self.clampWidth(storedWidth)
        } else {
            sidebarWidth = Self.defaultWidth
        }
        let storedCollapsed = defaults.string(forKey: Self.collapsedDevicesKey) ?? ""
        collapsedDevices = Self.decodeCollapsedDevices(storedCollapsed)
    }

    static func clampWidth(_ width: Double) -> Double {
        guard width.isFinite else { return defaultWidth }
        return min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }

    func isDeviceCollapsed(_ key: String) -> Bool {
        collapsedDevices.contains(key)
    }

    mutating func toggleDeviceCollapsed(_ key: String) {
        if collapsedDevices.remove(key) == nil {
            collapsedDevices.insert(key)
        }
    }

    /// A terminal opened from a folded group's `+` shows up in it.
    mutating func expandDevice(_ key: String) {
        collapsedDevices.remove(key)
    }

    static func decodeCollapsedDevices(_ storage: String) -> Set<String> {
        Set(storage.split(separator: "\n").map(String.init))
    }

    static func encodeCollapsedDevices(_ keys: Set<String>) -> String {
        keys.sorted().joined(separator: "\n")
    }
}
