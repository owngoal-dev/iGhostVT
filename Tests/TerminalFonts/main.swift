import Combine
import CoreText
import Foundation

// Reads, installs and removes packages made of this Mac's own font files. They are registered for this process alone.

enum AppLog {
    enum Category { case ghostty }

    nonisolated(unsafe) static var lines: [String] = []

    static func warning(_: Category, _ message: String) {
        lines.append(message)
    }
}

private var failures = 0

@MainActor
private func check(_ condition: Bool, _ description: String) {
    print("  \(condition ? "ok  " : "FAIL") \(description)")
    failures += condition ? 0 : 1
}

private let files = FileManager.default
private let base = files.temporaryDirectory.appendingPathComponent("ighostvt-fonts-\(UUID().uuidString)", isDirectory: true)
private let menlo = "/System/Library/Fonts/Menlo.ttc"
private let monaco = "/System/Library/Fonts/Monaco.ttf"

/// A package of Menlo, unless `changes` make it another or spoil it.
@MainActor
private func makePackage(
    in folder: URL,
    named name: String = "menlo",
    changing changes: [String: Any] = [:],
    without missing: String? = nil
) throws -> URL {
    let package = folder.appendingPathComponent("\(name).igvtfont", isDirectory: true)
    try files.createDirectory(at: package, withIntermediateDirectories: true)
    try files.copyItem(atPath: menlo, toPath: package.appendingPathComponent("Menlo.ttc").path)
    try files.copyItem(atPath: monaco, toPath: package.appendingPathComponent("Monaco.ttf").path)
    try files.createSymbolicLink(atPath: package.appendingPathComponent("Link.ttc").path, withDestinationPath: menlo)
    try Data("license".utf8).write(to: package.appendingPathComponent("LICENSE.txt"))
    var manifest: [String: Any] = [
        "FormatVersion": 1, "Identifier": "menlo", "Family": "Menlo", "Version": "1.0", "Files": ["Menlo.ttc"],
    ]
    manifest.merge(changes) { $1 }
    if let missing {
        manifest[missing] = nil
    }
    try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
        .write(to: package.appendingPathComponent("manifest.plist"))
    return package
}

@MainActor
private func fresh() -> URL {
    base.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

/// The whole tree under `folder`, without the font files' names spelled out twice in every check.
@MainActor
private func contents(of folder: URL) -> [String] {
    (files.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
}

// MARK: - What makes a package

print("font package")

/// Why the package is refused, or nil when it is read.
@MainActor
private func refusal(changing changes: [String: Any] = [:], without missing: String? = nil) throws -> FontPackage.Invalid? {
    let folder = try makePackage(in: fresh(), changing: changes, without: missing)
    do {
        _ = try FontPackage(at: folder, manifest: Data(contentsOf: folder.appendingPathComponent("manifest.plist")))
        return nil
    } catch let invalid as FontPackage.Invalid {
        return invalid
    }
}

try check(refusal() == nil, "a whole package is read")
try check(
    refusal(changing: ["FormatVersion": 2, "Files": "changed"]) == .newerFormat(2),
    "a later format is refused as such, whatever else it changed"
)
for key in ["FormatVersion", "Identifier", "Family", "Version", "Files"] {
    try check(refusal(without: key) != nil, "a manifest without \(key) is refused")
}

for name in ["", "a/b", "../menlo"] {
    try check(refusal(changing: ["Identifier": name]) != nil, "\(name.debugDescription) is refused as its Identifier")
}

try check(refusal(changing: ["Files": [String]()]) != nil, "a package of no files is refused")
for name in ["../Menlo.ttc", menlo, "..", "Gone.ttf", "LICENSE.txt", "Link.ttc", "Monaco.ttf"] {
    try check(refusal(changing: ["Files": ["Menlo.ttc", name]]) != nil, "\(name) among its files is refused")
}

do {
    let folder = try makePackage(in: fresh(), changing: ["Family": "Mon\nco", "Files": ["Monaco.ttf"]])
    let font = folder.appendingPathComponent("Monaco.ttf")
    var data = try Data(contentsOf: font)
    while let name = data.range(of: Data("Monaco".utf8)) {
        data.replaceSubrange(name, with: Data("Mon\nco".utf8))
    }
    try data.write(to: font)
    let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.plist"))
    check(
        (try? FontPackage(at: folder, manifest: manifest)) == nil,
        "a family that would write a line of its own into the configuration is refused, though its file has that name"
    )
}

// MARK: - Chinese on a Mac

print("chinese ranges")

do {
    let folder = try makePackage(in: fresh())
    let characters = try FontPackage(at: folder, manifest: Data(contentsOf: folder.appendingPathComponent("manifest.plist"))).characters
    check(characters.contains("A") && !characters.contains("一"), "a font tells what it can draw")
    check(ChineseRanges.missing(from: characters).count == 5, "a font without Chinese leaves every range to another")
    // As Maple Mono CN has them: all but Extension A.
    check(
        ChineseRanges.missing(from: CharacterSet(charactersIn: "\u{4E00}\u{F900}\u{3001}\u{FF01}")) == ["U+3400-U+4DBF"],
        "a font with Chinese keeps the ranges it has, and only those"
    )
}

// MARK: - What the app does with them

print("terminal fonts")

private let activation = Notification.Name("activation")

@MainActor
private func makeFonts(own: URL, bootstrap: URL? = nil, choice: String? = nil) -> TerminalFonts {
    let suite = "ighostvt-fonts-test"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let fonts = TerminalFonts(own: own, managed: bootstrap, defaults: defaults)
    fonts.start(rescanningOn: activation)
    if let choice {
        fonts.choose(choice)
    }
    return fonts
}

/// CoreText holds them for the process, and each check starts with none.
@MainActor
private func clear(_ fonts: TerminalFonts) throws {
    for font in fonts.fonts {
        try files.removeItem(at: font.folder)
    }
    fonts.rescan()
}

do {
    let own = fresh()
    let fonts = makeFonts(own: own)
    // A copy that the system made can have another name.
    let opened = try makePackage(in: fresh(), named: "menlo 2")
    let staged = try fonts.stage(opened)
    check(fonts.fonts.isEmpty, "a package that waits for an answer is not installed")
    try fonts.install(staged)
    check(
        contents(of: own) == [
            ".staging", "menlo.igvtfont", "menlo.igvtfont/LICENSE.txt", "menlo.igvtfont/Menlo.ttc",
            "menlo.igvtfont/manifest.plist",
        ],
        "installing leaves its fonts, manifest and license, and nothing else"
    )
    check(fonts.fonts.map(\.family) == ["Menlo"] && fonts.family == nil, "it is there to choose, and not chosen")

    fonts.choose("Menlo")
    let newer = try fonts.stage(makePackage(in: fresh(), changing: ["Version": "2.0"]))
    check(fonts.predecessor(of: newer)?.version == "1.0" && !fonts.isInstalledElsewhere(newer), "its next version replaces it")
    try fonts.install(newer)
    check(fonts.fonts.map(\.version) == ["2.0"] && fonts.chosen?.version == "2.0", "the next version is used in its place")
    check(contents(of: own).filter { $0.hasSuffix(".igvtfont") } == ["menlo.igvtfont"], "and the old one is gone")

    try fonts.discard(fonts.stage(makePackage(in: fresh())))
    check(contents(of: own.appendingPathComponent(".staging")).isEmpty, "a package that is turned down leaves nothing")

    var changes = 0
    let subscription = fonts.didChange.sink { changes += 1 }
    try fonts.remove(fonts.fonts[0])
    check(fonts.fonts.isEmpty && fonts.family == nil && changes == 1, "removing the font in use goes back to the default")
    check(contents(of: own) == [".staging"], "and leaves nothing of it")
    try fonts.install(fonts.stage(opened))
    check(fonts.family == nil, "installed again, it waits to be chosen")
    subscription.cancel()
    try clear(fonts)
}

do {
    let own = fresh()
    let fonts = makeFonts(own: own)
    let spoiled = try makePackage(in: fresh(), changing: ["Files": ["Menlo.ttc", "Gone.ttf"]])
    let isRefused = (try? fonts.stage(spoiled)) == nil
    check(isRefused && contents(of: own).isEmpty, "a package that cannot be used is refused and leaves nothing")
}

do {
    let own = fresh()
    // As a crash leaves it: copied, and never moved to its place.
    _ = try makePackage(in: own.appendingPathComponent(".staging/cut-off", isDirectory: true))
    let fonts = makeFonts(own: own)
    check(fonts.fonts.isEmpty && contents(of: own).isEmpty, "an installation that was cut off is cleared away at launch")
}

do {
    let bootstrap = fresh(), own = fresh()
    let fonts = makeFonts(own: own, bootstrap: bootstrap, choice: "Menlo")
    let package = try makePackage(in: bootstrap)
    NotificationCenter.default.post(name: activation, object: nil)
    check(fonts.family == "Menlo" && !fonts.isRemovable(fonts.fonts[0]), "a package of the bootstrap is found on coming back")
    let staged = try fonts.stage(makePackage(in: fresh()))
    check(fonts.isInstalledElsewhere(staged) && fonts.predecessor(of: staged) == nil, "and is not installed a second time")
    fonts.discard(staged)

    // Its package came after the app's own.
    try files.copyItem(at: package, to: own.appendingPathComponent("menlo.igvtfont"))
    fonts.rescan()
    check(fonts.fonts.count == 1 && fonts.isRemovable(fonts.fonts[0]), "of two with one family the app's own is used")
    try files.removeItem(at: own.appendingPathComponent("menlo.igvtfont"))
    fonts.rescan()
    check(fonts.fonts.count == 1 && fonts.family == "Menlo", "and the other takes over")

    try files.removeItem(at: package)
    NotificationCenter.default.post(name: activation, object: nil)
    check(fonts.fonts.isEmpty && fonts.family == nil, "without its package the terminal is back to the default")

    _ = try makePackage(in: bootstrap)
    fonts.rescan()
    check(fonts.family == "Menlo", "installed again, it is used again")
    try files.removeItem(at: package)

    let next = try fonts.stage(makePackage(in: fresh()))
    check(!fonts.isInstalledElsewhere(next), "a package opened right after that one went can be installed")
    try fonts.install(next)
    check(fonts.fonts.count == 1 && fonts.family == nil, "the choice left from that package does not put an opened one in use")
    try clear(fonts)

    AppLog.lines = []
    _ = try makePackage(in: bootstrap, named: "other")
    fonts.rescan()
    fonts.rescan()
    check(fonts.fonts.isEmpty && AppLog.lines.count == 1, "a package not named after its Identifier is left out, and logged once")
}

try? files.removeItem(at: base)
exit(failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
