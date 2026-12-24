import Foundation

// Per-window sidebar state (iGhostVT/Application/SidebarState.swift):
// visibility, width, and folded device groups are independent per open window
// while persisting changes as defaults for future windows.

var failures: [String] = []

func check<Value: Equatable>(_ actual: Value, _ expected: Value, _ description: String) {
    if actual == expected {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description): \(actual) != \(expected)")
        failures.append(description)
    }
}

func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
    let suiteName = "wiki.qaq.iGhostVT.tests.sidebar.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        fatalError("failed to create isolated UserDefaults suite \(suiteName)")
    }
    defaults.removePersistentDomain(forName: suiteName)
    return (suiteName, defaults)
}

print("sidebar-state: fresh defaults")
do {
    let (suiteName, defaults) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let window = SidebarState(defaults: defaults)
    check(window.showsSidebar, true, "sidebar is visible by default")
    check(window.sidebarWidth, 300, "sidebar width defaults to 300")
    check(window.collapsedDevices, [], "no device groups are collapsed by default")
}

print("sidebar-state: two windows initialize from stored defaults")
do {
    let (suiteName, defaults) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(false, forKey: SidebarState.visibleKey)
    defaults.set(360.0, forKey: SidebarState.widthKey)
    defaults.set("host:B\nlocal\n", forKey: SidebarState.collapsedDevicesKey)

    let windowA = SidebarState(defaults: defaults)
    let windowB = SidebarState(defaults: defaults)

    check(windowA.showsSidebar, false, "window A reads stored visibility")
    check(windowB.showsSidebar, false, "window B reads stored visibility")
    check(windowA.sidebarWidth, 360, "window A reads stored width")
    check(windowB.sidebarWidth, 360, "window B reads stored width")
    check(windowA.collapsedDevices, ["host:B", "local"], "window A reads stored collapsed groups")
    check(windowB.collapsedDevices, ["host:B", "local"], "window B reads stored collapsed groups")
}

print("sidebar-state: width clamping on init and write")
do {
    let (suiteName, defaults) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(120.0, forKey: SidebarState.widthKey)
    var narrow = SidebarState(defaults: defaults)
    check(narrow.sidebarWidth, SidebarState.widthRange.lowerBound, "too-narrow stored width clamps up")

    defaults.set(640.0, forKey: SidebarState.widthKey)
    let wide = SidebarState(defaults: defaults)
    check(wide.sidebarWidth, SidebarState.widthRange.upperBound, "too-wide stored width clamps down")

    defaults.set(Double.nan, forKey: SidebarState.widthKey)
    let nonFinite = SidebarState(defaults: defaults)
    check(nonFinite.sidebarWidth, SidebarState.defaultWidth, "non-finite stored width falls back to default")

    narrow.sidebarWidth = 900
    check(narrow.sidebarWidth, SidebarState.widthRange.upperBound, "writing over max clamps to upper bound")
    check(
        defaults.object(forKey: SidebarState.widthKey) as? Double,
        SidebarState.widthRange.upperBound,
        "clamped upper bound persists to defaults",
    )

    narrow.sidebarWidth = 100
    check(narrow.sidebarWidth, SidebarState.widthRange.lowerBound, "writing under min clamps to lower bound")
    check(
        defaults.object(forKey: SidebarState.widthKey) as? Double,
        SidebarState.widthRange.lowerBound,
        "clamped lower bound persists to defaults",
    )
}

print("sidebar-state: open windows stay independent and new windows inherit latest defaults")
do {
    let (suiteName, defaults) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(true, forKey: SidebarState.visibleKey)
    defaults.set(300.0, forKey: SidebarState.widthKey)
    defaults.set("local", forKey: SidebarState.collapsedDevicesKey)

    var windowA = SidebarState(defaults: defaults)
    var windowB = SidebarState(defaults: defaults)

    windowA.showsSidebar.toggle()
    windowA.sidebarWidth = 380
    windowA.toggleDeviceCollapsed("host:mac-mini")
    windowA.expandDevice("local")

    check(windowA.showsSidebar, false, "window A toggled visibility")
    check(windowA.sidebarWidth, 380, "window A updated width")
    check(windowA.collapsedDevices, ["host:mac-mini"], "window A updated collapsed groups")

    check(windowB.showsSidebar, true, "window B visibility is untouched by window A")
    check(windowB.sidebarWidth, 300, "window B width is untouched by window A")
    check(windowB.collapsedDevices, ["local"], "window B collapsed groups are untouched by window A")

    let windowC = SidebarState(defaults: defaults)
    check(windowC.showsSidebar, false, "new window C inherits latest visibility")
    check(windowC.sidebarWidth, 380, "new window C inherits latest width")
    check(windowC.collapsedDevices, ["host:mac-mini"], "new window C inherits latest collapsed groups")

    // Window B remains independent even after C opens and after B itself changes.
    check(windowB.showsSidebar, true, "window B keeps its visibility after window C opens")
    check(windowB.sidebarWidth, 300, "window B keeps its width after window C opens")
    check(windowB.collapsedDevices, ["local"], "window B keeps its collapsed groups after window C opens")

    windowB.showsSidebar = true
    windowB.sidebarWidth = 260
    windowB.toggleDeviceCollapsed("host:ipad")

    let windowD = SidebarState(defaults: defaults)
    check(windowD.showsSidebar, false, "no-op write on window B does not overwrite stored visibility")
    check(windowD.sidebarWidth, 260, "new window D inherits window B's updated width")
    check(windowD.collapsedDevices, ["local", "host:ipad"], "new window D inherits window B's collapsed groups")
    check(windowA.sidebarWidth, 380, "window A width stays independent of window B")
    check(windowC.sidebarWidth, 380, "window C width stays independent of window B")
}

print("sidebar-state: collapse helpers")
do {
    let (suiteName, defaults) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var window = SidebarState(defaults: defaults)
    check(window.isDeviceCollapsed("host:A"), false, "unfolded group reports false")
    window.toggleDeviceCollapsed("host:A")
    check(window.isDeviceCollapsed("host:A"), true, "toggle folds an open group")
    window.toggleDeviceCollapsed("host:B")
    check(defaults.string(forKey: SidebarState.collapsedDevicesKey), "host:A\nhost:B", "collapsed groups store sorted")
    window.expandDevice("host:missing")
    check(window.collapsedDevices, ["host:A", "host:B"], "expanding an already-open group leaves others alone")
    window.expandDevice("host:A")
    check(window.collapsedDevices, ["host:B"], "expanding a folded group removes only that group")
    window.toggleDeviceCollapsed("host:B")
    check(window.collapsedDevices, [], "toggling a folded group opens it")
    check(
        defaults.string(forKey: SidebarState.collapsedDevicesKey),
        "",
        "clearing all folded groups persists empty string"
    )
}

if failures.isEmpty {
    print("sidebar-state: all passed")
} else {
    print("sidebar-state: \(failures.count) failed")
    exit(1)
}
