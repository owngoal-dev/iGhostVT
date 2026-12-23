import Darwin
import Dispatch
import Foundation

// Exercises `BundleMirrorVerifier` and `DevicePeerPolicy.matchClient` on macOS:
// fast path for installed executables, strict whole-bundle container mirror fallback,
// security rejections (tampering, extra files, symlinks, ownership/permissions, traversal),
// and metadata-snapshot cache hit/invalidation behavior.

var failures: [String] = []

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description)")
        failures.append(description)
    }
}

func makeDir(_ path: String, mode: mode_t = 0o755) {
    try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    precondition(chmod(path, mode) == 0, "chmod \(path) failed")
}

func writeFile(_ path: String, data: Data, mode: mode_t = 0o644) {
    let parent = (path as NSString).deletingLastPathComponent
    if !FileManager.default.fileExists(atPath: parent) {
        makeDir(parent)
    }
    try! data.write(to: URL(fileURLWithPath: path), options: .atomic)
    precondition(chmod(path, mode) == 0, "chmod \(path) failed")
}

func makeSymlink(_ path: String, target: String) {
    _ = unlink(path)
    precondition(symlink(target, path) == 0, "symlink \(path) -> \(target) failed")
    // Ensure symlink itself has no group/world write bits regardless of process umask.
    _ = lchmod(path, 0o755)
}

func populateBundle(at bundlePath: String, marker: UInt8 = 0x5A) {
    makeDir(bundlePath, mode: 0o755)
    // > 64 KiB payload so streaming SHA-256 exercises multiple chunks.
    var mainBinary = Data(repeating: marker, count: 150_000)
    mainBinary[0] = 0xCF
    mainBinary[1] = 0xFA
    mainBinary[mainBinary.count - 1] = marker ^ 0xFF
    writeFile("\(bundlePath)/iGhostVT", data: mainBinary, mode: 0o755)
    writeFile("\(bundlePath)/ighostvt-cli", data: Data("cli-binary-\(marker)".utf8), mode: 0o755)
    writeFile(
        "\(bundlePath)/Info.plist",
        data: Data("<plist><dict><key>CFBundleIdentifier</key><string>wiki.qaq.iGhostVT</string></dict></plist>".utf8),
        mode: 0o644
    )
    writeFile("\(bundlePath)/Empty.txt", data: Data(), mode: 0o644)

    let frameworkVersionA = "\(bundlePath)/Frameworks/Demo.framework/Versions/A"
    makeDir("\(bundlePath)/Frameworks", mode: 0o755)
    makeDir("\(bundlePath)/Frameworks/Demo.framework", mode: 0o755)
    makeDir("\(bundlePath)/Frameworks/Demo.framework/Versions", mode: 0o755)
    makeDir(frameworkVersionA, mode: 0o755)
    writeFile("\(frameworkVersionA)/Demo", data: Data(repeating: marker ^ 0x33, count: 70_000), mode: 0o755)
    makeSymlink("\(bundlePath)/Frameworks/Demo.framework/Versions/Current", target: "A")
    makeSymlink("\(bundlePath)/Frameworks/Demo.framework/Demo", target: "Versions/Current/Demo")
    makeDir("\(bundlePath)/Resources/EmptySubdir", mode: 0o755)
}

let tempBase = NSTemporaryDirectory() + "ighostvt-container-mirror-\(getpid())-\(UUID().uuidString)"
makeDir(tempBase)
defer { try? FileManager.default.removeItem(atPath: tempBase) }

let canonicalBase = RuntimeEnvironment.canonicalPath(tempBase)!
let installedBundle = "\(canonicalBase)/jb/Applications/iGhostVT.app"
let installedAppExec = "\(installedBundle)/iGhostVT"
let installedCLIExec = "\(installedBundle)/ighostvt-cli"
let installedPaths = [installedAppExec, installedCLIExec]

let containerAppsRoot = "\(canonicalBase)/containers/Bundle/Application"
makeDir(containerAppsRoot)

let validUUID = "A1B2C3D4-E5F6-4789-ABCD-0123456789EF"
let containerBundle = "\(containerAppsRoot)/\(validUUID)/iGhostVT.app"
let containerExec = "\(containerBundle)/iGhostVT"

populateBundle(at: installedBundle)
populateBundle(at: containerBundle)

let myUID = getuid()
let verifier = BundleMirrorVerifier(trustedOwner: myUID, containerAppsRoot: containerAppsRoot)

print("container mirror: fast path")
check(
    DevicePeerPolicy.matchClient(
        clientPath: installedAppExec,
        installedClientPaths: installedPaths,
        mirrorVerifier: verifier,
        trustedOwner: myUID,
    ) == .installed,
    "installed iGhostVT executable succeeds on fast path",
)
check(
    DevicePeerPolicy.matchClient(
        clientPath: installedCLIExec,
        installedClientPaths: installedPaths,
        mirrorVerifier: verifier,
        trustedOwner: myUID,
    ) == .installed,
    "installed ighostvt-cli executable succeeds on fast path",
)
check(
    verifier.fullHashVerificationCount == 0,
    "fast path never invokes container mirror hashing",
)

print("container mirror: valid mirror and cache")
check(
    DevicePeerPolicy.matchClient(
        clientPath: containerExec,
        installedClientPaths: installedPaths,
        mirrorVerifier: verifier,
        trustedOwner: myUID,
    ) == .containerMirror,
    "exact container mirror under <containerAppsRoot>/<UUID>/iGhostVT.app succeeds",
)
check(
    verifier.fullHashVerificationCount == 1,
    "first valid container mirror runs full streaming SHA-256 pass",
)
check(
    DevicePeerPolicy.matchClient(
        clientPath: containerExec,
        installedClientPaths: installedPaths,
        mirrorVerifier: verifier,
        trustedOwner: myUID,
    ) == .containerMirror,
    "subsequent unchanged connection reuses verified cache",
)
check(
    verifier.fullHashVerificationCount == 1,
    "cache hit skips re-hashing",
)

// Lowercase RFC 4122 UUID is also valid.
let distinctLowerUUID = "01234567-89ab-4cde-8f01-23456789abcd"
let distinctLowerBundle = "\(containerAppsRoot)/\(distinctLowerUUID)/iGhostVT.app"
populateBundle(at: distinctLowerBundle)
check(
    verifier.verifyContainerClient(
        clientPath: "\(distinctLowerBundle)/iGhostVT",
        installedExecutablePath: installedAppExec,
    ),
    "lowercase RFC 4122 UUID mirror succeeds",
)
try! FileManager.default.removeItem(atPath: "\(containerAppsRoot)/\(distinctLowerUUID)")

// Updating both sides identically invalidates the cache and re-hashes cleanly.
let updatedPlist = Data("<plist><dict><key>CFBundleVersion</key><string>999</string></dict></plist>".utf8)
writeFile("\(installedBundle)/Info.plist", data: updatedPlist, mode: 0o644)
writeFile("\(containerBundle)/Info.plist", data: updatedPlist, mode: 0o644)
let countBeforeUpdate = verifier.fullHashVerificationCount
check(
    DevicePeerPolicy.matchClient(
        clientPath: containerExec,
        installedClientPaths: installedPaths,
        mirrorVerifier: verifier,
        trustedOwner: myUID,
    ) == .containerMirror,
    "matching update on both bundles succeeds after re-hashing",
)
check(
    verifier.fullHashVerificationCount == countBeforeUpdate + 1,
    "metadata change invalidates cache and triggers re-hash",
)

// Concurrent lookups stay thread-safe.
let concurrentGroup = DispatchGroup()
let concurrentLock = NSLock()
var allConcurrentPassed = true
DispatchQueue.concurrentPerform(iterations: 32) { _ in
    concurrentGroup.enter()
    let ok = verifier.verifyContainerClient(
        clientPath: containerExec,
        installedExecutablePath: installedAppExec,
    )
    if !ok {
        concurrentLock.lock()
        allConcurrentPassed = false
        concurrentLock.unlock()
    }
    concurrentGroup.leave()
}
concurrentGroup.wait()
check(allConcurrentPassed, "concurrent mirror verifications are thread-safe")

print("container mirror: tampering rejections")
func withFreshCopy(
    _ label: String,
    mutate: (_ installed: String, _ container: String, _ verifier: BundleMirrorVerifier) -> String?
) {
    let sub = "\(canonicalBase)/case-\(UUID().uuidString)"
    let inst = "\(sub)/jb/Applications/iGhostVT.app"
    let cRoot = "\(sub)/containers/Bundle/Application"
    let uuid = UUID().uuidString
    let cont = "\(cRoot)/\(uuid)/iGhostVT.app"
    populateBundle(at: inst)
    populateBundle(at: cont)
    let v = BundleMirrorVerifier(trustedOwner: myUID, containerAppsRoot: cRoot)
    // Prime cache first so we also prove cache invalidation on mutation.
    let primed = v.verifyContainerClient(clientPath: "\(cont)/iGhostVT", installedExecutablePath: "\(inst)/iGhostVT")
    precondition(primed, "fixture for '\(label)' should verify before mutation")
    let candidateClient = mutate(inst, cont, v) ?? "\(cont)/iGhostVT"
    let matched = DevicePeerPolicy.matchClient(
        clientPath: candidateClient,
        installedClientPaths: ["\(inst)/iGhostVT", "\(inst)/ighostvt-cli"],
        mirrorVerifier: v,
        trustedOwner: myUID,
    )
    check(matched == nil, label)
    try? FileManager.default.removeItem(atPath: sub)
}

withFreshCopy("modified main executable (same byte size) is rejected") { _, cont, _ in
    var bytes = try! Data(contentsOf: URL(fileURLWithPath: "\(cont)/iGhostVT"))
    bytes[70_000] ^= 0x01
    writeFile("\(cont)/iGhostVT", data: bytes, mode: 0o755)
    return nil
}

withFreshCopy("modified main executable (different byte size) is rejected") { _, cont, _ in
    var bytes = try! Data(contentsOf: URL(fileURLWithPath: "\(cont)/iGhostVT"))
    bytes.append(0x00)
    writeFile("\(cont)/iGhostVT", data: bytes, mode: 0o755)
    return nil
}

withFreshCopy("modified file under Frameworks/ (same byte size) is rejected") { _, cont, _ in
    let path = "\(cont)/Frameworks/Demo.framework/Versions/A/Demo"
    var bytes = try! Data(contentsOf: URL(fileURLWithPath: path))
    bytes[1024] ^= 0xFF
    writeFile(path, data: bytes, mode: 0o755)
    return nil
}

withFreshCopy("modified Info.plist is rejected") { _, cont, _ in
    writeFile("\(cont)/Info.plist", data: Data("<plist><dict/></plist>".utf8), mode: 0o644)
    return nil
}

withFreshCopy("extra unexpected dylib inside container bundle is rejected") { _, cont, _ in
    writeFile("\(cont)/Frameworks/Injected.dylib", data: Data("evil".utf8), mode: 0o755)
    return nil
}

withFreshCopy("extra empty directory inside container bundle is rejected") { _, cont, _ in
    makeDir("\(cont)/ExtraDir", mode: 0o755)
    return nil
}

withFreshCopy("missing file inside container bundle is rejected") { _, cont, _ in
    try! FileManager.default.removeItem(atPath: "\(cont)/Empty.txt")
    return nil
}

withFreshCopy("symlink target mismatch in container bundle is rejected") { _, cont, _ in
    makeSymlink("\(cont)/Frameworks/Demo.framework/Versions/Current", target: "B")
    return nil
}

withFreshCopy("absolute symlink target is rejected even when identical on both sides") { inst, cont, _ in
    makeSymlink("\(inst)/AbsLink", target: "/bin/sh")
    makeSymlink("\(cont)/AbsLink", target: "/bin/sh")
    return nil
}

withFreshCopy("escaping relative symlink (..) is rejected even when identical on both sides") { inst, cont, _ in
    makeSymlink("\(inst)/Frameworks/EscapeLink", target: "../../outside")
    makeSymlink("\(cont)/Frameworks/EscapeLink", target: "../../outside")
    return nil
}

withFreshCopy("special file (FIFO) is rejected even when identical on both sides") { inst, cont, _ in
    precondition(mkfifo("\(inst)/pipe", 0o644) == 0)
    precondition(mkfifo("\(cont)/pipe", 0o644) == 0)
    return nil
}

withFreshCopy("container CLI executable is rejected by container mirror fallback") { _, cont, _ in
    return "\(cont)/ighostvt-cli"
}

print("container mirror: ownership and permissions")
let wrongOwnerVerifier = BundleMirrorVerifier(trustedOwner: myUID &+ 1, containerAppsRoot: containerAppsRoot)
check(
    !wrongOwnerVerifier.verifyContainerClient(clientPath: containerExec, installedExecutablePath: installedAppExec),
    "non-trusted owner uid is rejected",
)

if myUID != 0 {
    let defaultOwnerVerifier = BundleMirrorVerifier(containerAppsRoot: containerAppsRoot)
    check(
        !defaultOwnerVerifier.verifyContainerClient(
            clientPath: containerExec,
            installedExecutablePath: installedAppExec
        ),
        "default trustedOwner (0) rejects unprivileged uid \(myUID)",
    )
}

withFreshCopy("group-writable container .app root is rejected") { _, cont, _ in
    precondition(chmod(cont, 0o775) == 0)
    return nil
}

withFreshCopy("world-writable container .app root is rejected") { _, cont, _ in
    precondition(chmod(cont, 0o757) == 0)
    return nil
}

withFreshCopy("group-writable nested subdirectory is rejected") { _, cont, _ in
    precondition(chmod("\(cont)/Frameworks", 0o775) == 0)
    return nil
}

withFreshCopy("world-writable nested file is rejected") { _, cont, _ in
    precondition(chmod("\(cont)/Frameworks/Demo.framework/Versions/A/Demo", 0o757) == 0)
    return nil
}

withFreshCopy("group-writable installed .app root is rejected") { inst, _, _ in
    precondition(chmod(inst, 0o775) == 0)
    return nil
}

withFreshCopy("non-executable installed binary is rejected") { inst, _, _ in
    precondition(chmod("\(inst)/iGhostVT", 0o644) == 0)
    return nil
}

print("container mirror: UUID and path traversal rejections")
let badCandidates = [
    "\(containerAppsRoot)/not-a-uuid/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/A1B2C3D4-E5F6-4789-ABCD-0123456789E/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/G1B2C3D4-E5F6-4789-ABCD-0123456789EF/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/A1B2C3D4E5F64789ABCD0123456789EF/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/\(validUUID)/../\(validUUID)/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/\(validUUID)/nested/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)//\(validUUID)/iGhostVT.app/iGhostVT",
    "\(containerAppsRoot)/\(validUUID)/Other.app/iGhostVT",
    "\(canonicalBase)/other/\(validUUID)/iGhostVT.app/iGhostVT",
]
for candidate in badCandidates {
    check(
        !verifier.verifyContainerClient(clientPath: candidate, installedExecutablePath: installedAppExec),
        "rejects invalid/traversal path \(candidate.replacingOccurrences(of: canonicalBase, with: "<tmp>"))",
    )
}

// Symlinked <UUID> directory pointing to a valid container directory must be rejected.
let symlinkUUID = "11111111-2222-4333-8444-555555555555"
makeSymlink("\(containerAppsRoot)/\(symlinkUUID)", target: validUUID)
check(
    !verifier.verifyContainerClient(
        clientPath: "\(containerAppsRoot)/\(symlinkUUID)/iGhostVT.app/iGhostVT",
        installedExecutablePath: installedAppExec,
    ),
    "symlinked UUID directory is rejected",
)

// Symlinked iGhostVT.app bundle pointing to the installed bundle must be rejected.
let symlinkBundleUUID = "66666666-7777-4888-8999-AAAAAAAAAAAA"
makeDir("\(containerAppsRoot)/\(symlinkBundleUUID)", mode: 0o755)
makeSymlink("\(containerAppsRoot)/\(symlinkBundleUUID)/iGhostVT.app", target: installedBundle)
check(
    !verifier.verifyContainerClient(
        clientPath: "\(containerAppsRoot)/\(symlinkBundleUUID)/iGhostVT.app/iGhostVT",
        installedExecutablePath: installedAppExec,
    ),
    "symlinked container iGhostVT.app pointing to installed bundle is rejected",
)

if failures.isEmpty {
    print("container mirror: all passed")
    exit(EXIT_SUCCESS)
} else {
    print("container mirror: \(failures.count) failed")
    for failure in failures {
        print("  - \(failure)")
    }
    exit(EXIT_FAILURE)
}
