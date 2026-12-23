import Darwin
import Foundation

// The updater reads the version and the place of the copy it was started from. This harness, started again out of a
// bundle of its own, looks for them after another copy was put where that bundle was.

private let movedBundleArgument = "--moved-bundle"

/// Never returns in a process started to look for its bundle.
func finishMovedBundleTestIfAsked() {
    guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == movedBundleArgument else { return }
    let bundle = CommandLine.arguments[2]
    let aside = (bundle as NSString).deletingLastPathComponent + "/old.app"
    guard rename(bundle, aside) == 0,
          (try? FileManager.default.copyItem(atPath: aside, toPath: bundle)) != nil
    else { exit(EX_SOFTWARE) }
    exit(MacUpdater.bundlePath == RuntimeEnvironment.canonicalPath(bundle) ? EXIT_SUCCESS : EXIT_FAILURE)
}

func runMovedBundleTest() {
    print("an app replaced by hand under a running helper")
    let directory = NSTemporaryDirectory() + "ighostvt-harness-bundle-\(getpid())"
    let bundle = directory + "/iGhostVT.app"
    let program = bundle + "/Contents/MacOS/harness"
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = [movedBundleArgument, bundle]
    guard let own = Bundle.main.executablePath,
          (try? FileManager.default.createDirectory(
              atPath: (program as NSString).deletingLastPathComponent,
              withIntermediateDirectories: true,
          )) != nil,
          (try? FileManager.default.copyItem(atPath: own, toPath: program)) != nil,
          (try? process.run()) != nil
    else { return check(false, "a copy of the harness starts from a bundle") }
    process.waitUntilExit()
    check(process.terminationStatus == EXIT_SUCCESS, "the updater still looks where it was installed (\(process.terminationStatus))")
}
