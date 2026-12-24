// The archive a dropped folder is uploaded as.
import Foundation

var failures = 0

func check(_ condition: Bool, _ message: String) {
    print("  \(condition ? "ok  " : "FAIL") \(message)")
    if !condition {
        failures += 1
    }
}

func run(_ tool: String, _ arguments: String...) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    try! process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: output, as: UTF8.self)
}

let files = FileManager.default
let root = files.temporaryDirectory.appendingPathComponent("folder-archive-\(UUID().uuidString)", isDirectory: true)
let project = root.appendingPathComponent("my project", isDirectory: true)
try files.createDirectory(at: project.appendingPathComponent("bin"), withIntermediateDirectories: true)
try Data("text".utf8).write(to: project.appendingPathComponent("a.txt"))
try files.createSymbolicLink(atPath: project.path + "/bin/link", withDestinationPath: "../a.txt")
try files.createSymbolicLink(atPath: project.path + "/bin/broken", withDestinationPath: "/nonexistent")
try files.createSymbolicLink(atPath: project.path + "/bin/up", withDestinationPath: "..")
let plain = root.appendingPathComponent("plain.txt")
try Data("plain".utf8).write(to: plain)

let work = root.appendingPathComponent("work", isDirectory: true)
let sent = try await FolderArchive.replacingFolders(in: [plain, project, project], archivingIn: work)
check(sent[0] == plain, "a file is sent as it is")
check(sent[1].lastPathComponent == "my project.zip", "a folder as an archive with its name")
check(sent[1] != sent[2], "two folders of one name as two archives")
let out = root.appendingPathComponent("out", isDirectory: true)
_ = run("/usr/bin/unzip", "-q", sent[1].path, "-d", out.path)
check((try? String(contentsOfFile: out.path + "/my project/a.txt", encoding: .utf8)) == "text", "it holds the folder's files")
check((try? String(contentsOfFile: out.path + "/my project/bin/link", encoding: .utf8)) == "text", "a link to a file is the file")
check(!files.fileExists(atPath: out.path + "/my project/bin/up"), "a link to a folder is left out")
check((try? files.destinationOfSymbolicLink(atPath: project.path + "/bin/link")) == "../a.txt", "the folder itself is not touched")

let secret = project.appendingPathComponent("secret")
try Data().write(to: secret)
try files.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
do {
    _ = try await FolderArchive.replacingFolders(in: [project], archivingIn: root.appendingPathComponent("refused", isDirectory: true))
    check(false, "a file it may not read is reported")
} catch {
    check(true, "a file it may not read is reported: \(error.localizedDescription)")
}
try files.removeItem(at: root)

print(failures == 0 ? "folder-archive: all passed" : "folder-archive: \(failures) failed")
exit(failures == 0 ? 0 : 1)
