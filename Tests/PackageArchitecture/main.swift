import Darwin
import Foundation

// Exercises `PackageArchitecture.detect` under Swift 6:
// standard rootless, standard roothide, trusted container mirror of rootless,
// and rejection of sideloaded/TrollStore/untrusted/tampered containers.

var failures: [String] = []

@MainActor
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

func populateApp(
    at bundlePath: String,
    binaryName: String = "iGhostVT",
    binaryBytes: Data = Data(repeating: 0x42, count: 90_000)
) {
    makeDir(bundlePath, mode: 0o755)
    writeFile("\(bundlePath)/\(binaryName)", data: binaryBytes, mode: 0o755)
    writeFile(
        "\(bundlePath)/Info.plist",
        data: Data("<plist><dict><key>CFBundleExecutable</key><string>\(binaryName)</string></dict></plist>".utf8),
        mode: 0o644
    )
}

let tempBase = NSTemporaryDirectory() + "ighostvt-pkg-arch-\(getpid())-\(UUID().uuidString)"
makeDir(tempBase)
defer { try? FileManager.default.removeItem(atPath: tempBase) }

let rootlessPrefix = "\(tempBase)/var/jb"
let rootlessApp = "\(rootlessPrefix)/Applications/iGhostVT.app"
let roothideApp = "\(tempBase)/jbroot-0123456789ABCDEF/Applications/iGhostVT.app"
let containerRoot = "\(tempBase)/containers/Bundle/Application"
let validUUID = "12345678-90AB-4CDE-8F01-23456789ABCD"
let containerApp = "\(containerRoot)/\(validUUID)/iGhostVT.app"

populateApp(at: rootlessApp)
populateApp(at: roothideApp)
populateApp(at: containerApp)

let myUID = getuid()

print("package architecture: standard jailbreak paths")
check(
    PackageArchitecture.detect(
        bundlePath: rootlessApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == "iphoneos-arm64",
    "rootless bundle under <rootlessPrefix>/Applications returns iphoneos-arm64",
)
check(
    PackageArchitecture.detect(
        bundlePath: roothideApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == "iphoneos-arm64e",
    "roothide bundle under <jbroot>/Applications returns iphoneos-arm64e",
)

print("package architecture: container mirror fallback")
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == "iphoneos-arm64",
    "trusted-owner container copy matching rootless bundle returns iphoneos-arm64",
)

// Simulate iOS `/var` -> `/private/var` symlink difference between Bundle.main.bundlePath and canonical containerAppsRoot.
let symlinkedContainers = "\(tempBase)/var-alias"
precondition(symlink(containerRoot, symlinkedContainers) == 0)
check(
    PackageArchitecture.detect(
        bundlePath: "\(symlinkedContainers)/\(validUUID)/iGhostVT.app",
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == "iphoneos-arm64",
    "container copy via /var-style symlink alias returns iphoneos-arm64",
)

print("package architecture: install root")
for (bundle, root, layout) in [
    (rootlessApp, rootlessPrefix, "rootless"),
    (containerApp, rootlessPrefix, "rootless container copy"),
    (roothideApp, URL(fileURLWithPath: roothideApp).resolvingSymlinksInPath().deletingLastPathComponent()
        .deletingLastPathComponent().path, "roothide"),
    ("\(containerRoot)/\(validUUID)", nil, "no package"),
] {
    let found = PackageArchitecture.installRoot(
        bundlePath: bundle,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    )
    check(
        found.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            == root.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
        "\(layout) finds its install root",
    )
}

print("package architecture: sideload / TrollStore / untrusted rejections")
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID &+ 1,
    ) == nil,
    "non-trusted owner uid (simulating TrollStore/sideload) returns nil",
)

if myUID != 0 {
    check(
        PackageArchitecture.detect(
            bundlePath: containerApp,
            rootlessPrefix: rootlessPrefix,
            containerAppsRoot: containerRoot,
        ) == nil,
        "default trustedOwner (0) rejects unprivileged container copy",
    )
}

// Sideloaded GhostRemote.app in a container must return nil.
let ghostRemoteUUID = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
let ghostRemoteApp = "\(containerRoot)/\(ghostRemoteUUID)/GhostRemote.app"
populateApp(at: ghostRemoteApp, binaryName: "GhostRemote")
check(
    PackageArchitecture.detect(
        bundlePath: ghostRemoteApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "sideloaded GhostRemote.app in container returns nil",
)

// Group/world writable container directory or binary must return nil.
precondition(chmod(containerApp, 0o775) == 0)
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "group-writable container bundle returns nil",
)
precondition(chmod(containerApp, 0o755) == 0)

precondition(chmod("\(containerApp)/iGhostVT", 0o757) == 0)
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "world-writable container executable returns nil",
)
precondition(chmod("\(containerApp)/iGhostVT", 0o755) == 0)

// Modified container executable must return nil.
writeFile("\(containerApp)/iGhostVT", data: Data(repeating: 0x99, count: 90_000), mode: 0o755)
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "container bundle with modified executable returns nil",
)
writeFile("\(containerApp)/iGhostVT", data: Data(repeating: 0x42, count: 90_000), mode: 0o755)

// Modified container Info.plist must return nil.
writeFile("\(containerApp)/Info.plist", data: Data("<plist><dict/></plist>".utf8), mode: 0o644)
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "container bundle with modified Info.plist returns nil",
)
writeFile(
    "\(containerApp)/Info.plist",
    data: Data("<plist><dict><key>CFBundleExecutable</key><string>iGhostVT</string></dict></plist>".utf8),
    mode: 0o644
)

// Missing rootless installed bundle must return nil.
check(
    PackageArchitecture.detect(
        bundlePath: containerApp,
        rootlessPrefix: "\(tempBase)/missing/jb",
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "container bundle without installed rootless bundle returns nil",
)

// Invalid UUID and path traversal must return nil.
let invalidUUIDApp = "\(containerRoot)/not-a-uuid/iGhostVT.app"
populateApp(at: invalidUUIDApp)
check(
    PackageArchitecture.detect(
        bundlePath: invalidUUIDApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "invalid UUID container path returns nil",
)
check(
    PackageArchitecture.detect(
        bundlePath: "\(containerRoot)/\(validUUID)/../\(validUUID)/iGhostVT.app",
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "path traversal in container bundlePath returns nil",
)

// Random non-Applications directory returns nil.
let devApp = "\(tempBase)/DerivedData/iGhostVT.app"
populateApp(at: devApp)
check(
    PackageArchitecture.detect(
        bundlePath: devApp,
        rootlessPrefix: rootlessPrefix,
        containerAppsRoot: containerRoot,
        trustedOwner: myUID,
    ) == nil,
    "arbitrary non-jailbreak bundle path returns nil",
)

if failures.isEmpty {
    print("package architecture: all passed")
    exit(EXIT_SUCCESS)
} else {
    print("package architecture: \(failures.count) failed")
    for failure in failures {
        print("  - \(failure)")
    }
    exit(EXIT_FAILURE)
}
