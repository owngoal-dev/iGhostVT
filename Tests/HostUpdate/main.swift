import Foundation

// Whether a Mac's answer after an install says it runs the new version
// (iGhostVT/Backend/Update/HostUpdateStatus.swift). One that restarted into
// a new release line refuses the asking app's hello and names only its line,
// which once read as a failed install.

var failures: [String] = []

func check(_ condition: Bool, _ description: String) {
    if condition {
        print("  ok   \(description)")
    } else {
        print("  FAIL \(description)")
        failures.append(description)
    }
}

print("host update: what the host runs after an install")
let sameLine = HostUpdateStatus(state: .idle, installedVersion: "1.7.5-466")
check(sameLine.isRunning("1.7.5-466"), "a host on this line names the whole version")
check(!sameLine.isRunning("1.7.6-467"), "and one still on the old build is not updated")

let otherLine = HostUpdateStatus(
    state: .unsupported,
    installedVersion: RemoteAccess.wireSpelling(of: "1.8.0-470"),
    isOtherLine: true,
)
check(otherLine.isRunning("1.8.0-470"), "a host that refuses the hello from the new line is updated")
check(otherLine.isRunning("1.8.3-480"), "whichever patch of that line was installed")
check(!otherLine.isRunning("1.9.0-490"), "a refusal from any other line is not")

if failures.isEmpty {
    print("\nhost update: all checks passed")
    exit(0)
}

print("\nhost update: \(failures.count) FAILURE(S)")
failures.forEach { print("  - \($0)") }
exit(1)
