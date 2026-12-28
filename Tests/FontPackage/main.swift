import CoreText
import Foundation

// Reads real font files of this Mac out of packages made for the purpose.

var failures = 0

@MainActor
func check(_ condition: Bool, _ description: String) {
    print("  \(condition ? "ok  " : "FAIL") \(description)")
    failures += condition ? 0 : 1
}

let base = FileManager.default.temporaryDirectory.appendingPathComponent("ighostvt-font-package-\(UUID().uuidString)")
let menlo = URL(fileURLWithPath: "/System/Library/Fonts/Menlo.ttc")
let monaco = URL(fileURLWithPath: "/System/Library/Fonts/Monaco.ttf")

/// Why the package is refused, or nil when it is read.
func refusal(
    of name: String = "menlo.igvtfont",
    changing changes: [String: Any] = [:],
    without missing: String? = nil
) throws -> String? {
    let folder = base.appendingPathComponent(UUID().uuidString).appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: menlo, to: folder.appendingPathComponent("Menlo.ttc"))
    try FileManager.default.copyItem(at: monaco, to: folder.appendingPathComponent("Monaco.ttf"))
    try Data("no font".utf8).write(to: folder.appendingPathComponent("LICENSE.txt"))
    var manifest: [String: Any] = [
        "FormatVersion": 1, "Identifier": "menlo", "Family": "Menlo", "Version": "1.0", "Files": ["Menlo.ttc"],
    ]
    manifest.merge(changes) { $1 }
    if let missing {
        manifest[missing] = nil
    }
    let data = try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
    do {
        let package = try FontPackage(at: folder, manifest: data)
        return package.family == "Menlo" && package.files == [folder.appendingPathComponent("Menlo.ttc")]
            ? nil : "read as \(package)"
    } catch {
        return String(describing: error)
    }
}

print("font package")
try check(refusal() == nil, "a whole package is read")
try check(
    refusal(changing: ["FormatVersion": 2, "Files": "changed"])?.contains("format is 2") == true,
    "a later format is refused as such, whatever else it changed"
)
for key in ["FormatVersion", "Identifier", "Family", "Version", "Files"] {
    try check(refusal(without: key) != nil, "a manifest without \(key) is refused")
}
try check(refusal(of: "other.igvtfont") != nil, "an Identifier other than the package's name is refused")
try check(refusal(changing: ["Files": [String]()]) != nil, "a package of no files is refused")
for name in ["../Menlo.ttc", "/System/Library/Fonts/Menlo.ttc", "..", "Gone.ttf", "LICENSE.txt"] {
    try check(refusal(changing: ["Files": ["Menlo.ttc", name]]) != nil, "\(name) among its files is refused")
}
try check(refusal(changing: ["Files": ["Menlo.ttc", "Monaco.ttf"]]) != nil, "a file of another family is refused")
try check(
    refusal(changing: ["Family": "Menlo\nbackground = ff0000"]) != nil,
    "a Family that would write a line of its own into the configuration is refused"
)

try? FileManager.default.removeItem(at: base)
exit(failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
